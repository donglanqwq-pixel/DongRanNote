import 'dart:typed_data';

import 'package:flutter/foundation.dart' show compute, listEquals, mapEquals;

import '../core/models.dart';
import '../data/library_repository.dart';
import '../data/note_sync_commit.dart';
import '../data/note_sync_editor_guard.dart';
import '../data/note_sync_message.dart';
import '../data/note_sync_projection.dart';
import '../data/note_sync_revision.dart';
import '../data/page_work_yield.dart'
    if (dart.library.js_interop) '../data/page_work_yield_web.dart';
import '../data/sync_bytes.dart';
import '../data/folder_sync_revision.dart';
import '../data/library_sync_message.dart';
import 'native_sync_sdk.dart';
import 'note_sync_metadata.dart';

part 'note_library_sync_business.dart';
part 'note_library_sync_outgoing.dart';
part 'note_sync_merge_business.dart';

NoteSyncCommitKey noteSyncCommitKey(NativeBatchApplicationKey key) =>
    NoteSyncCommitKey(
      applicationId: key.applicationId,
      spaceId: key.spaceId,
      replicaId: key.replicaId,
      businessEpoch: key.businessEpoch,
      sourceReplicaId: key.sourceReplicaId,
      batchId: key.batchId,
      contentDigest: key.contentDigest,
    );

NativeBatchBusinessReceipt nativeNoteSyncReceipt(NoteSyncCommitReceipt value) =>
    NativeBatchBusinessReceipt(
      key: NativeBatchApplicationKey(
        applicationId: value.key.applicationId,
        spaceId: value.key.spaceId,
        replicaId: value.key.replicaId,
        businessEpoch: value.key.businessEpoch,
        sourceReplicaId: value.key.sourceReplicaId,
        batchId: value.key.batchId,
        contentDigest: value.key.contentDigest,
      ),
      receipt: value.receipt,
    );

/// Owned data crossing from the SDK worker to the one Note business writer.
/// Native handles, callbacks and repository instances never cross this boundary.
class NoteSyncIncomingBatch {
  NoteSyncIncomingBatch({
    required this.key,
    required this.sourceDeviceId,
    required Uint8List payload,
    required Map<String, Uint8List> attachments,
  }) : payload = Uint8List.fromList(payload).asUnmodifiableView(),
       attachments = Map.unmodifiable({
         for (final entry in attachments.entries)
           entry.key: Uint8List.fromList(entry.value).asUnmodifiableView(),
       });

  NoteSyncIncomingBatch._owned(
    this.key,
    this.sourceDeviceId,
    this.payload,
    this.attachments,
  );

  final NoteSyncCommitKey key;

  /// Null is a legacy SDK batch without authenticated device provenance.
  final String? sourceDeviceId;
  final Uint8List payload;
  final Map<String, Uint8List> attachments;

  /// Execute only on the SDK worker. copyAttachment may synchronously read a
  /// complete resource; the Note UI executor receives only the owned result.
  factory NoteSyncIncomingBatch.read(
    NativeBatchApplication application, {
    required String? sourceDeviceId,
  }) {
    // The SDK already owns the received payload and reports its exact size.
    // Fill one buffer instead of retaining all chunks and copying it twice.
    final body = Uint8List(application.payloadBytes);
    var offset = 0;
    while (offset < body.length) {
      final bytes = application.readPayload(offset: offset);
      if (bytes.isEmpty || offset + bytes.length > body.length) {
        throw const FormatException('同步正文长度不符');
      }
      body.setRange(offset, offset + bytes.length, bytes);
      offset += bytes.length;
    }
    final attachments = <String, Uint8List>{};
    for (var i = 0; i < application.attachmentCount; i++) {
      final descriptor = application.attachment(i);
      if (descriptor == null ||
          attachments.containsKey(descriptor.attachmentId)) {
        throw const FormatException('同步附件清单无效');
      }
      final bytes = BytesBuilder(copy: false);
      application.copyAttachment(
        i,
        onChunk: (chunk) {
          if (bytes.length + chunk.length > descriptor.byteLength) {
            throw const FormatException('同步附件超过声明长度');
          }
          bytes.add(chunk);
          return true;
        },
      );
      if (bytes.length != descriptor.byteLength) {
        throw const FormatException('同步附件长度不符');
      }
      attachments[descriptor.attachmentId] = bytes
          .takeBytes()
          .asUnmodifiableView();
    }
    return NoteSyncIncomingBatch._owned(
      noteSyncCommitKey(application.key),
      sourceDeviceId,
      body.asUnmodifiableView(),
      Map.unmodifiable(attachments),
    );
  }
}

