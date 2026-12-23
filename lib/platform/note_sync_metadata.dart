import 'package:crypto/crypto.dart';

import '../data/library_models.dart';
import '../data/note_sync_commit.dart';
import '../data/note_sync_message.dart';
import '../data/note_sync_revision.dart';
import '../data/folder_sync_revision.dart';
import 'native_sync_sdk.dart';
import 'note_sync_content_holds.dart';

/// Small value-only metadata for the SDK worker, without copying body buffers.
Map<String, NativeArchivedRevision> nativeNoteRevisionMetadata(
  Iterable<NoteSyncRevision> revisions,
) => Map.unmodifiable({
  for (final body in revisions)
    body.contentId: NativeArchivedRevision(
      objectId: NoteSyncMetadata.objectId(body.noteId),
      version: body.message.version,
      contentId: body.deleted ? null : body.contentId,
      deleted: body.deleted,
      parents: body.message.parents,
    ),
});

Map<String, NativeArchivedRevision> nativeFolderRevisionMetadata(
  Iterable<NoteFolderSyncRevision> revisions,
) => Map.unmodifiable({
  for (final body in revisions)
    body.contentId: NativeArchivedRevision(
      objectId: 'folder/${body.folderId}',
      version: body.message.version,
      contentId: body.deleted ? null : body.contentId,
      deleted: body.deleted,
      parents: body.message.parents,
    ),
});

/// Maps Note's atomic notebook revisions to the SDK's existing journal. This
/// adapter does not own a queue, assign clocks or choose a winning branch.
class NoteSyncMetadata {
  NoteSyncMetadata({required GlobalSendNative sdk, required this.store})
    : protection = sdk.supportsContentHolds
          ? NoteSyncContentHolds(store)
          : null {
    if (!sdk.supportsSyncMetadata) {
      throw UnsupportedError('当前 GlobalSend 核心尚未提供业务修订和恢复接口');
    }
  }

  final NativeBatchStore store;
  final NoteSyncContentHolds? protection;

  static String objectId(String noteId) => 'notebook/$noteId';

  NativeArchivedRevision revision(
    NoteSyncMessage message, {
    required String? contentId,
  }) {
    final deleted = message.kind == NoteSyncMessageKind.delete;
    if (deleted ? contentId != null : contentId == null || contentId.isEmpty) {
      throw ArgumentError('正文修订需要稳定内容引用，删除修订不携带正文引用');
    }
    return NativeArchivedRevision(
      objectId: objectId(message.noteId),
      version: message.version,
      contentId: contentId,
      deleted: deleted,
      parents: message.parents,
    );
  }

  /// [contentId] must already name provider-owned immutable, recoverable bytes.
  /// SDK acceptance then atomically publishes the revision and original batch.
  void submit({
    required NoteSyncMessage message,
    required String? contentId,
    required String batchId,
    required List<String> targetDeviceIds,
    required int expectedSequence,
    List<NativeBatchAttachment> attachments = const [],
  }) => store.submitWithRevisions(
    batchId: batchId,
    payload: message.encode(),
    targets: targetDeviceIds,
    attachments: attachments,
    revisions: [revision(message, contentId: contentId)],
    expectedSequence: expectedSequence,
  );

