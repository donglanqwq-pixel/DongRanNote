part of 'globalsend_native.dart';

enum NativeBatchNetworkOperation { receive, apply }

enum NativeBatchNetworkStatus {
  received,
  applied,
  denied,
  missingBatch,
  needAttachments,
  conflict,
  needsRecovery,
  unavailable,
  cancelled,
}

typedef NativeBatchNetworkSpace = ({
  String applicationId,
  String spaceId,
  String replicaId,
});
typedef NativeBatchAttachmentAuthorize = bool Function(
  NativeBatchNetworkSpace source,
  NativeLinkEndpoint target,
  NativeBatchNetworkSpace destination,
  String batchId,
);

final class _BatchNetworkSpace extends Struct {
  external _IdentityView applicationId;
  external _IdentityView spaceId;
  external _IdentityView replicaId;
}

typedef _BatchAuthorizeC = Int32 Function(
  Pointer<Void>,
  Pointer<_BatchNetworkSpace>,
  Pointer<_LinkEndpoint>,
  Pointer<_BatchNetworkSpace>,
  _IdentityView,
);
typedef _BatchSendC = Int32 Function(
  Uint64,
  Uint64,
  _IdentityView,
  Uint64,
  _IdentityView,
  _IdentityView,
  Int32,
  Uint32,
  Uint32,
  Pointer<Void>,
  Pointer<NativeFunction<_KnownRevokedC>>,
  Pointer<Int32>,
);
typedef _BatchSendDart = int Function(
  int,
  int,
  _IdentityView,
  int,
  _IdentityView,
  _IdentityView,
  int,
  int,
  int,
  Pointer<Void>,
  Pointer<NativeFunction<_KnownRevokedC>>,
  Pointer<Int32>,
);

typedef _FolderManifestSendC = Int32 Function(
  Uint64,
  Uint64,
  _IdentityView,
  Uint64,
  Uint64,
  _IdentityView,
  Uint32,
  Uint32,
  Pointer<Void>,
  Pointer<NativeFunction<_KnownRevokedC>>,
);

typedef _FolderManifestSendDart = int Function(
  int,
  int,
  _IdentityView,
  int,
  int,
  _IdentityView,
  int,
  int,
  Pointer<Void>,
  Pointer<NativeFunction<_KnownRevokedC>>,
);

extension GlobalSendDirectoryBatch on GlobalSendNative {
  bool get supportsWindowsFolderManifest =>
      abiVersion >= 0x00010087 &&
      (featureBits & 1) != 0 &&
      supportsWindowsDirectoryBatch &&
      _library.providesSymbol('gs_center_send_listed_folder_manifest_windows');

  bool get supportsWindowsBatchAttachmentOffer =>
      abiVersion >= 0x00010016 &&
      supportsWindowsDirectoryBatch &&
      (featureBits & 16777216) != 0;
  bool get supportsWindowsDirectoryBatch =>
      abiVersion >= 0x00010013 &&
      supportsCenterDirectory &&
      supportsProviderBatch &&
      (featureBits & 1048576) != 0;
}

extension NativeCenterServiceDirectory on NativeCenterClient {
  int _listDirectoryService(
    Uint8List group,
    Uint8List after,
    String service,
    Pointer<Uint64> output,
    Arena arena, {
    bool ranked = false,
  }) {
    if (ranked
        ? !_api.core.supportsRankedCenterDirectory
        : _api.core.abiVersion < 0x00010013)
      throw const NativeCenterException(4, 0, -1);
    final call = _api.core._library
        .lookupFunction<
          Int32 Function(
            Uint64,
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
            Pointer<Uint64>,
          )
        >(
          ranked
              ? 'gs_center_directory_list_ranked'
              : 'gs_center_directory_list_service',
        );
    return call(
      _handle,
      _identityBytes(group, arena),
      _identityBytes(after, arena),
      _linkString(service, 128, arena),
      output,
    );
  }

  int _withdrawDirectoryService(Uint8List group, String service, Arena arena) {
    if (_api.core.abiVersion < 0x00010013)
      throw const NativeCenterException(4, 0, -1);
    final call = _api.core._library
        .lookupFunction<
          Int32 Function(Uint64, _IdentityView, _IdentityView),
          int Function(int, _IdentityView, _IdentityView)
        >('gs_center_directory_withdraw_service');
    return call(
      _handle,
      _identityBytes(group, arena),
      _linkString(service, 128, arena),
    );
  }