/// Implemented by the foreground business writer, or its application-local RPC
/// proxy on the SDK worker. It is not a network protocol or a second store.
abstract interface class NoteSyncBusinessOwner {
  Future<String> currentEpoch();
  Future<NoteSyncCommitReceipt?> lookup(NoteSyncCommitKey key);
  Future<void> apply(NoteSyncIncomingBatch batch);
}

/// A short in-process epoch pin. The SDK worker creates [release] locally to
/// close the provider's lease through its owner; closures are not sent over RPC.
typedef NoteSyncEpochPin = ({String epoch, Future<void> Function() release});

/// The final epoch pin covers only SDK confirmation: all business RPC and graph
/// preparation precede it. This prevents restore/confirmation races without
/// holding a repository queue across network or waiting on an owner under a pin.
Future<NativeBatchBusinessReceipt?> applyNoteSyncBatch({
  required NativeBatchStore store,
  required String sourceReplicaId,
  required String batchId,
  required NoteSyncBusinessOwner owner,
  required Future<String?> Function(String replicaId) sourceDeviceForReplica,
  required Future<void> Function(NoteSyncCommitReceipt result) onCommitted,
  required Future<NoteSyncEpochPin> Function() acquireConfirmationEpoch,
}) async {
  final business = _NoteNativeBusinessReplica(
    owner,
    sourceDeviceForReplica: sourceDeviceForReplica,
    onCommitted: onCommitted,
    acquireConfirmationEpoch: acquireConfirmationEpoch,
  );
  try {
    return await store.applyReceivedBatch(
      sourceReplicaId: sourceReplicaId,
      batchId: batchId,
      business: business,
    );
  } finally {
    await business._confirmationPin?.release();
  }
}

class _NoteNativeBusinessReplica implements NativeBatchBusinessReplica {
  _NoteNativeBusinessReplica(
    this.owner, {
    required this.sourceDeviceForReplica,
    required this.onCommitted,
    required this.acquireConfirmationEpoch,
  });
  final NoteSyncBusinessOwner owner;
  final Future<String?> Function(String replicaId) sourceDeviceForReplica;
  final Future<void> Function(NoteSyncCommitReceipt result) onCommitted;
  final Future<NoteSyncEpochPin> Function() acquireConfirmationEpoch;
  NoteSyncEpochPin? _confirmationPin;
  bool _committedVerified = false;

  @override
  Future<String> currentEpoch() async {
    if (!_committedVerified) return owner.currentEpoch();
    final pin = _confirmationPin ??= await acquireConfirmationEpoch();
    return pin.epoch;
  }

  @override
  Future<NativeBatchBusinessReceipt?> lookup(
    NativeBatchApplicationKey expected,
  ) async {
    final actual = await owner.lookup(noteSyncCommitKey(expected));
    if (actual == null) return null;
    final native = nativeNoteSyncReceipt(actual);
    if (expected.matches(native.key) &&
        await owner.currentEpoch() == expected.businessEpoch) {
      await onCommitted(actual);
      _committedVerified = true;
    }
    return native;
  }

