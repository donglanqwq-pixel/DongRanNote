import 'package:crypto/crypto.dart';

import '../data/library_models.dart';
import 'native_sync_sdk.dart';
import 'note_sync_outbound_index.dart';

extension NotePendingSnapshots on NoteSyncOutboundIndex {
  /// Hints for reconstructing legacy combined snapshots, never proof of
  /// delivery. Only cold starts lose the in-memory transaction index.
  List<Set<String>> pendingSnapshotHolds() {
    final result = <Set<String>>[];
    for (final task in pending) {
      if (!task.batchId.startsWith('note-library:') ||
          task.payloadBytes < 8 * 1024 * 1024) {
        continue;
      }
      final hold = store.contentHold(
        NoteSyncContentHolds.taskOwner(task.batchId),
      );
      if (hold.contentIds.length > 1) result.add(hold.contentIds.toSet());
    }
    return result;
  }
}

/// Reference registration on the original SDK executor. Provider bodies stay in
/// the original Note store; this adapter neither creates a queue nor runs GC.
class NoteSyncContentHolds {
  const NoteSyncContentHolds(this.store);
  final NativeBatchStore store;

  static String headOwner(String epoch, String objectId) =>
      'note-head:${sha256.convert(encodeJson([epoch, objectId]))}';
  static String taskOwner(String batchId) => 'note-task:$batchId';
  static String conflictOwner(String catalog, String conflictId) =>
      'note-conflict:${sha256.convert(encodeJson([catalog, conflictId]))}';
  static String receiptOwner(Map<String, dynamic> key) =>
      'note-receipt-body:${sha256.convert(encodeJson(key))}';

  /// The initial read settles any previous uncertain SDK commit. If it cannot
  /// settle, this operation fails before issuing a different intent. The exact
  /// owner/revision/set determine the operation ID, including across reopen.
  /// Successful replacement is followed by a current read: replaying an old
  /// operation is not evidence that its references are still protected.
  NativeContentHold ensure(String owner, Iterable<String> contentIds) =>
      _ensure(owner, contentIds, store.contentHold(owner));

  NativeContentHold _ensure(
    String owner,
    Iterable<String> contentIds,
    NativeContentHold current,
  ) {
    final wanted = contentIds.toSet().toList()..sort();
    if (_same(current.contentIds, wanted)) return current;
    final operation =
        'note-hold:${sha256.convert(encodeJson([owner, current.revision, wanted]))}';
    store.replaceContentHold(
      operationId: operation,
      ownerId: owner,
      contentIds: wanted,
      expectedRevision: current.revision,
    );
    final actual = store.contentHold(owner);
    if (!_same(actual.contentIds, wanted)) {
      throw StateError('正文保护已变化，保留原正文等待对账');
    }
    return actual;
  }

  static bool _same(List<String> left, List<String> right) =>
      left.length == right.length && left.toSet().containsAll(right);

  void heads(
    Map<String, Map<String, String>> byEpoch, {
    String? authoritativeEpoch,
  }) {
    for (final epoch in byEpoch.entries) {
      for (final head in epoch.value.entries) {
        final owner = headOwner(epoch.key, head.key);
        final current = store.contentHold(owner);
        _ensure(owner, {
          if (epoch.key != authoritativeEpoch) ...current.contentIds,
          head.value,
        }, current);
      }
    }
    // Only a fresh, unchanged SDK window under an actual business epoch pin
    // authorizes replacing this epoch's old head. Stale input/old epochs retain
    // their references; absence is never evidence of safe release.
  }

  void conflict(String catalog, NativeConflictMetadata metadata) {
    if (metadata.state != NativeConflictState.open) return;
    ensure(conflictOwner(catalog, metadata.conflictId), [
      metadata.localRevision,
      metadata.remoteRevision,
      if (metadata.baseRevision != null) metadata.baseRevision!,
    ]);
  }

  /// Rebuild missing legacy task registration conservatively from the original
  /// provider inventory. Existing tasks expose no public payload/ref lookup;
  /// an absent registration is never evidence that those bodies are unused.
  void outbound(
    Iterable<String> retainedContentIds, {
    NoteSyncOutboundIndex? index,
    bool releaseOnly = false,
  }) {
    final tasks = index ?? NoteSyncOutboundIndex(store);
    tasks.reviewTaskHolds((task) {
      // Ordinary exports are already owned by the SDK file custody. Their
      // fileTransfer task must not pin unrelated Note revision history.
      if (tasks.plan(task.batchId)?.service == 'fileTransfer') {
        return true;
      }
      final complete =
          task.targets.isNotEmpty &&
          task.targets.every(
            (target) =>
                target.cancelled ||
                (target.stage == NativeBatchStage.applied &&
                    store.applicationReceipt(task.batchId, target.deviceId) !=
                        null),
          );
      final owner = taskOwner(task.batchId);
      final existing = store.contentHold(owner);
      if (complete) {
        if (existing.contentIds.isNotEmpty) _ensure(owner, const [], existing);
      } else if (!releaseOnly && existing.contentIds.isEmpty) {
        _ensure(owner, retainedContentIds, existing);
      }
      return complete;
    }, releaseOnly: releaseOnly);
  }
}
