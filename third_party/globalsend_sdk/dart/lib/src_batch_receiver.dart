part of 'globalsend_native.dart';

/// Schedule or deduplicate the durable batch by both IDs. Matching replays
/// may notify again. Apply later on the authorized host executor, not here.
typedef NativeBatchReceived = void Function(
  String sourceReplicaId,
  String batchId,
);

/// Synchronous read of the business repository, serialized with edits and
/// restores. The request has an empty epoch. Return the original committed
/// proof only after checking it belongs to the current repository epoch.
/// Return null when not ready; throw recoveryRequired for contradictory data.
typedef NativeBatchApplicationLookup = NativeBatchBusinessReceipt? Function(
  NativeBatchApplicationKey requested,
);

typedef _BatchReceivedC = Int32 Function(
  Pointer<Void>,
  _IdentityView,
  _IdentityView,
);
typedef _BatchApplicationSinkC = Int32 Function(
  Pointer<Void>,
  Pointer<_BatchApplicationKey>,
  _IdentityView,
);
typedef _BatchLookupC = Int32 Function(
  Pointer<Void>,
  Pointer<_BatchApplicationKey>,
  Pointer<Void>,
  Pointer<NativeFunction<_BatchApplicationSinkC>>,
);

final class _BatchReceiver extends Struct {
  @UintPtr()
  external int structSize;
  external Pointer<Void> context;
  external Pointer<NativeFunction<_BatchReceivedC>> received;
  external Pointer<NativeFunction<_BatchLookupC>> lookup;
}

typedef NativeRelayFilePoll = ({
  bool attempted,
  int transferStatus,
  int peerStatus,
  int retryAfterMs,
  String nextAfter,
});

final class _RelayFilePoll extends Struct {
  @UintPtr()
  external int structSize;
  @Int32()
  external int attempted;
  @Int32()
  external int transferStatus;
  @Int32()
  external int peerStatus;
  @Uint32()
  external int retryAfterMs;
  external _BatchDownloadIdentifier nextAfter;
}

bool _supportsRelayFileCancellation(DynamicLibrary library) {
  final abi = library.lookupFunction<Uint32 Function(), int Function()>(
    'gs_sdk_abi_version',
  )();
  final features = library.lookupFunction<Uint64 Function(), int Function()>(
    'gs_sdk_features',
  )();
  return abi >> 16 == 1 &&
      abi >= 0x00010060 &&
      (features & 549755813888) != 0 &&
      library.providesSymbol('gs_batch_cancel_relay_file');
}

extension GlobalSendRelayFileCancellation on GlobalSendNative {
  bool get supportsRelayFileCancellation =>
      _supportsRelayFileCancellation(_library);

  bool get supportsRelayFileDownloadProgress =>
      supportsRelayFileCancellation &&
      _library.providesSymbol('gs_batch_get_relay_file_download_progress');

  /// Read the one active authenticated relay body transfer from this store.
  /// No I/O, credentials or application callbacks are involved.
  NativeRelayFileDownload? relayFileDownloadProgress(NativeDispatchWork work) {
    if (!supportsRelayFileDownloadProgress) {
      throw const GlobalSendNativeException(4);
    }
    _unsigned(work.storeId, 'storeId');
    final query = _library
        .lookupFunction<
          Int32 Function(Uint64, Pointer<_RelayFileDownload>),
          int Function(int, Pointer<_RelayFileDownload>)
        >('gs_batch_get_relay_file_download_progress');
    return using((arena) {
      final output = arena<_RelayFileDownload>();
      output.ref.structSize = sizeOf<_RelayFileDownload>();
      final status = query(work.storeId, output);
      if (status == NativeCallStatus.noContent.index) return null;
      _textCheck(status);
      return (
        transferId: output.ref.transfer.read(),
        info: output.ref.info.read(),
        progress: output.ref.progress.read(),
      );
    });
  }

  bool cancelRelayFileWork(
    NativeDispatchWork work, {
    required String groupId,
    required String transferId,
  }) {
    _unsigned(work.storeId, 'storeId');
    return _cancelRelayFile(_library, work.storeId, groupId, transferId);
  }
}