  @override
  Future<void> applyOnce(NativeBatchApplication application) async {
    final source = await sourceDeviceForReplica(
      application.key.sourceReplicaId,
    );
    if (source != null && source.isEmpty) throw StateError('来源设备身份不能为空字符串');
    await owner.apply(
      NoteSyncIncomingBatch.read(application, sourceDeviceId: source),
    );
  }
}

enum NoteSyncBusinessOutcome { applied, retainedConflict, superseded }

class NoteSyncPreparedOutgoing {
  const NoteSyncPreparedOutgoing._(
    this.revision,
    this.previous,
    this.businessEpoch,
  );
  final NoteSyncRevision revision;
  final NoteSyncRevision? previous;
  final String businessEpoch;

  /// The caller enables delta only after the SDK's original target receipt
  /// proves that target has [previous]. Otherwise send a complete snapshot.
  NoteSyncMessage message({required bool targetHasPrevious}) {
    final base = previous;
    if (!targetHasPrevious ||
        base == null ||
        base.deleted ||
        revision.deleted) {
      return revision.message;
    }
    return NoteSyncMessage.delta(
      base: base.projection!,
      next: revision.projection!,
      baseRevisionId: base.message.revisionId,
      baseVersion: base.message.version,
      revisionId: revision.message.revisionId,
      version: revision.message.version,
    );
  }
}

Object _decodeSyncMessage(Uint8List payload) {
  final json = decodeJsonMap(payload);
  return json['format'] == 'dongrannote.library-sync'
      ? NoteLibrarySyncMessage.fromJson(json)
      : NoteSyncMessage.fromJson(json);
}

typedef _IncomingContent = ({
  NoteSyncMessage message,
  NoteSyncProjection? base,
  Map<String, Uint8List> attachments,
});

NoteSyncRevision _materializeRevision(_IncomingContent input) {
  final message = input.message;
  final projection = message.materialize(
    base: input.base,
    actualBaseRevisionId: message.baseRevisionId,
    receivedAttachments: input.attachments,
  );
  return NoteSyncRevision.fromMessage(message, projection: projection);
}

Future<NoteSyncRevision> _incomingRevision(
  NoteSyncMessage message,
  NoteSyncProjection? base,
  Map<String, Uint8List> received,
) async {
  if (message.kind == NoteSyncMessageKind.delete) {
    return NoteSyncRevision.fromMessage(message);
  }
  // A tiny delta can still require validating a whole notebook. Don't send
  // the rest of the library batch or other notebooks' attachments to compute.
  final attachments = <String, Uint8List>{};
  var size = 0;
  void include(Map<NoteSyncAddress, Uint8List> records) {
    for (final entry in records.entries) {
      size += entry.value.length;
      final key = entry.key;
      if (key.kind == NoteSyncRecordKind.asset &&
          !message.removed.contains(key)) {
        final bytes = received[key.id];
        if (bytes != null) attachments[key.id] = bytes;
      }
    }
  }

  if (base != null) include(base.records);
  include(message.upserts);
  for (final bytes in attachments.values) {
    size += bytes.length;
  }
  final input = (message: message, base: base, attachments: attachments);
  if (size >= 512 * 1024) {
    return compute(
      _materializeRevision,
      input,
      debugLabel: 'notes.sync.validate',
    );
  }
  return _materializeRevision(input);
}

/// Business policy on the existing repository executor. Causal comparison uses
/// the shared native core; structured Note data is never text-merged.
class NoteSyncBusiness implements NoteSyncBusinessOwner {
  NoteSyncBusiness({
    required this.repository,
    required this.sdk,
    required this.replicaId,
    required this.applicationId,
    required this.spaceId,
  });
  final LibraryRepository repository;
  final GlobalSendNative sdk;
  final String replicaId;
  final String applicationId, spaceId;
  final _mergeReads = <String, _MergeRead>{};
  final _retainedLibraryNotes = <String, _RetainedLibraryNote>{};
  _PublishedLibrary? _published;
  List<Set<String>> pendingSnapshotHolds = const [];
  // Hand off only the compact graph of the last successful write to its
  // immediate SDK reconciliation. Never retain notebook or attachment bytes.
  (NoteSyncCommitReceipt, Map<String, NativeArchivedRevision>)? _justCommitted;

