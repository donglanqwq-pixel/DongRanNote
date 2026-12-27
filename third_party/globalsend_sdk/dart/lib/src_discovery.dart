part of 'globalsend_native.dart';

final class _DiscoveryOptions extends Struct {
  @UintPtr()
  external int structSize;
  external _IdentityView groupId;
  external _IdentityView service;
  @Uint16()
  external int port;
  external Pointer<_IdentityView> capabilities;
  @UintPtr()
  external int capabilityCount;
}

typedef _DiscoverySinkC = Int32 Function(
  Pointer<Void>,
  Pointer<Uint8>,
  UintPtr,
);

final class _DiscoveryTarget extends Struct {
  external _IdentityView instanceId;
  external _IdentityView groupId;
  external _IdentityView deviceId;
  external _IdentityView applicationId;
  external _IdentityView installationId;
  external _IdentityView service;
}

typedef _DiscoveryTargetSinkC = Int32 Function(
  Pointer<Void>,
  Pointer<_DiscoveryTarget>,
);

/// Identity from one accepted nearby announcement. It is not a grant, a
/// connection result or an address to persist. Link announcements have no
/// batch service and cannot wake a batch.
final class NativeDiscoveryTarget {
  NativeDiscoveryTarget._(_DiscoveryTarget value)
    : instanceId = _copyLinkId(value.instanceId),
      groupId = _copyLinkId(value.groupId),
      deviceId = _copyLinkId(value.deviceId),
      applicationId = _copyLinkId(value.applicationId),
      installationId = _copyLinkId(value.installationId),
      service = value.service.length == 0 ? '' : _copyLinkId(value.service);

  final String instanceId,
      groupId,
      deviceId,
      applicationId,
      installationId,
      service;

  @override
  bool operator ==(Object other) =>
      other is NativeDiscoveryTarget &&
      instanceId == other.instanceId &&
      groupId == other.groupId &&
      deviceId == other.deviceId &&
      applicationId == other.applicationId &&
      installationId == other.installationId &&
      service == other.service;

  @override
  int get hashCode => Object.hash(
    instanceId,
    groupId,
    deviceId,
    applicationId,
    installationId,
    service,
  );
}

extension GlobalSendLocalDiscovery on GlobalSendNative {
  bool get supportsLocalDiscovery =>
      abiVersion >= 0x00010021 &&
      featureBits & (8 | 4294967296) == (8 | 4294967296);

  bool get supportsDiscoveryTarget =>
      supportsLocalDiscovery &&
      _library.providesSymbol('gs_center_discovery_receive_target');
}

T _withDiscoveryRevocation<T>(
  NativeKnownRevoked policy,
  T Function(Pointer<NativeFunction<_KnownRevokedC>>, void Function()) call,
) {
  Object? failure;
  StackTrace? failureStack;
  final callback = NativeCallable<_KnownRevokedC>.isolateLocal((
    Pointer<Void> _,
    Pointer<_LinkEndpoint> endpoint,
  ) {
    if (failure != null) return 1;
    try {
      if (endpoint == nullptr) return 1;
      final member = endpoint.ref;
      return policy(
            NativeLinkEndpoint(
              deviceId: _copyLinkId(member.deviceId),
              applicationId: _copyLinkId(member.applicationId),
              installationId: _copyLinkId(member.installationId),
            ),
          )
          ? 1
          : 0;
    } catch (error, stack) {
      failure = error;
      failureStack = stack;
      return 1;
    }
  }, exceptionalReturn: 1);
  try {
    return call(callback.nativeFunction, () {
      if (failure != null) Error.throwWithStackTrace(failure!, failureStack!);
    });
  } finally {
    callback.close();
  }
}

/// Thin synchronous local discovery calls. The host owns UDP and scheduling.
extension NativeCenterLocalDiscovery on NativeCenterClient {
  void _requireDiscovery() {
    _requireLive();
    if (!_api.core.supportsLocalDiscovery) {
      throw const NativeCenterException(4, 0, -1);
    }
  }