typedef NativeRelayFileDownload = ({
  String transferId,
  NativeBatchDownloadInfo info,
  NativeBatchDownloadProgress progress,
});

final class _RelayFileDownload extends Struct {
  @UintPtr()
  external int structSize;
  external _BatchDownloadIdentifier transfer;
  external _BatchDownloadInfo info;
  external _BatchDownloadProgress progress;
}

extension NativeRelayFileCancellation on NativeBatchStore {
  /// Persist cancellation in this inbox, without blocking on HTTPS.
  /// Returns false for a transfer this inbox has not authenticated and bound
  /// in [groupId]. A separate relay poll sends the actual cancellation proof.
  bool cancelRelayFile({required String groupId, required String transferId}) {
    if (_closed) throw StateError('Batch store is closed');
    return _cancelRelayFile(_api.library, _handle, groupId, transferId);
  }
}

bool _cancelRelayFile(
  DynamicLibrary library,
  int store,
  String groupId,
  String transferId,
) {
  if (!_supportsRelayFileCancellation(library)) {
    throw const GlobalSendNativeException(4);
  }
  final cancel = library
      .lookupFunction<
        Int32 Function(Uint64, _IdentityView, _IdentityView),
        int Function(int, _IdentityView, _IdentityView)
      >('gs_batch_cancel_relay_file');
  return using((arena) {
    final status = cancel(
      store,
      _linkString(groupId, _identityMaxIdBytes, arena),
      _linkString(transferId, _identityMaxIdBytes, arena),
    );
    if (status == NativeCallStatus.noContent.index) return false;
    _textCheck(status);
    return true;
  });
}

extension GlobalSendWindowsBatchReceiver on GlobalSendNative {
  bool get supportsWindowsBatchReceiver =>
      abiVersion >= 0x00010014 &&
      (featureBits & 2097152) != 0 &&
      _library.providesSymbol('gs_center_serve_batch_windows_once') &&
      _library.providesSymbol('gs_center_approve_listed_batch_write_windows') &&
      _library.providesSymbol('gs_center_get_batch_write_grant_windows') &&
      _library.providesSymbol('gs_center_revoke_batch_write_grant_windows');

  bool get supportsWindowsRelayFileStop =>
      supportsWindowsRestrictedRelay &&
      abiVersion >= 0x0001002e &&
      _library.providesSymbol('gs_batch_stop_relay_file_polls_windows');

  /// Wake a blocked native poll and prevent the next call on this store.
  /// Wait for the worker to return before closing the original owner.
  void stopWindowsRelayFilesWork(NativeDispatchWork work) {
    if (!supportsWindowsRelayFileStop) {
      throw const GlobalSendNativeException(4);
    }
    _unsigned(work.storeId, 'storeId');
    final stop = _library
        .lookupFunction<Int32 Function(Uint64), int Function(int)>(
          'gs_batch_stop_relay_file_polls_windows',
        );
    _textCheck(stop(work.storeId));
  }