  /// Reconciles facts already atomically committed by Note before confirming
  /// application in the SDK. A crash between the two stores reuses this receipt
  /// and its original event; it never reapplies the notebook or reopens a later
  /// resolved conflict. The caller first checks the original key and epoch.
  NativeConflictRecord? reconcileBusinessReceipt({
    required NoteSyncCommitReceipt result,
    required Map<String, NativeArchivedRevision> revisions,
    required String catalogId,
    required int traversalBudget,
  }) {
    final proof = decodeJsonMap(result.receipt);
    if (proof['format'] == 'dongrannote.library-applied') {
      final records = reconcileLibraryBusinessReceipt(
        result: result,
        revisions: revisions,
        catalogId: catalogId,
        traversalBudget: traversalBudget,
      );
      return records.isEmpty ? null : records.first;
    }
    if (proof['format'] != 'dongrannote.applied' ||
        proof['schemaVersion'] != 1) {
      throw const FormatException('不支持的 Note 业务应用凭据');
    }
    final noteId = proof['noteId'] as String;
    final object = objectId(noteId);
    final references = (proof['revisionContentIds'] as List).cast<String>();
    if (references.any((id) => !revisions.containsKey(id)) ||
        revisions.values.any((revision) => revision.objectId != object)) {
      throw const FormatException('业务凭据引用的不可变修订不完整');
    }
    for (final revision in revisions.values) {
      store.revisionRecord(revision, expectedSequence: store.metadataSequence);
    }
    if (proof['outcome'] != 'retainedConflict') return null;
    // The business receipt retains every branch even for legacy SDK batches.
    // The native catalog currently requires a device ID, so do not fabricate
    // one or let this optional display index block the valid batch confirmation.
    if (proof['sourceDeviceId'] == null) return null;
    final localId = proof['selectedContentId'] as String;
    final remoteId = NoteSyncRevision.contentIdFor(
      noteId,
      proof['revisionId'] as String,
    );
    final local = revisions[localId], remote = revisions[remoteId];
    if (local == null || remote == null) {
      throw const FormatException('冲突输入修订缺失');
    }
    final pair = [localId, remoteId]..sort();
    final conflictId =
        'note-branches:${sha256.convert(encodeJson([object, pair]))}';
    store.conflictsOpen(catalogId, createIfMissing: true);
    final snapshot = store.conflictsList(catalogId)!;
    for (final record in snapshot.conflicts) {
      if (record.metadata.conflictId != conflictId) continue;
      final existing = [
        record.metadata.localRevision,
        record.metadata.remoteRevision,
      ]..sort();
      if (record.metadata.objectId != object ||
          existing[0] != pair[0] ||
          existing[1] != pair[1]) {
        throw const FormatException('冲突目录分支身份不符');
      }
      protection?.conflict(catalogId, record.metadata);
      return record;
    }
    final baseline = store.revisionCommonBaseline(
      object,
      local.version,
      remote.version,
      traversalBudget: traversalBudget,
    );
    final conflict = NativeConflictMetadata(
      conflictId: conflictId,
      objectId: object,
      type: 'note-structured',
      baseRevision: baseline.status == NativeCommonBaselineStatus.unique
          ? baseline.maximalCommonAncestors.single.contentId
          : null,
      localRevision: localId,
      remoteRevision: remoteId,
      sourceDevice: proof['sourceDeviceId'] as String,
      timestampMillis: proof['observedAtMillis'] as int,
    );
    protection?.conflict(catalogId, conflict);
    return store.conflictsPut(
      catalogId,
      'note-receipt:${sha256.convert(encodeJson(result.key.toJson()))}',
      conflict,
      expectedRevision: 0,
      expectedSequence: store.metadataSequence,
    );
  }

