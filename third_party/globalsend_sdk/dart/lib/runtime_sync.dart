part of 'globalsend_runtime.dart';

/// Business-owned facts from one authenticated installation. The same
/// version or bytes on a different installation never authorize reuse here.
typedef RuntimePeer = ({
  String instanceId,
  String groupId,
  String deviceId,
  String installationId,
  String replicaId,
  String businessEpoch,
  NativeSyncDataset dataset,
});

typedef RuntimeContent = ({String id, int length});
typedef RuntimeFormat = ({String id, int version});

/// Only usable heads and retained attachments, not offered or RECEIVED data.
final class RuntimeInventory {
  RuntimeInventory({
    required this.peer,
    required Iterable<NativeArchivedRevision> heads,
    required Iterable<RuntimeFormat> formats,
    Iterable<RuntimeContent> retained = const [],
  }) : heads = _index(heads),
       formats = Set.unmodifiable(formats),
       retained = Set.unmodifiable(retained);
  final RuntimePeer peer;
  final Map<String, NativeArchivedRevision> heads;
  final Set<RuntimeFormat> formats;
  final Set<RuntimeContent> retained;

  static Map<String, NativeArchivedRevision> _index(
    Iterable<NativeArchivedRevision> heads,
  ) {
    final result = <String, NativeArchivedRevision>{};
    for (final revision in heads) {
      if (result.containsKey(revision.objectId))
        throw ArgumentError('Ambiguous target head');
      result[revision.objectId] = revision;
    }
    return Map.unmodifiable(result);
  }
}

final class RuntimeTransaction {
  RuntimeTransaction(this.id, Iterable<NativeArchivedRevision> revisions)
    : revisions = List.unmodifiable(revisions) {
    if (id.isEmpty || this.revisions.isEmpty)
      throw ArgumentError('Missing business transaction');
  }

  /// Stable across a lost notification, snapshot reconciliation and restart.
  final String id;
  final List<NativeArchivedRevision> revisions;
}

/// One application-format transaction. Attachments are immutable, readable
/// leases until admission is known. A content reference is not a path.
final class RuntimeEncoding {
  RuntimeEncoding(
    Uint8List bytes, {
    Map<RuntimeContent, NativeBatchAttachment> bodies = const {},
  }) : bytes = Uint8List.fromList(bytes).asUnmodifiableView(),
       bodies = Map.unmodifiable(bodies) {
    if (bodies.entries.any(
          (e) =>
              e.key.id.isEmpty ||
              e.key.length < 0 ||
              e.key.length != e.value.byteLength,
        ) ||
        bodies.values.map((e) => e.attachmentId).toSet().length !=
            bodies.length) {
      throw ArgumentError('Invalid attachment manifest');
    }
  }
  final Uint8List bytes;
  final Map<RuntimeContent, NativeBatchAttachment> bodies;
  int get byteLength => bodies.keys.fold(bytes.length, (n, b) => n + b.length);
}

/// A delta is usable only with a known common format and exact direct parents.
/// Return null for unreadable baselines. Restoration returns the canonical full
/// transaction, including references to the same logical attachments.
abstract interface class RuntimeDeltaCodec {
  RuntimeFormat get format;
  Future<Uint8List?> encode(
    RuntimeTransaction updates,
    Map<String, NativeArchivedRevision> parents,
    Uint8List snapshot,
  );
  Future<Uint8List> restore(
    Map<String, NativeArchivedRevision> parents,
    Uint8List delta,
  );
}

enum RuntimeSyncAction {
  upToDate,
  alreadyAccepted,
  snapshot,
  delta,
  requiresUpgrade,
  blocked,
}

final class RuntimeSyncPlan {
  const RuntimeSyncPlan._(
    this._space,
    this._conflictingInventory,
    this.peer,
    this.transaction,
    this.status,
    this.action,
    this.encoding,
    this.reusedBytes,
    this.batchId,
  );
  final RuntimeSyncSpace _space;
  final RuntimeInventory? _conflictingInventory;
  final RuntimePeer peer;
  final RuntimeTransaction transaction;
  final NativeSyncPlanStatus status;
  final RuntimeSyncAction action;
  final RuntimeEncoding? encoding;
  final int reusedBytes;
  final String batchId;
  int? get logicalBytes =>
      encoding?.byteLength ?? (action == RuntimeSyncAction.upToDate ? 0 : null);
}

final class RuntimeSyncSpace {
  RuntimeSyncSpace({
    required this.core,
    required this.store,
    required this.dataset,
    required this.instanceId,
    required this.groupId,
    required this.localEpoch,
    required this.snapshotFormat,
    required this.snapshot,
    required this.requireCurrent,
    this.delta,
    this.onAccepted,
  }) {
    if (store.owner?.applicationId != dataset.applicationId ||
        store.owner?.spaceId != dataset.spaceId ||
        dataset.spaceId == nativeFileInboxSpace) {
      throw ArgumentError('Wrong object store');
    }
  }