  /// Use the same process-local center/store work IDs as the Windows dispatch
  /// worker. Keep the owners alive until this call settles. Empty [after]
  /// starts a new pass. Advance the returned cursor even on a transfer refusal.
  NativeRelayFilePoll pollWindowsRelayFilesWork(
    NativeDispatchWork work, {
    required String groupId,
    String after = '',
    required NativeKnownRevoked knownRevoked,
    required NativeBatchReceived onReceived,
    required NativeBatchApplicationLookup lookupApplication,
  }) {
    if (!supportsWindowsRestrictedRelay) {
      throw const GlobalSendNativeException(4);
    }
    _unsigned(work.centerId, 'centerId');
    _unsigned(work.storeId, 'storeId');
    final poll = _library
        .lookupFunction<
          Int32 Function(
            Uint64,
            _IdentityView,
            Uint64,
            _IdentityView,
            Pointer<Void>,
            Pointer<NativeFunction<_KnownRevokedC>>,
            Pointer<_BatchReceiver>,
            Pointer<_RelayFilePoll>,
          ),
          int Function(
            int,
            _IdentityView,
            int,
            _IdentityView,
            Pointer<Void>,
            Pointer<NativeFunction<_KnownRevokedC>>,
            Pointer<_BatchReceiver>,
            Pointer<_RelayFilePoll>,
          )
        >('gs_center_poll_relay_files_windows');
    late NativeRelayFilePoll result;
    _serveWindowsBatch(
      null,
      null,
      knownRevoked,
      onReceived,
      lookupApplication,
      (arena, revoked, receiver) {
        final out = arena<_RelayFilePoll>();
        out.ref.structSize = sizeOf<_RelayFilePoll>();
        final status = poll(
          work.centerId,
          _linkString(groupId, _identityMaxIdBytes, arena),
          work.storeId,
          after.isEmpty
              ? arena<_IdentityView>().ref
              : _linkString(after, _identityMaxIdBytes, arena),
          nullptr,
          revoked,
          receiver,
          out,
        );
        if (status == NativeCallStatus.ok.index) {
          final row = out.ref;
          if (row.attempted != 0 && row.attempted != 1) {
            throw StateError('Invalid native relay file poll');
          }
          result = (
            attempted: row.attempted == 1,
            transferStatus: row.transferStatus,
            peerStatus: row.peerStatus,
            retryAfterMs: row.retryAfterMs,
            nextAfter: row.nextAfter.length == 0 ? '' : row.nextAfter.read(),
          );
        }
        return status;
      },
    );
    return result;
  }
}

extension NativeCenterWindowsBatchReceiver on NativeCenterClient {
  /// Handle one verified RECEIVE/APPLY exchange on the owning worker isolate.
  /// The host lends a blocking Winsock SOCKET (raw uintptr_t bits) with bounded
  /// I/O timeouts and closes it after return. Callbacks must neither reenter
  /// the SDK nor wait for work queued on this executor. The method returning
  /// normally also covers protocol refusals; it does not imply application.
  void serveWindowsBatchOnce({
    required int connectedSocket,
    required String groupId,
    required NativeBatchStore store,
    required NativeKnownRevoked knownRevoked,
    required NativeBatchReceived onReceived,
    required NativeBatchApplicationLookup lookupApplication,
  }) {
    _requireLive();
    store._requireLive();
    final core = _api.core;
    if (!core.supportsWindowsBatchReceiver) {
      throw GlobalSendNativeException(NativeCallStatus.notSupported.index);
    }
    if (connectedSocket == -1 ||
        (sizeOf<UintPtr>() == 4 &&
            (connectedSocket < 0 || connectedSocket >= 0xffffffff))) {
      throw ArgumentError.value(connectedSocket, 'connectedSocket');
    }
    final serve = core._library
        .lookupFunction<
          Int32 Function(
            Uint64,
            UintPtr,
            _IdentityView,
            Uint64,
            Pointer<Void>,
            Pointer<NativeFunction<_KnownRevokedC>>,
            Pointer<_BatchReceiver>,
          ),
          int Function(
            int,
            int,
            _IdentityView,
            int,
            Pointer<Void>,
            Pointer<NativeFunction<_KnownRevokedC>>,
            Pointer<_BatchReceiver>,
          )
        >('gs_center_serve_batch_windows_once');
    _serveWindowsBatch(
      this,
      store,
      knownRevoked,
      onReceived,
      lookupApplication,
      (arena, revoked, receiver) => serve(
        _handle,
        connectedSocket,
        _linkString(groupId, _identityMaxIdBytes, arena),
        store._handle,
        nullptr,
        revoked,
        receiver,
      ),
    );
  }
}

