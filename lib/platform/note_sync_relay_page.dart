import 'native_sync_sdk.dart';

/// A relay page can ask about the same batch before and after it arrives.
/// Native callbacks are synchronous. Apply unknown batches only after the
/// poll returns; never offer a proof from another library or restored epoch.
Map<String, Object> readNoteRelayPage({
  required String epoch,
  required Map<(String, String), NativeBatchBusinessReceipt> proofs,
  required NativeRelayFilePoll Function(
    NativeBatchReceived received,
    NativeBatchApplicationLookup lookup,
  )
  poll,
}) {
  final pending = <(String, String)>{};
  final used = <(String, String)>{};
  final result = poll((source, batch) => pending.add((source, batch)), (key) {
    final id = (key.sourceReplicaId, key.batchId);
    final actual = proofs[id];
    if (actual == null) {
      pending.add(id);
      return null;
    }
    final wanted = NativeBatchApplicationKey(
      applicationId: key.applicationId,
      spaceId: key.spaceId,
      replicaId: key.replicaId,
      businessEpoch: epoch,
      sourceReplicaId: key.sourceReplicaId,
      batchId: key.batchId,
      contentDigest: key.contentDigest,
    );
    if (!wanted.matches(actual.key)) {
      throw GlobalSendNativeException(NativeCallStatus.recoveryRequired.index);
    }
    used.add(id);
    return actual;
  });
  return {
    'nextAfter': result.nextAfter,
    'retryAfterMs': result.retryAfterMs,
    'transferStatus': result.transferStatus,
    'received': [
      for (final (source, batch) in pending)
        {'sourceReplicaId': source, 'batchId': batch},
    ],
    'lookups': const [],
    'used': [
      for (final (source, batch) in used)
        {'sourceReplicaId': source, 'batchId': batch},
    ],
  };
}