  @override
  Future<String> currentEpoch() => repository.syncBusinessEpoch();

  Future<
    ({
      Map<String, Map<String, String>> headsByEpoch,
      Set<String> retainedContentIds,
    })
  >
  contentProtectionSnapshot() async {
    final snapshot = await repository.readLibrarySyncProtectionSnapshot();
    final heads = <String, Map<String, String>>{};
    for (final head in snapshot.heads.notebooks.values) {
      (heads[head.businessEpoch] ??= {})['notebook/${head.noteId}'] =
          head.contentId;
    }
    for (final head in snapshot.heads.folders.values) {
      (heads[head.businessEpoch] ??= {})['folder/${head.folderId}'] =
          head.contentId;
    }
    return (
      headsByEpoch: Map<String, Map<String, String>>.unmodifiable({
        for (final entry in heads.entries)
          entry.key: Map<String, String>.unmodifiable(entry.value),
      }),
      retainedContentIds: snapshot.retainedContentIds,
    );
  }

  @override
  Future<NoteSyncCommitReceipt?> lookup(NoteSyncCommitKey key) =>
      repository.lookupSyncApplication(key);

  /// Supplies compact metadata from the provider's original committed bodies,
  /// without copying media buffers to the SDK worker a second time.
  Future<Map<String, NativeArchivedRevision>> revisionMetadata(
    NoteSyncCommitReceipt result,
  ) async {
    if (result.key.applicationId != applicationId ||
        result.key.spaceId != spaceId ||
        result.key.replicaId != replicaId) {
      throw const StoreConflictException(message: '业务凭据不属于当前同步空间');
    }
    final original = await lookup(result.key);
    if (original == null ||
        !listEquals(
          encodeJson(original.toJson()),
          encodeJson(result.toJson()),
        )) {
      throw const StoreConflictException(message: '业务凭据与原提交不符');
    }
    final recent = _justCommitted;
    if (recent != null &&
        listEquals(
          encodeJson(recent.$1.toJson()),
          encodeJson(original.toJson()),
        )) {
      _justCommitted = null;
      return recent.$2;
    }
    final proof = decodeJsonMap(original.receipt);
    final bodies = <NoteSyncRevision>[];
    final folders = <NoteFolderSyncRevision>[];
    for (final id in (proof['revisionContentIds'] as List).cast<String>()) {
      if (id.startsWith('folder-revision-v1:')) {
        final body = await repository.readSyncFolderRevision(id);
        if (body == null) throw const FormatException('业务凭据引用的文件夹修订正文缺失');
        folders.add(body);
        continue;
      }
      final body = await repository.readSyncRevision(id);
      if (body == null) throw const FormatException('业务凭据引用的修订正文缺失');
      bodies.add(body);
    }
    return Map.unmodifiable({
      ...nativeNoteRevisionMetadata(bodies),
      ...nativeFolderRevisionMetadata(folders),
    });
  }

