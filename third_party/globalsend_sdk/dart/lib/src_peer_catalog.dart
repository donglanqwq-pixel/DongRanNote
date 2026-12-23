part of 'globalsend_native.dart';

typedef _CenterJsonSinkC = Int32 Function(
  Pointer<Void>,
  Pointer<Uint8>,
  UintPtr,
);
typedef _CatalogC = Int32 Function(
  Uint64,
  _IdentityView,
  _IdentityView,
  Pointer<Void>,
  Pointer<NativeFunction<_CenterJsonSinkC>>,
);
typedef _CatalogDart = int Function(
  int,
  _IdentityView,
  _IdentityView,
  Pointer<Void>,
  Pointer<NativeFunction<_CenterJsonSinkC>>,
);
typedef _PeerRefreshC = Int32 Function(
  Uint64,
  _IdentityView,
  Pointer<Void>,
  Pointer<NativeFunction<_CenterJsonSinkC>>,
);
typedef _PeerRefreshDart = int Function(
  int,
  _IdentityView,
  Pointer<Void>,
  Pointer<NativeFunction<_CenterJsonSinkC>>,
);
typedef _PeerDeniedC = Int32 Function(
  Uint64,
  _IdentityView,
  Pointer<_LinkEndpoint>,
  Pointer<Uint32>,
);
typedef _PeerDeniedDart = int Function(
  int,
  _IdentityView,
  Pointer<_LinkEndpoint>,
  Pointer<Uint32>,
);

extension GlobalSendPeerCatalog on GlobalSendNative {
  bool get supportsPeerCatalog =>
      abiVersion >> 16 == 1 &&
      (abiVersion & 65535) >= 35 &&
      featureBits & 17179869184 != 0;

  /// Refresh facts over HTTPS on the existing owner's worker. The caller
  /// retains and drains that owner; no new state store or session is opened.
  Uint8List refreshPeerStatusForCenterWork(
    NativeCenterRefreshWork work,
    Uint8List request,
  ) => NativeCenterClient._(
    _CenterApi(this),
    work._centerId,
  ).refreshPeerStatus(request);

  /// Same-process worker cache read, including from knownRevoked callbacks.
  /// Keep the original center owner alive until worker settlement. This does
  /// not open another identity or perform HTTP/disk I/O. Errors throw without
  /// querying lastError; the host policy must fail closed.
  bool peerDeniedForCenterWork({
    required int centerId,
    required String groupId,
    required NativeLinkEndpoint peer,
  }) {
    if (!supportsPeerCatalog) throw const NativeCenterException(4, 0, -1);
    _unsigned(centerId, 'centerId');
    return _peerDeniedRead(_library, centerId, groupId, peer);
  }
}

bool _peerDeniedRead(
  DynamicLibrary library,
  int centerId,
  String groupId,
  NativeLinkEndpoint endpoint,
) {
  final call = library.lookupFunction<_PeerDeniedC, _PeerDeniedDart>(
    'gs_center_peer_is_denied',
  );
  return using((arena) {
    final denied = arena<Uint32>();
    final status = call(
      centerId,
      _linkString(groupId, 128, arena),
      _linkEndpoint(endpoint, arena),
      denied,
    );
    if (status != 0) throw NativeCenterException(status, 0, -1);
    return denied.value != 0;
  });
}

extension NativeCenterPeerCatalog on NativeCenterClient {
  void _requirePeerCatalog() {
    if (!_api.core.supportsPeerCatalog)
      throw const NativeCenterException(4, 0, -1);
    if (_closed) throw const NativeCenterException(10, 0, -1);
  }

  Uint8List _peerJson(
    int Function(Pointer<NativeFunction<_CenterJsonSinkC>>) call,
  ) {
    Uint8List? result;
    Object? failure;
    StackTrace? stack;
    final callback = NativeCallable<_CenterJsonSinkC>.isolateLocal((
      Pointer<Void> _,
      Pointer<Uint8> bytes,
      int length,
    ) {
      try {
        result = Uint8List.fromList(bytes.asTypedList(length));
        return 0;
      } catch (error, trace) {
        failure = error;
        stack = trace;
        return 3;
      }
    }, exceptionalReturn: 3);
    try {
      final status = call(callback.nativeFunction);
      if (failure != null) Error.throwWithStackTrace(failure!, stack!);
      if (status != 0) throw NativeCenterException(status, 0, -1);
      if (result == null) throw const NativeCenterException(3, 0, -1);
      return result!;
    } finally {
      callback.close();
    }
  }

  /// Copies metadata-only JSON; run explicit HTTPS work on a background isolate.
  Uint8List listDeviceCatalogPage(String groupId, {String after = ''}) {
    _requirePeerCatalog();
    final call = _api.core._library.lookupFunction<_CatalogC, _CatalogDart>(
      'gs_center_device_catalog_list',
    );
    return using(
      (arena) => _peerJson(
        (sink) => call(
          _handle,
          _linkString(groupId, 128, arena),
          _linkString(after, 128, arena),
          nullptr,
          sink,
        ),
      ),
    );
  }

  /// Explicit refresh. Committed native facts survive a subsequent sink failure.
  Uint8List refreshPeerStatus(Uint8List request) {
    _requirePeerCatalog();
    final call = _api.core._library
        .lookupFunction<_PeerRefreshC, _PeerRefreshDart>(
          'gs_center_peer_status_refresh',
        );
    return using(
      (arena) => _peerJson(
        (sink) => call(_handle, _identityBytes(request, arena), nullptr, sink),
      ),
    );
  }

  /// Operation-lock-free/cache-only read for knownRevoked callbacks; errors throw without
  /// querying lastError. Hosts must treat a read error as denied.
  bool peerDenied(
    String groupId,
    String deviceId,
    String applicationId,
    String installationId,
  ) {
    _requirePeerCatalog();
    return _peerDeniedRead(
      _api.core._library,
      _handle,
      groupId,
      NativeLinkEndpoint(
        deviceId: deviceId,
        applicationId: applicationId,
        installationId: installationId,
      ),
    );
  }
}