void _serveWindowsBatch(
  NativeCenterClient? center,
  NativeBatchStore? store,
  NativeKnownRevoked knownRevoked,
  NativeBatchReceived onReceived,
  NativeBatchApplicationLookup lookupApplication,
  int Function(
    Arena,
    Pointer<NativeFunction<_KnownRevokedC>>,
    Pointer<_BatchReceiver>,
  )
  serve,
) {
  _withWindowsBatchHost(center, store, knownRevoked, (
    arena,
    revoked,
    rethrowTrust,
  ) {
    Object? failure;
    StackTrace? failureStack;
    void saveFailure(Object error, StackTrace stack) {
      failure ??= error;
      failureStack ??= stack;
    }

    final received = NativeCallable<_BatchReceivedC>.isolateLocal((
      Pointer<Void> _,
      _IdentityView source,
      _IdentityView batch,
    ) {
      try {
        onReceived(_copyLinkId(source), _copyLinkId(batch));
        return NativeCallStatus.ok.index;
      } catch (error, stack) {
        saveFailure(error, stack);
        return NativeCallStatus.internalError.index;
      }
    }, exceptionalReturn: 3);
    try {
      final lookup = _nativeBatchLookup(lookupApplication, saveFailure);
      try {
        final receiver = arena<_BatchReceiver>();
        receiver.ref
          ..structSize = sizeOf<_BatchReceiver>()
          ..context = nullptr
          ..received = received.nativeFunction
          ..lookup = lookup.nativeFunction;
        final status = serve(arena, revoked, receiver);
        rethrowTrust();
        if (failure != null) Error.throwWithStackTrace(failure!, failureStack!);
        _textCheck(status);
      } finally {
        lookup.close();
      }
    } finally {
      received.close();
    }
  });
}

NativeCallable<_BatchLookupC> _nativeBatchLookup(
  NativeBatchApplicationLookup lookupApplication,
  void Function(Object, StackTrace) onFailure,
) => NativeCallable<_BatchLookupC>.isolateLocal((
  Pointer<Void> _,
  Pointer<_BatchApplicationKey> expected,
  Pointer<Void> sinkContext,
  Pointer<NativeFunction<_BatchApplicationSinkC>> sink,
) {
  try {
    if (expected == nullptr ||
        sink == nullptr ||
        expected.ref.structSize < sizeOf<_BatchApplicationKey>() ||
        expected.ref.businessEpoch.length != 0) {
      return NativeCallStatus.recoveryRequired.index;
    }
    final request = expected.ref;
    final proof = lookupApplication(
      NativeBatchApplicationKey(
        applicationId: _copyLinkId(request.applicationId),
        spaceId: _copyLinkId(request.spaceId),
        replicaId: _copyLinkId(request.replicaId),
        businessEpoch: '',
        sourceReplicaId: _copyLinkId(request.sourceReplicaId),
        batchId: _copyLinkId(request.batchId),
        contentDigest: Uint8List.fromList([
          for (var i = 0; i < 32; i++) request.contentDigest[i],
        ]),
      ),
    );
    if (proof == null) return NativeCallStatus.noContent.index;
    if (proof.key.businessEpoch.isEmpty || proof.receipt.isEmpty) {
      return NativeCallStatus.recoveryRequired.index;
    }
    final submit = sink
        .asFunction<
          int Function(
            Pointer<Void>,
            Pointer<_BatchApplicationKey>,
            _IdentityView,
          )
        >();
    final submitted = using(
      (proofArena) => submit(
        sinkContext,
        _batchApplicationKeyView(proof.key, proofArena),
        _identityBytes(proof.receipt, proofArena),
      ),
    );
    return submitted == NativeCallStatus.ok.index
        ? submitted
        : NativeCallStatus.recoveryRequired.index;
  } catch (error, stack) {
    if (error is GlobalSendNativeException &&
        error.callStatus == NativeCallStatus.recoveryRequired) {
      return error.status;
    }
    onFailure(error, stack);
    return NativeCallStatus.internalError.index;
  }
}, exceptionalReturn: 3);

T _withWindowsBatchHost<T>(
  NativeCenterClient? center,
  NativeBatchStore? store,
  NativeKnownRevoked knownRevoked,
  T Function(Arena, Pointer<NativeFunction<_KnownRevokedC>>, void Function())
  run,
) {
  center?._sendingListedLink = true;
  store?._networkActive = true;
  try {
    return _withBatchRevocation(
      knownRevoked,
      (callback, rethrowTrust) =>
          using((arena) => run(arena, callback, rethrowTrust)),
    );
  } finally {
    store?._networkActive = false;
    center?._sendingListedLink = false;
  }
}