  /// Creates owned signed bytes; [port] is the actual content listener port.
  /// The raw signer and revocation callback run synchronously on this isolate.
  Uint8List createDiscoveryAnnouncement({
    required String groupId,
    String service = '',
    required List<String> capabilities,
    required int port,
    required NativeIdentitySigner signer,
    required NativeKnownRevoked knownRevoked,
  }) {
    _requireDiscovery();
    _requireSigner(_api.core);
    if (port < 1 || port > 65535) throw const GlobalSendNativeException(1);
    final group = _identityEncoded(groupId, 128);
    final kind = _identityEncoded(service, 128);
    final caps = capabilities
        .map((value) => _identityEncoded(value, 128))
        .toList();
    final announce = _api.core._library
        .lookupFunction<
          Int32 Function(
            Uint64,
            Pointer<_DiscoveryOptions>,
            Pointer<_Signer>,
            Pointer<Void>,
            Pointer<NativeFunction<_KnownRevokedC>>,
            Pointer<Void>,
            Pointer<NativeFunction<_DiscoverySinkC>>,
          ),
          int Function(
            int,
            Pointer<_DiscoveryOptions>,
            Pointer<_Signer>,
            Pointer<Void>,
            Pointer<NativeFunction<_KnownRevokedC>>,
            Pointer<Void>,
            Pointer<NativeFunction<_DiscoverySinkC>>,
          )
        >('gs_center_discovery_announce_signed');
    Uint8List? output;
    Object? failure;
    StackTrace? failureStack;
    final sink = NativeCallable<_DiscoverySinkC>.isolateLocal((
      Pointer<Void> _,
      Pointer<Uint8> bytes,
      int length,
    ) {
      try {
        if (output != null || bytes == nullptr || length > 16384) return 1;
        output = Uint8List.fromList(bytes.asTypedList(length));
        return 0;
      } catch (error, stack) {
        failure = error;
        failureStack = stack;
        return 3;
      }
    }, exceptionalReturn: 3);
    _sendingListedLink = true;
    try {
      return _withSigner(
        signer,
        (nativeSigner, rethrowSigner) => _withDiscoveryRevocation(
          knownRevoked,
          (revoked, rethrowRevoked) => using((arena) {
            final options = arena<_DiscoveryOptions>();
            options.ref.structSize = sizeOf<_DiscoveryOptions>();
            options.ref.groupId = _identityBytes(group, arena);
            options.ref.service = _identityBytes(kind, arena);
            options.ref.port = port;
            final views = caps.isEmpty
                ? nullptr.cast<_IdentityView>()
                : arena<_IdentityView>(caps.length);
            for (var index = 0; index < caps.length; ++index) {
              views[index] = _identityBytes(caps[index], arena);
            }
            options.ref.capabilities = views;
            options.ref.capabilityCount = caps.length;
            final status = announce(
              _handle,
              options,
              nativeSigner,
              nullptr,
              revoked,
              nullptr,
              sink.nativeFunction,
            );
            rethrowSigner();
            rethrowRevoked();
            if (failure != null)
              Error.throwWithStackTrace(failure!, failureStack!);
            _check(status);
            if (output == null)
              throw StateError('Missing native discovery announcement');
            return output!;
          }),
        ),
      );
    } finally {
      _sendingListedLink = false;
      sink.close();
    }
  }

  /// Pass the actual numeric UDP source IP. False means self/replay was ignored.
  bool receiveDiscovery({
    required String groupId,
    required String actualSourceIp,
    required Uint8List datagram,
    required NativeKnownRevoked knownRevoked,
  }) =>
      _receiveDiscovery(groupId, actualSourceIp, datagram, knownRevoked, null);

  /// ABI 1.133. Use *instead of* receiveDiscovery for a datagram. A second
  /// receive of the same signed announcement is a replay and returns null.
  NativeDiscoveryTarget? receiveDiscoveryTarget({
    required String groupId,
    required String actualSourceIp,
    required Uint8List datagram,
    required NativeKnownRevoked knownRevoked,
  }) {
    _requireLive();
    if (!_api.core.supportsDiscoveryTarget) {
      throw const NativeCenterException(4, 0, -1);
    }
    late NativeDiscoveryTarget result;
    final sink = NativeCallable<_DiscoveryTargetSinkC>.isolateLocal((
      Pointer<Void> _,
      Pointer<_DiscoveryTarget> value,
    ) {
      result = NativeDiscoveryTarget._(value.ref);
      return NativeCallStatus.ok.index;
    }, exceptionalReturn: 3);
    try {
      final accepted = _receiveDiscovery(
        groupId,
        actualSourceIp,
        datagram,
        knownRevoked,
        sink.nativeFunction,
      );
      return accepted ? result : null;
    } finally {
      sink.close();
    }
  }

