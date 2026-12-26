part of 'globalsend_native.dart';

typedef _AppleBatchSendC = Int32 Function(
  Uint64,
  Uint64,
  _IdentityView,
  Uint64,
  _IdentityView,
  _IdentityView,
  Int32,
  Uint16,
  Uint32,
  Uint32,
  Pointer<Void>,
  Pointer<NativeFunction<_KnownRevokedC>>,
  Pointer<Int32>,
);
typedef _AppleBatchSendDart = int Function(
  int,
  int,
  _IdentityView,
  int,
  _IdentityView,
  _IdentityView,
  int,
  int,
  int,
  int,
  Pointer<Void>,
  Pointer<NativeFunction<_KnownRevokedC>>,
  Pointer<Int32>,
);

extension NativeAppleDirectoryDelivery on NativeDirectoryPage {
  /// Run on the owning background executor; reuse the original request ID.
  NativeLinkReceipt sendListedAppleLink({
    required String installationId,
    required String privateOutboxRoot,
    required String requestId,
    required NativeLinkOperation operation,
    required int connectTimeoutMs,
    required int ioTimeoutMs,
    required NativeKnownRevoked knownRevoked,
  }) => _sendListedLink(
    installationId: installationId,
    privateOutboxRoot: privateOutboxRoot,
    requestId: requestId,
    operation: operation,
    connectTimeoutMs: connectTimeoutMs,
    ioTimeoutMs: ioTimeoutMs,
    knownRevoked: knownRevoked,
    apple: true,
  );