  final GlobalSendNative core;
  final NativeBatchStore store;
  final NativeSyncDataset dataset;
  final String instanceId, groupId, localEpoch;
  final RuntimeFormat snapshotFormat;
  final Future<RuntimeEncoding> Function(RuntimeTransaction) snapshot;
  final RuntimeDeltaCodec? delta;

  /// Recheck the current identity, target epoch, version cut, attachments
  /// and grant on the business executor. Throw on a changed assumption.
  final void Function(RuntimePeer, RuntimeTransaction) requireCurrent;
  final void Function()? onAccepted;

  Future<RuntimeSyncPlan> preview(
    RuntimeTransaction transaction,
    RuntimeInventory inventory,
  ) async {
    final peer = inventory.peer;
    if (peer.instanceId != instanceId ||
        peer.groupId != groupId ||
        [
          peer.deviceId,
          peer.installationId,
          peer.replicaId,
          peer.businessEpoch,
          localEpoch,
          instanceId,
          groupId,
        ].any((id) => id.isEmpty)) {
      throw ArgumentError('Installation or account scope mismatch');
    }
    final selection = core.reconcileTransaction(
      source: dataset,
      revisions: transaction.revisions,
      target: peer.dataset,
      confirmed: [
        for (final r in transaction.revisions) ?inventory.heads[r.objectId],
      ],
    );
    // The identity depends on the logical operation, never the chosen
    // encoding, observed path, clock or current set of other recipients.
    final identity = jsonEncode([
      instanceId,
      groupId,
      dataset.applicationId,
      dataset.spaceId,
      dataset.historyEpoch,
      store.owner!.replicaId,
      localEpoch,
      transaction.id,
      for (final revision in transaction.revisions)
        [
          revision.objectId,
          revision.contentId,
          revision.deleted,
          for (final replica in revision.version.keys.toList()..sort())
            [replica, revision.version[replica]],
        ],
      peer.deviceId,
      peer.installationId,
      peer.replicaId,
      peer.businessEpoch,
    ]);
    final batchId = 'sync:${core.sha256Hex(utf8.encode(identity))}';
    RuntimeSyncPlan result(
      RuntimeSyncAction action, {
      RuntimeEncoding? encoding,
      int reused = 0,
    }) => RuntimeSyncPlan._(
      this,
      selection.status == NativeSyncPlanStatus.conflicted ? inventory : null,
      peer,
      transaction,
      selection.status,
      action,
      encoding,
      reused,
      batchId,
    );
    if (selection.status != NativeSyncPlanStatus.ready)
      return result(RuntimeSyncAction.blocked);
    final changes = <NativeArchivedRevision>[];
    final bases = <String, NativeArchivedRevision>{};
    for (var i = 0; i < selection.changes.length; i++) {
      final item = transaction.revisions[i];
      switch (selection.changes[i]) {
        case NativeSyncChange.unchanged:
        case NativeSyncChange.stale:
          continue;
        case NativeSyncChange.directParent:
          bases[item.objectId] = inventory.heads[item.objectId]!;
          changes.add(item);
        case NativeSyncChange.delete:
        case NativeSyncChange.snapshot:
          changes.add(item);
      }
    }
    if (changes.isEmpty) return result(RuntimeSyncAction.upToDate);
    final existing = store.dispatchEvidence(batchId, peer.deviceId);
    if (existing != null) {
      if (existing.groupId != groupId ||
          existing.instanceId != instanceId ||
          existing.service != 'syncBatch' ||
          existing.target.applicationId != dataset.applicationId ||
          existing.target.spaceId != dataset.spaceId ||
          existing.target.installationId != peer.installationId) {
        throw StateError('Stored dispatch target changed');
      }
      // Never resubmit a cancelled or already applied transaction under a
      // new encoding. A contradictory peer inventory needs reconciliation.
      if (existing.cancelled || existing.stage == NativeBatchStage.applied) {
        return result(RuntimeSyncAction.blocked);
      }
      return result(RuntimeSyncAction.alreadyAccepted);
    }
    if (!inventory.formats.contains(snapshotFormat))
      return result(RuntimeSyncAction.requiresUpgrade);
    final updates = RuntimeTransaction(transaction.id, changes);
    final full = await snapshot(updates);
    final bodies = Map.of(full.bodies)
      ..removeWhere((body, _) => inventory.retained.contains(body));
    final reused = full.bodies.keys
        .where(inventory.retained.contains)
        .fold(0, (n, b) => n + b.length);
    final codec = delta;
    if (codec != null &&
        bases.length == changes.length &&
        inventory.formats.contains(codec.format)) {
      final parents = Map<String, NativeArchivedRevision>.unmodifiable(bases);
      final patch = await codec.encode(updates, parents, full.bytes);
      if (patch != null && patch.length < full.bytes.length) {
        final encoded = RuntimeEncoding(patch, bodies: bodies);
        final restored = await codec.restore(parents, encoded.bytes);
        if (!_equalBytes(restored, full.bytes))
          throw StateError('Delta failed round-trip verification');
        return result(
          RuntimeSyncAction.delta,
          encoding: encoded,
          reused: reused,
        );
      }
    }
    return result(
      RuntimeSyncAction.snapshot,
      encoding: bodies.length == full.bodies.length
          ? full
          : RuntimeEncoding(full.bytes, bodies: bodies),
      reused: reused,
    );
  }

