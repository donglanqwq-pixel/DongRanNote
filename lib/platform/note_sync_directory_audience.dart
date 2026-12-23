import 'native_sync_sdk.dart';

/// The caller binds readPage to the original center, group and library store.
/// These are inbound write grants, never peer history or outgoing permissions.
List<NativeBatchWriteGrant> readNoteSyncDirectorySources({
  required NativeBatchWriteGrantPage Function(NativeLinkEndpoint? after)
  readPage,
  required String applicationId,
  required String installationId,
  required int nowMs,
  required bool Function(NativeLinkEndpoint) denied,
}) {
  final sources = <NativeBatchWriteGrant>[];
  NativeLinkEndpoint? after;
  do {
    final page = readPage(after);
    for (final grant in page.grants) {
      final sender = grant.sender;
      if (sender.applicationId == applicationId &&
          sender.installationId != installationId &&
          grant.state.isActiveAt(nowMs) &&
          !denied(sender)) {
        sources.add(grant);
      }
    }
    after = page.nextAfter;
  } while (after != null);
  return sources;
}

Set<String> noteSyncDirectoryAudience({
  required Iterable<String> outgoingDevices,
  required Iterable<NativeBatchWriteGrant> inboundSources,
}) => {
  ...outgoingDevices,
  for (final grant in inboundSources) grant.sender.deviceId,
};