  /// Prepares owned immutable input on the existing editor/business executor.
  /// [accept] only persists into the SDK's local outbox; it must neither perform
  /// network I/O nor request this repository. Stage any needed bytes from the
  /// supplied preparation. The epoch pin prevents accepting pre-restore input;
  /// ordinary editing is already unlocked while SDK custody is being acquired.
  Future<T> withPreparedOutgoing<T>(
    String noteId,
    Future<T> Function(NoteSyncPreparedOutgoing prepared) accept,
  ) async {
    final repo = repository;
    final prepared = await NoteSyncEditorGuard.forRepository(repo)
        .withSavedEditor(noteId, () async {
          final epoch = await currentEpoch();
          final read = repo.catalogEntry(noteId) == null
              ? null
              : await repo.readCommittedSyncNote(
                  noteId,
                  shouldContinue: () => true,
                );
          if (read == null && repo.catalogEntry(noteId) != null) {
            throw const StoreConflictException(message: '发送准备期间笔记已改变');
          }
          final projection = await _projection(read);
          final head = await repo.syncHead(noteId);
          final previous = head == null
              ? null
              : await repo.readSyncRevision(head.contentId);
          if (head != null && previous == null) {
            throw const FormatException('同步当前修订正文缺失');
          }
          if (previous == null && projection == null) {
            throw const FormatException('笔记不存在');
          }
          if (previous != null &&
              head!.businessEpoch == epoch &&
              await _sameProjection(previous.projection, projection)) {
            return NoteSyncPreparedOutgoing._(previous, null, epoch);
          }
          final revision = await _retainLocal(
            noteId: noteId,
            epoch: epoch,
            head: head,
            previous: previous,
            read: read,
            projection: projection,
          );
          return NoteSyncPreparedOutgoing._(revision, previous, epoch);
        });
    final pin = await repo.acquireSyncEpochLease();
    try {
      if (pin.epoch != prepared.businessEpoch) {
        throw const StoreConflictException(message: '资料库已恢复，需要重新准备发送');
      }
      return await accept(prepared);
    } finally {
      pin.close();
    }
  }

  Future<NoteSyncProjection?> _projection(
    CommittedNoteSyncRead? read, {
    bool Function()? shouldContinue,
  }) async {
    if (read == null) return null;
    final attachments = <String, Uint8List>{};
    for (final id in read.assets.keys) {
      final bytes = await repository.readSyncAttachment(
        read,
        id,
        shouldContinue: shouldContinue ?? () => true,
      );
      if (bytes == null) {
        throw const StoreConflictException(message: '同步准备期间本地笔记已改变');
      }
      attachments[id] = bytes;
    }
    final snapshot = LibrarySnapshot(
      notebooks: [read.notebook],
      folders: read.folders,
      settings: const {},
      assets: read.assets,
      assetBytes: attachments,
    );
    // Match the save path's ink budget. Pass only owned data to the worker,
    // never the committed read (which retains the repository).
    var points = 0;
    for (final page in read.notebook.pages) {
      for (final object in page.objects) {
        points += object.points.length;
        if (points > 5000) {
          return compute(
            NoteSyncProjection.fromSnapshot,
            snapshot,
            debugLabel: 'notes.sync.project',
          );
        }
      }
    }
    return NoteSyncProjection.fromSnapshot(snapshot);
  }

  Future<bool> _sameProjection(
    NoteSyncProjection? left,
    NoteSyncProjection? right, {
    bool ignoreFolders = false,
    bool ignoreAssetFilenames = false,
  }) async {
    if (identical(left, right)) return true;
    if (left == null || right == null) return false;
    if (left.noteId != right.noteId) {
      throw ArgumentError('对象增量必须属于同一本笔记');
    }
    // Equality needs no wire delta. Stop at the first changed record, before
    // walking unchanged strokes or comparing the original PDF/image bytes.
    if (!ignoreFolders && left.records.length != right.records.length) {
      return false;
    }
    final slice = Stopwatch()..start();
    for (final entry in right.records.entries) {
      if (slice.elapsedMicroseconds >= 2000) {
        await yieldPageWork();
        slice.reset();
      }
      if (ignoreFolders && entry.key.kind == NoteSyncRecordKind.folder) {
        continue;
      }
      final previous = left.records[entry.key];
      if (previous == null) return false;
      final same = entry.value.length < 64 * 1024
          ? listEquals(previous, entry.value)
          : await sameSyncBytes(previous, entry.value);
      if (same) continue;
      if (!ignoreAssetFilenames || entry.key.kind != NoteSyncRecordKind.asset) {
        return false;
      }
      // The CAS keeps the first local filename for shared bytes.
      final before = decodeJsonMap(previous)..remove('filename');
      final after = decodeJsonMap(entry.value)..remove('filename');
      if (!mapEquals(before, after)) return false;
    }
    if (ignoreFolders) {
      for (final key in left.records.keys) {
        if (slice.elapsedMicroseconds >= 2000) {
          await yieldPageWork();
          slice.reset();
        }
        if (key.kind != NoteSyncRecordKind.folder &&
            !right.records.containsKey(key)) {
          return false;
        }
      }
    }
    for (final entry in right.attachments.entries) {
      final previous = left.attachments[entry.key];
      if (previous == null || !await sameSyncBytes(previous, entry.value)) {
        return false;
      }
    }
    return true;
  }