  /// Uses the verified page and original batch; no caller-supplied peer address.
  NativeBatchNetworkStatus sendListedAppleBatch({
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
    if (!core.supportsAppleDirectoryBatch)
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
    final send = core._library
        .lookupFunction<_AppleBatchSendC, _AppleBatchSendDart>(
          'gs_center_send_listed_batch_apple',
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
            operation.index + 1,
            attachmentPort,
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

extension NativeAppleDeviceLinks on NativeCenterClient {
  /// One bounded attempt using already-owned verified pages.
  NativeDeviceLinkProgress driveListedAppleDeviceLink({
    required String groupId,
    required String targetDeviceId,
    String? applicationId,
    required String privateOutboxRoot,
    required NativeLinkRequest request,
    required List<NativeListedDeviceLinkCandidate> candidates,
    required int connectTimeoutMs,
    required int ioTimeoutMs,
    required NativeKnownRevoked knownRevoked,
  }) => _driveListedDeviceLink(
    groupId: groupId,
    targetDeviceId: targetDeviceId,
    applicationId: applicationId,
    privateOutboxRoot: privateOutboxRoot,
    request: request,
    candidates: candidates,
    connectTimeoutMs: connectTimeoutMs,
    ioTimeoutMs: ioTimeoutMs,
    knownRevoked: knownRevoked,
    apple: true,
  );
}

typedef _AppleRelayPumpC = Int32 Function(
  Uint64,
  Uint64,
  Pointer<_DispatchOptions>,
  Pointer<_Signer>,
  Pointer<Void>,
  Pointer<NativeFunction<_KnownRevokedC>>,
  Pointer<_DispatchReport>,
);
typedef _AppleRelayPumpDart = int Function(
  int,
  int,
  Pointer<_DispatchOptions>,
  Pointer<_Signer>,
  Pointer<Void>,
  Pointer<NativeFunction<_KnownRevokedC>>,
  Pointer<_DispatchReport>,
);
typedef _AppleLimitedPumpC = Int32 Function(
  Uint64,
  Uint64,
  Pointer<_DispatchOptions>,
  Pointer<_Signer>,
  Uint32,
  Pointer<Void>,
  Pointer<NativeFunction<_KnownRevokedC>>,
  Pointer<_DispatchReport>,
);
typedef _AppleLimitedPumpDart = int Function(
  int,
  int,
  Pointer<_DispatchOptions>,
  Pointer<_Signer>,
  int,
  Pointer<Void>,
  Pointer<NativeFunction<_KnownRevokedC>>,
  Pointer<_DispatchReport>,
);

typedef _AppleFilePumpC = Int32 Function(
  Uint64,
  Uint64,
  _IdentityView,
  Pointer<_DispatchOptions>,
  Pointer<_Signer>,
  Uint32,
  Pointer<Void>,
  Pointer<NativeFunction<_KnownRevokedC>>,
  Pointer<_DispatchReport>,
);
typedef _AppleFilePumpDart = int Function(
  int,
  int,
  _IdentityView,
  Pointer<_DispatchOptions>,
  Pointer<_Signer>,
  int,
  Pointer<Void>,
  Pointer<NativeFunction<_KnownRevokedC>>,
  Pointer<_DispatchReport>,
);

extension GlobalSendAppleDispatch on GlobalSendNative {
  bool get supportsAppleFileDispatch =>
      supportsBatchDispatch &&
      supportsAppleDirectoryBatch &&
      _library.providesSymbol('gs_batch_dispatch_pump_file_apple');

  /// ABI 1.128. Run this exact ordinary file request on a separate worker
  /// while sync is in flight on the same store. Keep both owners alive until
  /// both workers return. Without a signer this is direct only; a signer
  /// enables the existing restricted relay policy. Omitted chunk limits mean
  /// unlimited relay body PUT chunks, not unlimited file size or permission.
  NativeDispatchReport pumpAppleFileDispatchWork(
    NativeDispatchWork work, {
    required String requestId,
    required NativeDispatchOptions options,
    required NativeKnownRevoked knownRevoked,
    NativeIdentitySigner? signer,
    int? maxUploadChunks,
  }) {
    if (!supportsAppleFileDispatch ||
        (signer != null && !supportsAppleRestrictedRelay)) {
      throw const GlobalSendNativeException(4);
    }
    _unsigned(work.centerId, 'centerId');
    _unsigned(work.storeId, 'storeId');
    if (requestId.isEmpty) throw ArgumentError.value(requestId, 'requestId');
    if (maxUploadChunks != null) {
      if (signer == null)
        throw ArgumentError('A relay chunk limit requires a signer');
      RangeError.checkValueInInterval(
        maxUploadChunks,
        1,
        32,
        'maxUploadChunks',
      );
    }
    final call = _library.lookupFunction<_AppleFilePumpC, _AppleFilePumpDart>(
      'gs_batch_dispatch_pump_file_apple',
    );
    return using((arena) {
      final request = _linkString(requestId, 128, arena);
      NativeDispatchReport pump(
        Pointer<_Signer> nativeSigner,
        void Function() rethrowSigner,
      ) => _pumpDispatch(
        _library,
        work,
        options,
        knownRevoked,
        restrictedRelay: false,
        pumpOverride: (store, center, options, context, revoked, report) {
          final status = call(
            store,
            center,
            request,
            options,
            nativeSigner,
            maxUploadChunks ?? 0,
            context,
            revoked,
            report,
          );
          rethrowSigner();
          return status;
        },
      );
      if (signer == null) return pump(nullptr, () {});
      _requireSigner(this);
      return _withSigner(signer, pump);
    });
  }

  /// One bounded native direct scheduling step. Keep both original owners alive
  /// until this worker returns. Callbacks are created on this calling isolate.
  NativeDispatchReport pumpAppleBatchDispatchWork(
    NativeDispatchWork work, {
    required NativeDispatchOptions options,
    required NativeKnownRevoked knownRevoked,
  }) {
    if (!supportsAppleDirectoryBatch ||
        !supportsBatchDispatch ||
        !_library.providesSymbol('gs_batch_dispatch_pump_apple')) {
      throw const GlobalSendNativeException(4);
    }
    _unsigned(work.centerId, 'centerId');
    _unsigned(work.storeId, 'storeId');
    final pump = _library.lookupFunction<_DispatchPumpC, _DispatchPumpDart>(
      'gs_batch_dispatch_pump_apple',
    );
    return _pumpDispatch(
      _library,
      work,
      options,
      knownRevoked,
      restrictedRelay: false,
      pumpOverride: pump,
    );
  }

  /// Opt-in restricted relay with the original installation's borrowed signer.
  NativeDispatchReport pumpAppleRestrictedRelayBatchDispatchWork(
    NativeDispatchWork work, {
    required NativeDispatchOptions options,
    required NativeKnownRevoked knownRevoked,
    required NativeIdentitySigner signer,
  }) => _pumpAppleRelay(work, options, knownRevoked, signer, null);

  /// Bounds relay body PUT chunks, not directory, authentication or control I/O.
  NativeDispatchReport pumpAppleLimitedRelayBatchDispatchWork(
    NativeDispatchWork work, {
    required NativeDispatchOptions options,
    required NativeKnownRevoked knownRevoked,
    required NativeIdentitySigner signer,
    required int maxUploadChunks,
  }) {
    RangeError.checkValueInInterval(maxUploadChunks, 1, 32, 'maxUploadChunks');
    return _pumpAppleRelay(
      work,
      options,
      knownRevoked,
      signer,
      maxUploadChunks,
    );
  }

  NativeDispatchReport _pumpAppleRelay(
    NativeDispatchWork work,
    NativeDispatchOptions options,
    NativeKnownRevoked knownRevoked,
    NativeIdentitySigner signer,
    int? maxUploadChunks,
  ) {
    if (!supportsBatchDispatch ||
        !supportsAppleRestrictedRelay ||
        (maxUploadChunks != null && !supportsAppleLimitedRelay)) {
      throw const GlobalSendNativeException(4);
    }
    _requireSigner(this);
    _unsigned(work.centerId, 'centerId');
    _unsigned(work.storeId, 'storeId');
    return _withSigner(signer, (nativeSigner, rethrowSigner) {
      final _DispatchPumpDart pump;
      if (maxUploadChunks == null) {
        final call = _library
            .lookupFunction<_AppleRelayPumpC, _AppleRelayPumpDart>(
              'gs_batch_dispatch_pump_apple_restricted_relay',
            );
        pump = (store, center, options, context, revoked, report) {
          final status = call(
            store,
            center,
            options,
            nativeSigner,
            context,
            revoked,
            report,
          );
          rethrowSigner();
          return status;
        };
      } else {
        final call = _library
            .lookupFunction<_AppleLimitedPumpC, _AppleLimitedPumpDart>(
              'gs_batch_dispatch_pump_apple_restricted_relay_limited',
            );
        pump = (store, center, options, context, revoked, report) {
          final status = call(
            store,
            center,
            options,
            nativeSigner,
            maxUploadChunks,
            context,
            revoked,
            report,
          );
          rethrowSigner();
          return status;
        };
      }
      return _pumpDispatch(
        _library,
        work,
        options,
        knownRevoked,
        restrictedRelay: false,
        pumpOverride: pump,
      );
    });
  }
}
