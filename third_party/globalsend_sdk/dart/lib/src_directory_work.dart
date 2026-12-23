part of 'globalsend_native.dart';

/// Network operations on the original center owner, suitable for a host worker.
/// Retain that owner until return; none of these functions opens or closes it.
extension NativeCenterDirectoryWork on GlobalSendNative {
  Uint8List listDirectoryForCenterWork(
    NativeCenterRefreshWork work, {
    required String groupId,
    required String service,
    String after = '',
  }) => NativeCenterClient._(
    _CenterApi(this),
    work._centerId,
  ).listDirectory(groupId, service: service, after: after);

  Uint8List listDeviceCatalogForCenterWork(
    NativeCenterRefreshWork work, {
    required String groupId,
    String after = '',
  }) => NativeCenterClient._(
    _CenterApi(this),
    work._centerId,
  ).listDeviceCatalogPage(groupId, after: after);

  /// Advertise an already bound sync listener, not permission to write spaces.
  /// Empty audience withdraws only syncBatch, preserving the other services.
  int? updateSyncDirectoryForCenterWork(
    NativeCenterRefreshWork work, {
    required String groupId,
    required String address,
    required int port,
    required List<String> audience,
  }) {
    final center = NativeCenterClient._(_CenterApi(this), work._centerId);
    if (audience.isEmpty) {
      center.withdrawDirectory(groupId, service: 'syncBatch');
      return null;
    }
    return center.publishDirectory(
      Uint8List.fromList(
        utf8.encode(
          jsonEncode({
            'groupId': groupId,
            'audience': audience,
            'service': 'syncBatch',
            'capabilities': ['syncBatch'],
            'addresses': [
              {'ip': address, 'port': port},
            ],
          }),
        ),
      ),
    );
  }
}

extension NativeCenterVerifiedDirectorySnapshot on NativeCenterClient {
  /// Restore a worker-returned or cached snapshot through the native verifier.
  /// Raw JSON is not trusted: issuer, instance, group, audience and every peer
  /// membership are checked again. The resulting page belongs to this owner.
  /// It grants no access and does not renew an advertisement or membership.
  NativeDirectoryPage restoreDirectoryHints(
    Uint8List raw, {
    required String groupId,
    required String service,
    String after = '',
  }) {
    _requireLive();
    _identityLength(raw.length, 262144);
    final restore = _api.core._library
        .lookupFunction<
          Int32 Function(
            Uint64,
            _IdentityView,
            _IdentityView,
            _IdentityView,
            _IdentityView,
            Pointer<Uint64>,
          ),
          int Function(
            int,
            _IdentityView,
            _IdentityView,
            _IdentityView,
            _IdentityView,
            Pointer<Uint64>,
          )
        >('gs_center_directory_restore_hints');
    return using((arena) {
      final output = arena<Uint64>();
      _check(
        restore(
          _handle,
          _identityBytes(_identityEncoded(groupId, 128), arena),
          _identityBytes(_identityEncoded(after, 128), arena),
          _identityBytes(_identityEncoded(service, 16), arena),
          _identityBytes(raw, arena),
          output,
        ),
      );
      try {
        return NativeDirectoryPage._(this, output.value, groupId, service);
      } catch (_) {
        _textCheck(_api.directory.release(output.value));
        rethrow;
      }
    });
  }
}