  bool _receiveDiscovery(
    String groupId,
    String actualSourceIp,
    Uint8List datagram,
    NativeKnownRevoked knownRevoked,
    Pointer<NativeFunction<_DiscoveryTargetSinkC>>? sink,
  ) {
    _requireDiscovery();
    final group = _identityEncoded(groupId, 128);
    final source = _identityEncoded(actualSourceIp, 128);
    _identityLength(datagram.length, 16384);
    final library = _api.core._library;
    _sendingListedLink = true;
    try {
      return _withDiscoveryRevocation(
        knownRevoked,
        (revoked, rethrowFailure) => using((arena) {
          final groupView = _identityBytes(group, arena);
          final ip = _identityBytes(source, arena);
          final bytes = _identityBytes(datagram, arena);
          final int status;
          if (sink == null) {
            final receive = library
                .lookupFunction<
                  Int32 Function(
                    Uint64,
                    _IdentityView,
                    _IdentityView,
                    _IdentityView,
                    Pointer<Void>,
                    Pointer<NativeFunction<_KnownRevokedC>>,
                  ),
                  int Function(
                    int,
                    _IdentityView,
                    _IdentityView,
                    _IdentityView,
                    Pointer<Void>,
                    Pointer<NativeFunction<_KnownRevokedC>>,
                  )
                >('gs_center_discovery_receive');
            status = receive(_handle, groupView, ip, bytes, nullptr, revoked);
          } else {
            final receive = library
                .lookupFunction<
                  Int32 Function(
                    Uint64,
                    _IdentityView,
                    _IdentityView,
                    _IdentityView,
                    Pointer<Void>,
                    Pointer<NativeFunction<_KnownRevokedC>>,
                    Pointer<Void>,
                    Pointer<NativeFunction<_DiscoveryTargetSinkC>>,
                  ),
                  int Function(
                    int,
                    _IdentityView,
                    _IdentityView,
                    _IdentityView,
                    Pointer<Void>,
                    Pointer<NativeFunction<_KnownRevokedC>>,
                    Pointer<Void>,
                    Pointer<NativeFunction<_DiscoveryTargetSinkC>>,
                  )
                >('gs_center_discovery_receive_target');
            status = receive(
              _handle,
              groupView,
              ip,
              bytes,
              nullptr,
              revoked,
              nullptr,
              sink,
            );
          }
          rethrowFailure();
          if (status == NativeCallStatus.noContent.index) return false;
          _check(status);
          return true;
        }),
      );
    } finally {
      _sendingListedLink = false;
    }
  }

  /// Returns an owned verified short-lived page, or null without a live hint.
  /// A specific [installationId] requires an empty [after] cursor.
  NativeDirectoryPage? openDiscoveredDirectoryPage({
    required String groupId,
    String service = '',
    String? after,
    String? installationId,
    required NativeKnownRevoked knownRevoked,
  }) {
    _requireDiscovery();
    final group = _identityEncoded(groupId, 128);
    final kind = _identityEncoded(service, 128);
    final cursor = _identityEncoded(after ?? '', 128);
    final installation = _identityEncoded(installationId ?? '', 128);
    final directory = _api.directory;
    final open = _api.core._library
        .lookupFunction<
          Int32 Function(
            Uint64,
            _IdentityView,
            _IdentityView,
            _IdentityView,
            _IdentityView,
            Pointer<Void>,
            Pointer<NativeFunction<_KnownRevokedC>>,
            Pointer<Uint64>,
          ),
          int Function(
            int,
            _IdentityView,
            _IdentityView,
            _IdentityView,
            _IdentityView,
            Pointer<Void>,
            Pointer<NativeFunction<_KnownRevokedC>>,
            Pointer<Uint64>,
          )
        >('gs_center_discovery_directory');
    _sendingListedLink = true;
    try {
      return _withDiscoveryRevocation(
        knownRevoked,
        (revoked, rethrowFailure) => using((arena) {
          final page = arena<Uint64>();
          final status = open(
            _handle,
            _identityBytes(group, arena),
            _identityBytes(cursor, arena),
            _identityBytes(kind, arena),
            _identityBytes(installation, arena),
            nullptr,
            revoked,
            page,
          );
          try {
            rethrowFailure();
            if (status == NativeCallStatus.noContent.index) return null;
            _check(status);
            return NativeDirectoryPage._(this, page.value, groupId, service);
          } catch (_) {
            if (page.value != 0) directory.release(page.value);
            rethrow;
          }
        }),
      );
    } finally {
      _sendingListedLink = false;
    }
  }
}