  /// Retains unsent local edits as an actual local revision before comparing an
  /// incoming branch, so a recent stroke cannot be mistaken for old content.
  Future<NoteSyncRevision> _retainLocal({
    required String noteId,
    required String epoch,
    required NoteSyncHead? head,
    required NoteSyncRevision? previous,
    required CommittedNoteSyncRead? read,
    required NoteSyncProjection? projection,
  }) async {
    final version = <String, int>{...?previous?.message.version};
    final next = (version[replicaId] ?? 0) + 1;
    if (next > 9007199254740991) throw StateError('同步副本计数已达上限');
    version[replicaId] = next;
    final parents = [if (previous != null) previous.message.version];
    final revisionId = newId('revision');
    final message = projection == null
        ? NoteSyncMessage.delete(
            noteId: noteId,
            revisionId: revisionId,
            version: version,
            parents: parents,
          )
        : NoteSyncMessage.snapshot(
            projection: projection,
            revisionId: revisionId,
            version: version,
            parents: parents,
          );
    final revision = NoteSyncRevision.fromMessage(
      message,
      projection: projection,
    );
    await repository.saveSyncRevision(
      update: NoteSyncRevisionUpdate(
        revision: revision,
        expectedHead: head,
        selectHead: true,
      ),
      expectedBusinessEpoch: epoch,
      expectedRestoreEpoch: repository.restoreEpoch,
      localRead: read,
    );
    return revision;
  }

  // Only immutable remote records and their explicitly named parent are
  // needed for validation. Keep this work out of the editor save barrier.
  Future<NoteSyncRevision> _prepareIncoming(
    NoteSyncMessage message,
    NoteSyncIncomingBatch batch,
  ) async {
    NoteSyncProjection? base;
    if (message.kind == NoteSyncMessageKind.delta) {
      final body = await repository.readSyncRevision(
        NoteSyncRevision.contentIdFor(message.noteId, message.baseRevisionId!),
      );
      if (body == null ||
          body.deleted ||
          sdk.compare(body.message.version, message.parents.single) !=
              NativeCausalOrder.equal) {
        throw const NoteSyncBaseMissingException();
      }
      base = body.projection;
    }
    return _incomingRevision(message, base, batch.attachments);
  }