  /// Replays all per-object conflict facts from one original library receipt.
  /// The receipt also retains related objects with no pre-existing local side;
  /// those remain part of the business transaction, not invented empty branches.
  List<NativeConflictRecord> reconcileLibraryBusinessReceipt({
    required NoteSyncCommitReceipt result,
    required Map<String, NativeArchivedRevision> revisions,
    required String catalogId,
    required int traversalBudget,
  }) {
    final proof = decodeJsonMap(result.receipt);
    if (proof['format'] != 'dongrannote.library-applied' ||
        proof['schemaVersion'] != 1) {
      throw const FormatException('不支持的资料库业务应用凭据');
    }
    final refs = (proof['revisionContentIds'] as List).cast<String>().toSet();
    if (refs.length != revisions.length || !refs.every(revisions.containsKey)) {
      throw const FormatException('资料库凭据引用的修订不完整');
    }
    final conflicts =
        <
          ({
            String transaction,
            String object,
            String local,
            String remote,
            String type,
          })
        >[];
    for (final raw in proof['transactions'] as List) {
      final t = raw as Map;
      for (final value in t['objects'] as List) {
        final object = value as Map;
        final remoteId = object['remoteContentId'] as String;
        final localId = object['selectedContentId'] as String?;
        final id = object['objectId'] as String;
        if (revisions[remoteId]?.objectId != id ||
            (localId != null && revisions[localId]?.objectId != id)) {
          throw const FormatException('资料库凭据对象与修订身份不符');
        }
        if (t['outcome'] == 'retainedConflict' &&
            localId != null &&
            localId != remoteId) {
          conflicts.add((
            transaction: t['id'] as String,
            object: id,
            local: localId,
            remote: remoteId,
            type: t['reason'] == 'topology'
                ? 'note-library-topology'
                : 'note-structured',
          ));
        }
      }
    }
    for (final revision in revisions.values) {
      store.revisionRecord(revision, expectedSequence: store.metadataSequence);
    }
    if (conflicts.isEmpty || proof['sourceDeviceId'] == null) return const [];
    store.conflictsOpen(catalogId, createIfMissing: true);
    final records = <NativeConflictRecord>[];
    for (final input in conflicts) {
      final pair = [input.local, input.remote]..sort();
      final conflictId =
          'note-branches:${sha256.convert(encodeJson([input.object, pair]))}';
      final snapshot = store.conflictsList(catalogId)!;
      NativeConflictRecord? existing;
      for (final record in snapshot.conflicts) {
        if (record.metadata.conflictId == conflictId) {
          existing = record;
          break;
        }
      }
      if (existing != null) {
        final storedPair = [
          existing.metadata.localRevision,
          existing.metadata.remoteRevision,
        ]..sort();
        if (existing.metadata.objectId != input.object ||
            storedPair[0] != pair[0] ||
            storedPair[1] != pair[1]) {
          throw const FormatException('冲突目录分支身份不符');
        }
        protection?.conflict(catalogId, existing.metadata);
        records.add(existing);
        continue;
      }
      final baseline = store.revisionCommonBaseline(
        input.object,
        revisions[input.local]!.version,
        revisions[input.remote]!.version,
        traversalBudget: traversalBudget,
      );
      final conflict = NativeConflictMetadata(
        conflictId: conflictId,
        objectId: input.object,
        type: input.type,
        baseRevision: baseline.status == NativeCommonBaselineStatus.unique
            ? baseline.maximalCommonAncestors.single.contentId
            : null,
        localRevision: input.local,
        remoteRevision: input.remote,
        sourceDevice: proof['sourceDeviceId'] as String,
        timestampMillis: proof['observedAtMillis'] as int,
      );
      protection?.conflict(catalogId, conflict);
      records.add(
        store.conflictsPut(
          catalogId,
          'note-receipt:${sha256.convert(encodeJson([result.key.toJson(), input.transaction, input.object]))}',
          conflict,
          expectedRevision: 0,
          expectedSequence: store.metadataSequence,
        ),
      );
    }
    return List.unmodifiable(records);
  }

  /// Each recovery pass scans a fixed journal prefix. Empty pages can still
  /// advance; the SDK cursor, not the number of returned tasks, ends the pass.
  Stream<NativeOutboundRecoveryEntry> recoverOutbound({
    int scanLimit = 128,
    bool pendingOnly = true,
  }) async* {
    final through = store.metadataSequence;
    var after = 0;
    while (true) {
      final page = store.recoveryOutbound(
        afterSequence: after,
        throughSequence: through,
        scanLimit: scanLimit,
        pendingOnly: pendingOnly,
      );
      for (final entry in page.entries) {
        yield entry;
      }
      if (!page.hasMore) return;
      after = page.nextSequence;
    }
  }

  /// Includes previously confirmed receipts. The business executor must still
  /// reconcile every original key against its current durable business epoch.
  Stream<NativeInboundRecoveryEntry> recoverInbound({
    int scanLimit = 128,
  }) async* {
    final through = store.metadataSequence;
    var after = 0;
    while (true) {
      final page = store.recoveryInbound(
        afterSequence: after,
        throughSequence: through,
        scanLimit: scanLimit,
      );
      for (final entry in page.entries) {
        yield entry;
      }
      if (!page.hasMore) return;
      after = page.nextSequence;
    }
  }
}
