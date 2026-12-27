part of 'globalsend_native.dart';

/// Network operations on the original center owner, suitable for a host worker.
/// Retain that owner until return; none of these functions opens or closes it.
extension NativeCenterDirectoryWork on GlobalSendNative {
  int setSyncServicePausedForCenterWork(
    NativeCenterRefreshWork work, {
    required String groupId,
    required bool paused,
    List<String> audience = const [],
  }) => NativeCenterClient._(
    _CenterApi(this),
    work._centerId,
  ).setSyncServicePaused(groupId: groupId, paused: paused, audience: audience);

  int syncPauseRemainingForCenterWork(
    NativeCenterRefreshWork work, {
    required String groupId,
    required NativeLinkEndpoint target,
  }) => NativeCenterClient._(
    _CenterApi(this),
    work._centerId,
  ).syncPauseRemaining(groupId: groupId, target: target);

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

extension NativeCenterSyncPause on NativeCenterClient {
  /// Declare only this installation's syncBatch service paused. Empty audience
  /// reuses the center's current published sync audience; no audience means
  /// no declaration. Returns remaining validity in ms, or zero (unknown).
  /// Clear when restoring service. Does not imply the device is offline.
  int setSyncServicePaused({
    required String groupId,
    required bool paused,
    List<String> audience = const [],
  }) {
    _requireLive();
    if (!_api.core.supportsCenterSyncPause) {
      throw const NativeCenterException(4, 0, -1);
    }
    if (audience.length > 32 || (!paused && audience.isNotEmpty)) {
      throw ArgumentError('Invalid sync pause audience');
    }
    final call = _api.core._library
        .lookupFunction<
          Int32 Function(
            Uint64,
            _IdentityView,
            Uint32,
            Pointer<_IdentityView>,
            UintPtr,
            Pointer<Int64>,
          ),
          int Function(
            int,
            _IdentityView,
            int,
            Pointer<_IdentityView>,
            int,
            Pointer<Int64>,
          )
        >('gs_center_set_sync_paused');
    return using((arena) {
      final devices = audience.isEmpty
          ? nullptr.cast<_IdentityView>()
          : arena<_IdentityView>(audience.length);
      for (var i = 0; i < audience.length; i++) {
        devices[i] = _identityBytes(_identityEncoded(audience[i], 128), arena);
      }
      final remaining = arena<Int64>();
      _check(
        call(
          _handle,
          _identityBytes(_identityEncoded(groupId, 128), arena),
          paused ? 1 : 0,
          devices,
          audience.length,
          remaining,
        ),
      );
      return remaining.value;
    });
  }

  /// Read a currently visible explicit pause for one exact target. Zero means
  /// unknown, not online. No probe, dispatch, polling or approval is performed.
  int syncPauseRemaining({
    required String groupId,
    required NativeLinkEndpoint target,
  }) {
    _requireLive();
    if (!_api.core.supportsCenterSyncPause) {
      throw const NativeCenterException(4, 0, -1);
    }
    final call = _api.core._library
        .lookupFunction<
          Int32 Function(
            Uint64,
            _IdentityView,
            Pointer<_LinkEndpoint>,
            Pointer<Int64>,
          ),
          int Function(
            int,
            _IdentityView,
            Pointer<_LinkEndpoint>,
            Pointer<Int64>,
          )
        >('gs_center_sync_pause_remaining');
    return using((arena) {
      final remaining = arena<Int64>();
      _check(
        call(
          _handle,
          _identityBytes(_identityEncoded(groupId, 128), arena),
          _linkEndpoint(target, arena),
          remaining,
        ),
      );
      return remaining.value;
    });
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