  /// No mutation for blocked plans. Retry an uncertain admission with this
  /// exact object. Never infer a remote commit from local acceptance.
  void admit(RuntimeSyncPlan plan) {
    if (!identical(plan._space, this))
      throw ArgumentError('Wrong store or space');
    final encoding = plan.encoding;
    if (encoding == null) throw StateError('No submittable operation');
    final peer = plan.peer;
    final before = store.metadataSequence;
    requireCurrent(peer, plan.transaction);
    try {
      store.submitDispatched(
        batchId: plan.batchId,
        payload: encoding.bytes,
        targets: [peer.deviceId],
        attachments: encoding.bodies.values.toList(),
        revisions: plan.transaction.revisions,
        plan: NativeDispatchPlan(
          instanceId: instanceId,
          groupId: groupId,
          targets: [
            NativeDispatchTarget(
              deviceId: peer.deviceId,
              applicationId: dataset.applicationId,
              installationId: peer.installationId,
              spaceId: dataset.spaceId,
            ),
          ],
        ),
        expectedSequence: before,
      );
    } on GlobalSendNativeException catch (error) {
      if (error.callStatus != NativeCallStatus.recoveryRequired ||
          !store.reconcile(plan.batchId))
        rethrow;
    }
    onAccepted?.call();
  }
}

bool _equalBytes(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

typedef RuntimeMergeInput = ({
  NativeArchivedRevision base,
  NativeArchivedRevision local,
  NativeArchivedRevision remote,
});

/// Produce a proposal only. The business writer commits the complete result
/// against the same input versions and emits a new transaction on success.
extension RuntimeMerge on RuntimeSyncSpace {
  Future<RuntimeTransaction?> proposeMerge({
    required RuntimeSyncPlan conflict,
    required int traversalBudget,
    required Future<RuntimeTransaction?> Function(
      RuntimeTransaction original,
      Map<String, RuntimeMergeInput> branches,
    )
    merge,
  }) async {
    final inventory = conflict._conflictingInventory;
    if (!identical(conflict._space, this) ||
        inventory == null ||
        conflict.status != NativeSyncPlanStatus.conflicted) {
      throw ArgumentError(
        'Expected an unresolved conflict on the same installation',
      );
    }
    final original = conflict.transaction;
    final inputs = <String, RuntimeMergeInput>{};
    for (final local in original.revisions) {
      final remote = inventory.heads[local.objectId];
      if (remote == null ||
          core.compare(local.version, remote.version) !=
              NativeCausalOrder.concurrent)
        continue;
      if (local.deleted || remote.deleted) return null;
      for (final branch in [local, remote]) {
        final recorded = store.revisionLookup(branch.objectId, branch.version);
        if (recorded == null ||
            recorded.contentId != branch.contentId ||
            recorded.deleted)
          return null;
      }
      final report = store.revisionCommonBaseline(
        local.objectId,
        local.version,
        remote.version,
        traversalBudget: traversalBudget,
      );
      if (report.status != NativeCommonBaselineStatus.unique ||
          report.maximalCommonAncestors.length != 1 ||
          report.maximalCommonAncestors.single.deleted)
        return null;
      inputs[local.objectId] = (
        local: local,
        remote: remote,
        base: report.maximalCommonAncestors.single,
      );
    }
    if (inputs.isEmpty) return null;
    requireCurrent(conflict.peer, original);
    final proposal = await merge(original, Map.unmodifiable(inputs));
    if (proposal == null) return null;
    requireCurrent(conflict.peer, original);
    if (proposal.id == original.id ||
        proposal.revisions.length != original.revisions.length) {
      throw StateError('Merge requires a new complete transaction');
    }
    final proposed = RuntimeInventory._index(proposal.revisions);
    for (final before in original.revisions) {
      final revision = proposed[before.objectId];
      if (revision == null) throw StateError('Missing transaction member');
      final branches = inputs[before.objectId];
      if (branches == null) {
        if (revision.deleted != before.deleted ||
            revision.contentId != before.contentId ||
            core.compare(revision.version, before.version) !=
                NativeCausalOrder.equal) {
          throw StateError('Merge changed an unrelated object');
        }
        continue;
      }
      for (final parent in [branches.local, branches.remote]) {
        if (revision.deleted ||
            core.compare(revision.version, parent.version) !=
                NativeCausalOrder.after ||
            !revision.parents.any(
              (p) => core.compare(p, parent.version) == NativeCausalOrder.equal,
            )) {
          throw StateError('Merge dropped an input branch');
        }
      }
    }
    final verify = core.reconcileTransaction(
      source: dataset,
      revisions: proposal.revisions,
      target: inventory.peer.dataset,
      confirmed: [
        for (final r in original.revisions) ?inventory.heads[r.objectId],
      ],
    );
    if (verify.status != NativeSyncPlanStatus.ready ||
        verify.changes.contains(NativeSyncChange.stale))
      return null;
    return proposal;
  }
}