  @override
  Future<void> apply(NoteSyncIncomingBatch batch) async {
    if (await lookup(batch.key) != null) return;
    final decoded = batch.payload.length >= 512 * 1024
        ? await compute(
            _decodeSyncMessage,
            batch.payload,
            debugLabel: 'notes.sync.decode',
          )
        : _decodeSyncMessage(batch.payload);
    if (decoded is NoteLibrarySyncMessage) {
      return _applyLibrary(batch, decoded);
    }
    final message = decoded as NoteSyncMessage;
    final revision = await _prepareIncoming(message, batch);
    final repo = repository;
    await NoteSyncEditorGuard.forRepository(
      repo,
    ).withSavedEditor(message.noteId, () async {
      if (await lookup(batch.key) != null) return;
      final epoch = await currentEpoch();
      if (epoch != batch.key.businessEpoch ||
          batch.key.replicaId != replicaId ||
          batch.key.applicationId != applicationId ||
          batch.key.spaceId != spaceId) {
        throw const StoreConflictException(message: '同步业务代次或副本身份已改变');
      }
      final restoreEpoch = repo.restoreEpoch;
      final read = repo.catalogEntry(message.noteId) == null
          ? null
          : await repo.readCommittedSyncNote(
              message.noteId,
              shouldContinue: () => true,
            );
      if (read == null && repo.catalogEntry(message.noteId) != null) {
        throw const StoreConflictException(message: '同步准备期间本地笔记已改变');
      }
      final local = await _projection(read);
      var head = await repo.syncHead(message.noteId);
      var selected = head == null
          ? null
          : await repo.readSyncRevision(head.contentId);
      if (head != null && selected == null) {
        throw const FormatException('同步当前修订正文缺失');
      }
      final incoming = revision.projection;
      // A new notebook carries no causal baseline for an already existing
      // shared ancestor. Do not overwrite other notebooks' folder metadata.
      if (local == null && incoming != null) {
        final folders = {for (final folder in repo.folders) folder.id: folder};
        for (final entry in incoming.records.entries) {
          if (entry.key.kind != NoteSyncRecordKind.folder) continue;
          final folder = NoteFolder.fromJson(decodeJsonMap(entry.value));
          final existing = folders[folder.id];
          if (existing != null &&
              !listEquals(
                encodeJson(existing.toJson()),
                encodeJson(folder.toJson()),
              )) {
            throw const StoreConflictException(
              message: '共享文件夹已有不同内容，需要先对齐文件夹修订',
            );
          }
        }
      }
      final retained = <String>[];
      if ((selected != null &&
              (head!.businessEpoch != epoch ||
                  !await _sameProjection(selected.projection, local))) ||
          (selected == null && local != null)) {
        selected = await _retainLocal(
          noteId: message.noteId,
          epoch: epoch,
          head: head,
          previous: selected,
          read: read,
          projection: local,
        );
        retained.add(selected.contentId);
        head = await repo.syncHead(message.noteId);
      }
      final order = selected == null
          ? NativeCausalOrder.after
          : sdk.compare(message.version, selected.message.version);
      if (order == NativeCausalOrder.equal &&
          selected!.contentId != revision.contentId) {
        throw const StoreConflictException(message: '同一同步版本引用了不同修订');
      }
      final adopt = order == NativeCausalOrder.after;
      final outcome = adopt
          ? NoteSyncBusinessOutcome.applied
          : order == NativeCausalOrder.concurrent
          ? NoteSyncBusinessOutcome.retainedConflict
          : NoteSyncBusinessOutcome.superseded;
      retained.add(revision.contentId);
      if (selected != null && !retained.contains(selected.contentId)) {
        retained.add(selected.contentId);
      }
      final result = NoteSyncCommitReceipt(
        key: batch.key,
        receipt: encodeJson({
          'format': 'dongrannote.applied',
          'schemaVersion': 1,
          'noteId': message.noteId,
          'revisionId': message.revisionId,
          'outcome': outcome.name,
          'selectedContentId': selected?.contentId,
          'sourceDeviceId': batch.sourceDeviceId,
          'observedAtMillis': DateTime.now().toUtc().millisecondsSinceEpoch,
          'revisionContentIds': retained,
        }),
      );
      final committed = await repo.commitSyncApplication(
        noteId: message.noteId,
        result: result,
        expectedRestoreEpoch: restoreEpoch,
        localRead: read,
        syncRecords: const {},
        revisionUpdate: NoteSyncRevisionUpdate(
          revision: revision,
          expectedHead: head,
          selectHead: adopt,
        ),
        snapshot: adopt && !await _sameProjection(local, incoming)
            ? incoming?.toSnapshot()
            : null,
        deleteNote: adopt && revision.deleted && local != null,
      );
      if (identical(committed, result)) {
        _justCommitted = (
          result,
          nativeNoteRevisionMetadata([revision, ?selected]),
        );
      }
    });
  }
}