  /// Synchronous on this center/store's owning worker isolate. The native host
  /// accepts a blocking SOCKET with bounded timeouts and closes it afterwards.
  /// Never transfer these handles or Dart callbacks to a different isolate.
  void serveWindowsBatchAttachmentOnce({
    required int connectedSocket,
    required String groupId,
    required NativeBatchStore store,
    required NativeKnownRevoked knownRevoked,
    required NativeBatchAttachmentAuthorize authorize,
  }) {
    _requireLive();
    store._requireLive();
    if (!_api.core.supportsWindowsDirectoryBatch)
      throw const GlobalSendNativeException(4);
    _unsigned(connectedSocket, 'connectedSocket');
    final serve = _api.core._library
        .lookupFunction<
          Int32 Function(
            Uint64,
            UintPtr,
            _IdentityView,
            Uint64,
            Pointer<Void>,
            Pointer<NativeFunction<_KnownRevokedC>>,
            Pointer<Void>,
            Pointer<NativeFunction<_BatchAuthorizeC>>,
          ),
          int Function(
            int,
            int,
            _IdentityView,
            int,
            Pointer<Void>,
            Pointer<NativeFunction<_KnownRevokedC>>,
            Pointer<Void>,
            Pointer<NativeFunction<_BatchAuthorizeC>>,
          )
        >('gs_center_serve_batch_attachment_windows_once');
    _serveWindowsBatchAttachment(
      this,
      store,
      knownRevoked,
      authorize,
      (arena, revoked, scope) => serve(
        _handle,
        connectedSocket,
        _linkString(groupId, 128, arena),
        store._handle,
        nullptr,
        revoked,
        nullptr,
        scope,
      ),
    );
  }
}

void _serveWindowsBatchAttachment(
  NativeCenterClient center,
  NativeBatchStore store,
  NativeKnownRevoked knownRevoked,
  NativeBatchAttachmentAuthorize authorize,
  int Function(
    Arena,
    Pointer<NativeFunction<_KnownRevokedC>>,
    Pointer<NativeFunction<_BatchAuthorizeC>>,
  )
  serve,
) {
  _withWindowsBatchHost(center, store, knownRevoked, (
    arena,
    revoked,
    rethrowFailure,
  ) {
    _withBatchAttachmentAuthorization(authorize, (scope, rethrowAuthorization) {
      final status = serve(arena, revoked, scope);
      rethrowFailure();
      rethrowAuthorization();
      _textCheck(status);
    });
  });
}

T _withBatchAttachmentAuthorization<T>(
  NativeBatchAttachmentAuthorize authorize,
  T Function(Pointer<NativeFunction<_BatchAuthorizeC>>, void Function()) call,
) {
  Object? failure;
  StackTrace? stack;
  final scope = NativeCallable<_BatchAuthorizeC>.isolateLocal((
    Pointer<Void> _,
    Pointer<_BatchNetworkSpace> source,
    Pointer<_LinkEndpoint> target,
    Pointer<_BatchNetworkSpace> destination,
    _IdentityView batch,
  ) {
    try {
      if (source == nullptr || target == nullptr || destination == nullptr)
        return 0;
      return authorize(
            _batchNetworkSpace(source.ref),
            _batchNetworkEndpoint(target.ref),
            _batchNetworkSpace(destination.ref),
            _copyLinkId(batch),
          )
          ? 1
          : 0;
    } catch (error, trace) {
      failure = error;
      stack = trace;
      return 0;
    }
  }, exceptionalReturn: 0);
  try {
    return call(scope.nativeFunction, () {
      if (failure != null) Error.throwWithStackTrace(failure!, stack!);
    });
  } finally {
    scope.close();
  }
}

extension NativeDirectoryBatchDelivery on NativeDirectoryPage {
  /// Delivery into a volatile receiver slot only. Application is acknowledged
  /// by the business transaction, never this transport return value.
  void sendListedObjectFrame({
    required String installationId,
    required NativeBatchStore store,
    required int round,
    required Uint8List frame,
    required int connectTimeoutMs,
    required int ioTimeoutMs,
    required NativeKnownRevoked knownRevoked,
  }) {
    final core = _center._api.core;
    if (!core._library.providesSymbol('gs_object_exchange_begin')) {
      throw const GlobalSendNativeException(4);
    }
    _sendExchangeFrame(
      installationId,
      store,
      round,
      frame,
      connectTimeoutMs,
      ioTimeoutMs,
      knownRevoked,
      core.supportsAppleDirectoryBatch
          ? 'gs_center_send_listed_object_frame_apple'
          : 'gs_center_send_listed_folder_manifest_windows',
    );
  }

  /// Sends one temporary directory page to this verified syncBatch installation.
  /// Run on the owning worker. Keep the original local round alive; no batch is
  /// queued and success is not a file receipt or a confirmed common baseline.
  /// Status 4 means unsupported/upgrade required; transport failures stay distinct.
  void sendListedFolderManifest({
    required String installationId,
    required NativeBatchStore store,
    required int round,
    required Uint8List manifest,
    required int connectTimeoutMs,
    required int ioTimeoutMs,
    required NativeKnownRevoked knownRevoked,
  }) {
    if (!_center._api.core.supportsWindowsFolderManifest)
      throw const GlobalSendNativeException(4);
    _sendExchangeFrame(
      installationId,
      store,
      round,
      manifest,
      connectTimeoutMs,
      ioTimeoutMs,
      knownRevoked,
      'gs_center_send_listed_folder_manifest_windows',
    );
  }