extension GlobalSendSignedRelayFiles on GlobalSendNative {
  bool get supportsSignedRelayFiles =>
      abiVersion >> 16 == 1 &&
      abiVersion >= 0x00010030 &&
      (featureBits & 549755813888) != 0 &&
      (featureBits & 32) != 0 &&
      _library.providesSymbol('gs_center_poll_relay_files_signed') &&
      _library.providesSymbol('gs_batch_stop_relay_file_polls');
}

extension NativeCenterSignedRelayFiles on NativeCenterClient {
  /// One signed relay inbox step on this owning worker. Advance the returned
  /// cursor even on transfer refusal. All callbacks expire before return.
  NativeRelayFilePoll pollSignedRelayFiles({
    required NativeBatchStore store,
    required String groupId,
    String after = '',
    required NativeIdentitySigner signer,
    required NativeKnownRevoked knownRevoked,
    required NativeBatchReceived onReceived,
    required NativeBatchApplicationLookup lookupApplication,
  }) {
    _requireLive();
    store._requireLive();
    final core = _api.core;
    if (!core.supportsSignedRelayFiles) {
      throw const GlobalSendNativeException(4);
    }
    if (core._library != store._api.library) {
      throw ArgumentError('Center and store must share the native SDK');
    }
    final poll = core._library
        .lookupFunction<
          Int32 Function(
            Uint64,
            _IdentityView,
            Uint64,
            _IdentityView,
            Pointer<_Signer>,
            Pointer<Void>,
            Pointer<NativeFunction<_KnownRevokedC>>,
            Pointer<_BatchReceiver>,
            Pointer<_RelayFilePoll>,
          ),
          int Function(
            int,
            _IdentityView,
            int,
            _IdentityView,
            Pointer<_Signer>,
            Pointer<Void>,
            Pointer<NativeFunction<_KnownRevokedC>>,
            Pointer<_BatchReceiver>,
            Pointer<_RelayFilePoll>,
          )
        >('gs_center_poll_relay_files_signed');
    late NativeRelayFilePoll result;
    _withSigner(signer, (nativeSigner, rethrowSigner) {
      _serveWindowsBatch(
        this,
        store,
        knownRevoked,
        onReceived,
        lookupApplication,
        (arena, revoked, receiver) {
          final output = arena<_RelayFilePoll>();
          output.ref.structSize = sizeOf<_RelayFilePoll>();
          final status = poll(
            _handle,
            _linkString(groupId, _identityMaxIdBytes, arena),
            store._handle,
            after.isEmpty
                ? arena<_IdentityView>().ref
                : _linkString(after, _identityMaxIdBytes, arena),
            nativeSigner,
            nullptr,
            revoked,
            receiver,
            output,
          );
          rethrowSigner();
          if (status == NativeCallStatus.ok.index) {
            final row = output.ref;
            if (row.attempted != 0 && row.attempted != 1) {
              throw StateError('Invalid native relay file poll');
            }
            result = (
              attempted: row.attempted == 1,
              transferStatus: row.transferStatus,
              peerStatus: row.peerStatus,
              retryAfterMs: row.retryAfterMs,
              nextAfter: row.nextAfter.length == 0 ? '' : row.nextAfter.read(),
            );
          }
          return status;
        },
      );
    });
    return result;
  }

  /// Wake a blocked poll without closing the store. Wait for the polling
  /// worker before closing either original owner; reopening resumes custody.
  void stopRelayFilePolls(NativeBatchStore store) {
    _requireLive();
    if (store._closed) throw StateError('Batch store is closed');
    final core = _api.core;
    if (!core.supportsSignedRelayFiles) {
      throw const GlobalSendNativeException(4);
    }
    if (core._library != store._api.library) {
      throw ArgumentError('Center and store must share the native SDK');
    }
    final stop = core._library
        .lookupFunction<Int32 Function(Uint64), int Function(int)>(
          'gs_batch_stop_relay_file_polls',
        );
    _textCheck(stop(store._handle));
  }
}