  void _sendExchangeFrame(
    String installationId,
    NativeBatchStore store,
    int round,
    Uint8List manifest,
    int connectTimeoutMs,
    int ioTimeoutMs,
    NativeKnownRevoked knownRevoked,
    String symbol,
  ) {
    _requireLive();
    store._requireLive();
    final core = _center._api.core;
    if (!core._library.providesSymbol(symbol))
      throw const GlobalSendNativeException(4);
    _unsigned(round, 'round');
    if (round == 0 || manifest.isEmpty || manifest.length > 256 * 1024)
      throw const GlobalSendNativeException(1);
    for (final timeout in [connectTimeoutMs, ioTimeoutMs]) {
      if (timeout < 1 || timeout > 0xffffffff)
        throw const GlobalSendNativeException(1);
    }
    final send = core._library
        .lookupFunction<_FolderManifestSendC, _FolderManifestSendDart>(symbol);
    _withBatchRevocation(knownRevoked, (revoked, rethrowFailure) {
      _center._sendingListedLink = true;
      store._networkActive = true;
      try {
        using((arena) {
          final status = send(
            _center._handle,
            _handle,
            _linkString(installationId, 128, arena),
            store._handle,
            round,
            _identityBytes(manifest, arena),
            connectTimeoutMs,
            ioTimeoutMs,
            nullptr,
            revoked,
          );
          rethrowFailure();
          _textCheck(status);
        });
      } finally {
        store._networkActive = false;
        _center._sendingListedLink = false;
      }
    });
  }

  /// Reuses this verified picker page and the original durable batch. Selects
  /// the destination from the directory, not caller-supplied IP/certificate.
  NativeBatchNetworkStatus sendListedBatch({
    required String installationId,
    required NativeBatchStore store,
    required String batchId,
    required String targetSpaceId,
    required NativeBatchNetworkOperation operation,
    required int connectTimeoutMs,
    required int ioTimeoutMs,
    required NativeKnownRevoked knownRevoked,
    int attachmentPort = 0,
  }) {
    _requireLive();
    store._requireLive();
    final core = _center._api.core;
    if (!core.supportsWindowsDirectoryBatch)
      throw const GlobalSendNativeException(4);
    for (final timeout in [connectTimeoutMs, ioTimeoutMs]) {
      if (timeout < 1 || timeout > 0xffffffff)
        throw const GlobalSendNativeException(1);
    }
    if (attachmentPort < 0 ||
        attachmentPort > 65535 ||
        (attachmentPort != 0 &&
            operation != NativeBatchNetworkOperation.receive))
      throw const GlobalSendNativeException(1);
    if (attachmentPort != 0 && !core.supportsWindowsBatchAttachmentOffer)
      throw const GlobalSendNativeException(4);
    final send = core._library.lookupFunction<_BatchSendC, _BatchSendDart>(
      attachmentPort == 0
          ? 'gs_center_send_listed_batch_windows'
          : 'gs_center_send_listed_batch_offer_windows',
    );
    return _withBatchRevocation(knownRevoked, (revoked, rethrowFailure) {
      _center._sendingListedLink = true;
      store._networkActive = true;
      try {
        return using((arena) {
          final output = arena<Int32>();
          final status = send(
            _center._handle,
            _handle,
            _linkString(installationId, 128, arena),
            store._handle,
            _linkString(batchId, 128, arena),
            _linkString(targetSpaceId, 128, arena),
            attachmentPort == 0 ? operation.index + 1 : attachmentPort,
            connectTimeoutMs,
            ioTimeoutMs,
            nullptr,
            revoked,
            output,
          );
          rethrowFailure();
          _textCheck(status);
          final result = output.value;
          if (result < 1 || result > NativeBatchNetworkStatus.values.length) {
            throw StateError('Invalid native batch network status');
          }
          return NativeBatchNetworkStatus.values[result - 1];
        });
      } finally {
        store._networkActive = false;
        _center._sendingListedLink = false;
      }
    });
  }
}

NativeBatchNetworkSpace _batchNetworkSpace(_BatchNetworkSpace value) => (
  applicationId: _copyLinkId(value.applicationId),
  spaceId: _copyLinkId(value.spaceId),
  replicaId: _copyLinkId(value.replicaId),
);
NativeLinkEndpoint _batchNetworkEndpoint(_LinkEndpoint value) =>
    NativeLinkEndpoint(
      deviceId: _copyLinkId(value.deviceId),
      applicationId: _copyLinkId(value.applicationId),
      installationId: _copyLinkId(value.installationId),
    );

T _withBatchRevocation<T>(
  NativeKnownRevoked knownRevoked,
  T Function(Pointer<NativeFunction<_KnownRevokedC>>, void Function()) call,
) {
  Object? failure;
  StackTrace? stack;
  final callback = NativeCallable<_KnownRevokedC>.isolateLocal((
    Pointer<Void> _,
    Pointer<_LinkEndpoint> endpoint,
  ) {
    if (failure != null || endpoint == nullptr) return 1;
    try {
      return knownRevoked(_batchNetworkEndpoint(endpoint.ref)) ? 1 : 0;
    } catch (error, trace) {
      failure = error;
      stack = trace;
      return 1;
    }
  }, exceptionalReturn: 1);
  try {
    return call(callback.nativeFunction, () {
      if (failure != null) Error.throwWithStackTrace(failure!, stack!);
    });
  } finally {
    callback.close();
  }
}
