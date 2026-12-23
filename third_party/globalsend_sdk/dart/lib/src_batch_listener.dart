part of 'globalsend_native.dart';

/// Attachment service work for another isolate in the same trusted application
/// process loading the same DLL; not a cross-application delegation mechanism.
/// Native permission checks still apply. Keep the original listener, center and
/// store open until its worker has stopped. Send only this record, not wrappers
/// or callbacks. The record is for attachment service and does not survive restart.
typedef NativeBatchAttachmentServiceWork = ({
  int listenerId,
  int centerId,
  int storeId,
  String groupId,
});

/// Borrowed control-listener work; the original session objects stay open.
typedef NativeBatchReceiveWork = ({
  int listenerId,
  int centerId,
  int storeId,
  String groupId,
});

/// One syncBatch listener with several approved spaces of the same installation.
/// Borrow only within this process. Stop the worker before changing the set or
/// closing any of its original listener, center or store owners.
typedef NativeRoutedSyncReceiveWork = ({
  int listenerId,
  int centerId,
  List<int> storeIds,
  String groupId,
});

typedef _SyncSpaceReceivedC = Int32 Function(
  Pointer<Void>,
  _IdentityView,
  _IdentityView,
  _IdentityView,
);

final class _RoutedSyncReceiver extends Struct {
  @UintPtr()
  external int structSize;
  external Pointer<Void> context;
  external Pointer<NativeFunction<_SyncSpaceReceivedC>> received;
  external Pointer<NativeFunction<_BatchLookupC>> lookup;
}

typedef _RoutedSyncServeC = Int32 Function(
  Uint64,
  Uint32,
  Uint32,
  Uint64,
  _IdentityView,
  Pointer<Uint64>,
  UintPtr,
  Pointer<Void>,
  Pointer<NativeFunction<_KnownRevokedC>>,
  Pointer<_RoutedSyncReceiver>,
  Pointer<_BatchDownloadConfig>,
);
typedef _RoutedSyncServeDart = int Function(
  int,
  int,
  int,
  int,
  _IdentityView,
  Pointer<Uint64>,
  int,
  Pointer<Void>,
  Pointer<NativeFunction<_KnownRevokedC>>,
  Pointer<_RoutedSyncReceiver>,
  Pointer<_BatchDownloadConfig>,
);

typedef _BatchListenerServeC = Int32 Function(
  Uint64,
  Uint32,
  Uint32,
  Uint64,
  _IdentityView,
  Uint64,
  Pointer<Void>,
  Pointer<NativeFunction<_KnownRevokedC>>,
  Pointer<_BatchReceiver>,
);
typedef _BatchListenerServeDart = int Function(
  int,
  int,
  int,
  int,
  _IdentityView,
  int,
  Pointer<Void>,
  Pointer<NativeFunction<_KnownRevokedC>>,
  Pointer<_BatchReceiver>,
);

typedef _BatchListenerDownloadsC = Int32 Function(
  Uint64,
  Uint32,
  Uint32,
  Uint64,
  _IdentityView,
  Uint64,
  Pointer<Void>,
  Pointer<NativeFunction<_KnownRevokedC>>,
  Pointer<_BatchReceiver>,
  Pointer<_BatchDownloadConfig>,
);
typedef _BatchListenerDownloadsDart = int Function(
  int,
  int,
  int,
  int,
  _IdentityView,
  int,
  Pointer<Void>,
  Pointer<NativeFunction<_KnownRevokedC>>,
  Pointer<_BatchReceiver>,
  Pointer<_BatchDownloadConfig>,
);

typedef _BatchListenerAttachmentC = Int32 Function(
  Uint64,
  Uint32,
  Uint32,
  Uint64,
  _IdentityView,
  Uint64,
  Pointer<Void>,
  Pointer<NativeFunction<_KnownRevokedC>>,
  Pointer<Void>,
  Pointer<NativeFunction<_BatchAuthorizeC>>,
);
typedef _BatchListenerAttachmentDart = int Function(
  int,
  int,
  int,
  int,
  _IdentityView,
  int,
  Pointer<Void>,
  Pointer<NativeFunction<_KnownRevokedC>>,
  Pointer<Void>,
  Pointer<NativeFunction<_BatchAuthorizeC>>,
);

extension GlobalSendWindowsBatchListener on GlobalSendNative {
  bool get supportsWindowsBatchListener =>
      supportsWindowsBatchReceiver &&
      (featureBits & 4194304) != 0 &&
      _library.providesSymbol('gs_batch_listener_open_windows') &&
      _library.providesSymbol('gs_batch_listener_close_windows') &&
      _library.providesSymbol('gs_batch_listener_serve_windows_once');

  bool get supportsWindowsRoutedSync =>
      abiVersion >= 0x0001003b &&
      supportsWindowsBatchListener &&
      _library.providesSymbol(
        'gs_batch_listener_serve_routed_sync_windows_once',
      );

  /// Serve one request for the supplied approved spaces. A receipt lookup
  /// includes its original space ID; return only that provider's proof.
  /// False means no new connection, not a lost or failed transfer.
  bool serveWindowsRoutedSyncOnce(
    NativeRoutedSyncReceiveWork work, {
    bool reuseSyncConnection = false,
    required int acceptTimeoutMs,
    required int ioTimeoutMs,
    required NativeKnownRevoked knownRevoked,
    required void Function(
      String spaceId,
      String sourceReplicaId,
      String batchId,
    )
    onReceived,
    required NativeBatchApplicationLookup lookupApplication,
    void Function(NativeBatchDownloadWork work)? onDownloadOffered,
    int downloadConnectTimeoutMs = 5000,
    int downloadHeaderTimeoutMs = 15000,
    int downloadIdleTimeoutMs = 15000,
  }) {
    if (!supportsWindowsRoutedSync)
      throw GlobalSendNativeException(NativeCallStatus.notSupported.index);
    _unsigned(work.listenerId, 'listenerId');
    _unsigned(work.centerId, 'centerId');
    RangeError.checkValueInInterval(work.storeIds.length, 1, 64, 'stores');
    RangeError.checkValueInInterval(
      acceptTimeoutMs,
      1,
      0x7fffffff,
      'acceptTimeoutMs',
    );
    RangeError.checkValueInInterval(ioTimeoutMs, 1, 0x7fffffff, 'ioTimeoutMs');
    if (onDownloadOffered != null) {
      RangeError.checkValueInInterval(downloadConnectTimeoutMs, 1, 0x7fffffff);
      RangeError.checkValueInInterval(downloadHeaderTimeoutMs, 1, 0x7fffffff);
      RangeError.checkValueInInterval(downloadIdleTimeoutMs, 1, 0x7fffffff);
    }
    const next = 'gs_batch_listener_serve_routed_sync_windows_next';
    final serve = _library
        .lookupFunction<_RoutedSyncServeC, _RoutedSyncServeDart>(
          reuseSyncConnection && _library.providesSymbol(next)
              ? next
              : 'gs_batch_listener_serve_routed_sync_windows_once',
        );
    return _withWindowsBatchHost(null, null, knownRevoked, (
      arena,
      revoked,
      rethrowTrust,
    ) {
      final group = _linkString(work.groupId, _identityMaxIdBytes, arena);
      final stores = arena<Uint64>(work.storeIds.length);
      for (var index = 0; index < work.storeIds.length; index++) {
        final id = work.storeIds[index];
        _unsigned(id, 'storeId');
        stores[index] = id;
      }
      Object? failure;
      StackTrace? failureStack;
      void saveFailure(Object error, StackTrace stack) {
        failure ??= error;
        failureStack ??= stack;
      }

      final received = NativeCallable<_SyncSpaceReceivedC>.isolateLocal((
        Pointer<Void> _,
        _IdentityView space,
        _IdentityView source,
        _IdentityView batch,
      ) {
        try {
          onReceived(
            _copyLinkId(space),
            _copyLinkId(source),
            _copyLinkId(batch),
          );
          return NativeCallStatus.ok.index;
        } catch (error, stack) {
          saveFailure(error, stack);
          return NativeCallStatus.internalError.index;
        }
      }, exceptionalReturn: 3);
      try {
        final lookup = _nativeBatchLookup(lookupApplication, saveFailure);
        try {
          final receiver = arena<_RoutedSyncReceiver>();
          receiver.ref
            ..structSize = sizeOf<_RoutedSyncReceiver>()
            ..context = nullptr
            ..received = received.nativeFunction
            ..lookup = lookup.nativeFunction;
          int invoke(Pointer<_BatchDownloadConfig> downloads) => serve(
            work.listenerId,
            acceptTimeoutMs,
            ioTimeoutMs,
            work.centerId,
            group,
            stores,
            work.storeIds.length,
            nullptr,
            revoked,
            receiver,
            downloads,
          );
          final status = onDownloadOffered == null
              ? invoke(nullptr)
              : _withBatchDownloadConfig(
                  this,
                  work.centerId,
                  arena,
                  (job) => onDownloadOffered(job.toWork()),
                  downloadConnectTimeoutMs,
                  downloadHeaderTimeoutMs,
                  downloadIdleTimeoutMs,
                  invoke,
                );
          rethrowTrust();
          if (failure != null)
            Error.throwWithStackTrace(failure!, failureStack!);
          if (status == NativeCallStatus.deadlineExceeded.index) return false;
          _textCheck(status);
          return true;
        } finally {
          lookup.close();
        }
      } finally {
        received.close();
      }
    });
  }

  bool get supportsWindowsBatchAttachmentListener =>
      supportsWindowsBatchListener &&
      supportsWindowsDirectoryBatch &&
      _library.providesSymbol(
        'gs_batch_listener_serve_attachment_windows_once',
      );

  /// Run one incoming TLS exchange on this isolate. Send only the work record,
  /// and construct snapshot/policy callbacks on the worker. Queue download work
  /// and durable receipts, but do not run downloads or apply inside callbacks.
  bool serveWindowsBatchWorkOnce(
    NativeBatchReceiveWork work, {
    required int acceptTimeoutMs,
    required int ioTimeoutMs,
    required NativeKnownRevoked knownRevoked,
    required NativeBatchReceived onReceived,
    required NativeBatchApplicationLookup lookupApplication,
    void Function(NativeBatchDownloadWork work)? onDownloadOffered,
    int? downloadConnectTimeoutMs,
    int? downloadHeaderTimeoutMs,
    int? downloadIdleTimeoutMs,
  }) => _serveWindowsBatchListener(
    this,
    work,
    null,
    null,
    acceptTimeoutMs,
    ioTimeoutMs,
    knownRevoked,
    onReceived,
    lookupApplication,
    onDownloadOffered == null ? null : (job) => onDownloadOffered(job.toWork()),
    downloadConnectTimeoutMs,
    downloadHeaderTimeoutMs,
    downloadIdleTimeoutMs,
  );

  /// Serve one attachment connection on this worker's calling thread. Its
  /// callbacks belong to this isolate and are never passed to downloader threads.
  /// The original owner must keep all work resources open, and close only after
  /// worker settlement. Native pins synchronize access; Dart busy flags in the
  /// original isolate are not cross-isolate locks. False is an idle timeout;
  /// true means a connection was handled, including protocol refusals.
  bool serveWindowsBatchAttachmentWorkOnce(
    NativeBatchAttachmentServiceWork work, {
    required int acceptTimeoutMs,
    required int ioTimeoutMs,
    required NativeKnownRevoked knownRevoked,
    required NativeBatchAttachmentAuthorize authorize,
  }) {
    if (!supportsWindowsBatchAttachmentListener) {
      throw GlobalSendNativeException(NativeCallStatus.notSupported.index);
    }
    _unsigned(work.listenerId, 'listenerId');
    _unsigned(work.centerId, 'centerId');
    _unsigned(work.storeId, 'storeId');
    RangeError.checkValueInInterval(
      acceptTimeoutMs,
      1,
      0x7fffffff,
      'acceptTimeoutMs',
    );
    RangeError.checkValueInInterval(ioTimeoutMs, 1, 0x7fffffff, 'ioTimeoutMs');
    final serve = _library
        .lookupFunction<
          _BatchListenerAttachmentC,
          _BatchListenerAttachmentDart
        >('gs_batch_listener_serve_attachment_windows_once');
    return _withBatchRevocation(knownRevoked, (revoked, rethrowTrust) {
      return _withBatchAttachmentAuthorization(authorize, (
        scope,
        rethrowAuthorization,
      ) {
        return using((arena) {
          final status = serve(
            work.listenerId,
            acceptTimeoutMs,
            ioTimeoutMs,
            work.centerId,
            _linkString(work.groupId, _identityMaxIdBytes, arena),
            work.storeId,
            nullptr,
            revoked,
            nullptr,
            scope,
          );
          rethrowTrust();
          rethrowAuthorization();
          if (status == NativeCallStatus.deadlineExceeded.index) return false;
          _textCheck(status);
          return true;
        });
      });
    });
  }

  /// Binds one concrete numeric IP on the owning worker isolate.
  /// Port zero lets Windows select an available port; publish [NativeWindowsBatchListener.port].
  NativeWindowsBatchListener openWindowsBatchListener({
    required String bindAddress,
    int port = 0,
  }) {
    if (!supportsWindowsBatchListener) {
      throw GlobalSendNativeException(NativeCallStatus.notSupported.index);
    }
    RangeError.checkValueInInterval(port, 0, 65535, 'port');
    final open = _library
        .lookupFunction<
          Int32 Function(
            _IdentityView,
            Uint16,
            Pointer<Uint64>,
            Pointer<Uint16>,
          ),
          int Function(_IdentityView, int, Pointer<Uint64>, Pointer<Uint16>)
        >('gs_batch_listener_open_windows');
    return using((arena) {
      final handle = arena<Uint64>();
      final actualPort = arena<Uint16>();
      _textCheck(
        open(_linkString(bindAddress, 128, arena), port, handle, actualPort),
      );
      return NativeWindowsBatchListener._(this, handle.value, actualPort.value);
    });
  }
}

/// SDK-owned Windows listener. Object serve methods use their owning isolate.
/// For a separate attachment executor, send only createAttachmentServiceWork's
/// record. Close explicitly after every serving worker has stopped.
final class NativeWindowsBatchListener {
  NativeWindowsBatchListener._(this._core, this._handle, this.port);

  final GlobalSendNative _core;
  final int _handle;
  final int port;
  bool _closed = false;

  /// Serves one accepted connection synchronously. False is a recoverable
  /// idle timeout; true says a connection was handled, not that it was applied.
  /// With [onDownloadOffered], supply all three download timeouts explicitly.
  /// Its callback only enqueues work; run it on a same-process background isolate
  /// after this call returns, keeping the original center, store and job open.
  bool serveNext({
    required NativeCenterClient center,
    required NativeBatchStore store,
    required String groupId,
    required int acceptTimeoutMs,
    required int ioTimeoutMs,
    required NativeKnownRevoked knownRevoked,
    required NativeBatchReceived onReceived,
    required NativeBatchApplicationLookup lookupApplication,
    NativeBatchDownloadOffered? onDownloadOffered,
    int? downloadConnectTimeoutMs,
    int? downloadHeaderTimeoutMs,
    int? downloadIdleTimeoutMs,
  }) {
    final work = createReceiveWork(
      center: center,
      store: store,
      groupId: groupId,
    );
    return _serveWindowsBatchListener(
      _core,
      work,
      center,
      store,
      acceptTimeoutMs,
      ioTimeoutMs,
      knownRevoked,
      onReceived,
      lookupApplication,
      onDownloadOffered,
      downloadConnectTimeoutMs,
      downloadHeaderTimeoutMs,
      downloadIdleTimeoutMs,
    );
  }

  NativeBatchReceiveWork createReceiveWork({
    required NativeCenterClient center,
    required NativeBatchStore store,
    required String groupId,
  }) {
    _requireResources(center, store);
    _identityEncoded(groupId, _identityMaxIdBytes);
    return (
      listenerId: _handle,
      centerId: center._handle,
      storeId: store._handle,
      groupId: groupId,
    );
  }

  NativeRoutedSyncReceiveWork createRoutedSyncReceiveWork({
    required NativeCenterClient center,
    required List<NativeBatchStore> stores,
    required String groupId,
  }) {
    if (!_core.supportsWindowsRoutedSync)
      throw GlobalSendNativeException(NativeCallStatus.notSupported.index);
    RangeError.checkValueInInterval(stores.length, 1, 64, 'stores');
    _identityEncoded(groupId, _identityMaxIdBytes);
    for (final store in stores) {
      _requireResources(center, store);
    }
    return (
      listenerId: _handle,
      centerId: center._handle,
      storeIds: List.unmodifiable(stores.map((store) => store._handle)),
      groupId: groupId,
    );
  }

  /// Prepare restricted source-side attachment work for a same-process worker.
  /// Keep these original objects open until that worker has stopped. Bind and
  /// publish a separate attachment listener; do not mix protocols on one port.
  NativeBatchAttachmentServiceWork createAttachmentServiceWork({
    required NativeCenterClient center,
    required NativeBatchStore store,
    required String groupId,
  }) {
    _requireResources(center, store);
    if (!_core.supportsWindowsBatchAttachmentListener) {
      throw GlobalSendNativeException(NativeCallStatus.notSupported.index);
    }
    _identityEncoded(groupId, _identityMaxIdBytes);
    return (
      listenerId: _handle,
      centerId: center._handle,
      storeId: store._handle,
      groupId: groupId,
    );
  }

  /// Serves one authorized outbound attachment request. Bind a separate
  /// listener and publish its own endpoint; do not mix protocols on one port.
  /// The return value has the same idle/connection semantics as [serveNext].
  bool serveNextAttachment({
    required NativeCenterClient center,
    required NativeBatchStore store,
    required String groupId,
    required int acceptTimeoutMs,
    required int ioTimeoutMs,
    required NativeKnownRevoked knownRevoked,
    required NativeBatchAttachmentAuthorize authorize,
  }) {
    _requireServe(center, store, acceptTimeoutMs, ioTimeoutMs);
    if (!_core.supportsWindowsBatchAttachmentListener) {
      throw GlobalSendNativeException(NativeCallStatus.notSupported.index);
    }
    final serve = _core._library
        .lookupFunction<
          _BatchListenerAttachmentC,
          _BatchListenerAttachmentDart
        >('gs_batch_listener_serve_attachment_windows_once');
    var idle = false;
    _serveWindowsBatchAttachment(center, store, knownRevoked, authorize, (
      arena,
      revoked,
      scope,
    ) {
      final status = serve(
        _handle,
        acceptTimeoutMs,
        ioTimeoutMs,
        center._handle,
        _linkString(groupId, _identityMaxIdBytes, arena),
        store._handle,
        nullptr,
        revoked,
        nullptr,
        scope,
      );
      idle = status == NativeCallStatus.deadlineExceeded.index;
      return idle ? NativeCallStatus.ok.index : status;
    });
    return !idle;
  }

  void _requireServe(
    NativeCenterClient center,
    NativeBatchStore store,
    int acceptTimeoutMs,
    int ioTimeoutMs,
  ) {
    _requireResources(center, store);
    RangeError.checkValueInInterval(
      acceptTimeoutMs,
      1,
      0x7fffffff,
      'acceptTimeoutMs',
    );
    RangeError.checkValueInInterval(ioTimeoutMs, 1, 0x7fffffff, 'ioTimeoutMs');
  }

  void _requireResources(NativeCenterClient center, NativeBatchStore store) {
    if (_closed) throw StateError('Windows batch listener is closed');
    if (center._api.core._library != _core._library ||
        store._api.library != _core._library) {
      throw ArgumentError(
        'Listener, center and store must share the native SDK',
      );
    }
    center._requireLive();
    store._requireLive();
  }

  /// If close is attempted during a callback, busy requires retrying after
  /// the active serve returns. Callbacks should never reenter this listener.
  void close() {
    if (_closed) return;
    final close = _core._library
        .lookupFunction<Int32 Function(Uint64), int Function(int)>(
          'gs_batch_listener_close_windows',
        );
    _textCheck(close(_handle));
    _closed = true;
  }
}

bool _serveWindowsBatchListener(
  GlobalSendNative core,
  NativeBatchReceiveWork work,
  NativeCenterClient? ownerCenter,
  NativeBatchStore? ownerStore,
  int acceptTimeoutMs,
  int ioTimeoutMs,
  NativeKnownRevoked knownRevoked,
  NativeBatchReceived onReceived,
  NativeBatchApplicationLookup lookupApplication,
  NativeBatchDownloadOffered? onDownloadOffered,
  int? downloadConnectTimeoutMs,
  int? downloadHeaderTimeoutMs,
  int? downloadIdleTimeoutMs,
) {
  if (!core.supportsWindowsBatchListener) {
    throw GlobalSendNativeException(NativeCallStatus.notSupported.index);
  }
  _unsigned(work.listenerId, 'listenerId');
  _unsigned(work.centerId, 'centerId');
  _unsigned(work.storeId, 'storeId');
  RangeError.checkValueInInterval(
    acceptTimeoutMs,
    1,
    0x7fffffff,
    'acceptTimeoutMs',
  );
  RangeError.checkValueInInterval(ioTimeoutMs, 1, 0x7fffffff, 'ioTimeoutMs');
  if (onDownloadOffered != null) {
    if (!core.supportsWindowsBatchDownloadListener) {
      throw GlobalSendNativeException(NativeCallStatus.notSupported.index);
    }
    for (final entry in {
      'downloadConnectTimeoutMs': downloadConnectTimeoutMs,
      'downloadHeaderTimeoutMs': downloadHeaderTimeoutMs,
      'downloadIdleTimeoutMs': downloadIdleTimeoutMs,
    }.entries) {
      if (entry.value == null) throw ArgumentError.notNull(entry.key);
      RangeError.checkValueInInterval(entry.value!, 1, 0x7fffffff, entry.key);
    }
  } else if (downloadConnectTimeoutMs != null ||
      downloadHeaderTimeoutMs != null ||
      downloadIdleTimeoutMs != null) {
    throw ArgumentError('Download timeouts require onDownloadOffered');
  }
  final serve = onDownloadOffered == null
      ? core._library
            .lookupFunction<_BatchListenerServeC, _BatchListenerServeDart>(
              'gs_batch_listener_serve_windows_once',
            )
      : null;
  final serveDownloads = onDownloadOffered != null
      ? core._library.lookupFunction<
          _BatchListenerDownloadsC,
          _BatchListenerDownloadsDart
        >('gs_batch_listener_serve_with_downloads_windows_once')
      : null;
  var idle = false;
  _serveWindowsBatch(
    ownerCenter,
    ownerStore,
    knownRevoked,
    onReceived,
    lookupApplication,
    (arena, revoked, receiver) {
      final group = _linkString(work.groupId, _identityMaxIdBytes, arena);
      final status = serve != null
          ? serve(
              work.listenerId,
              acceptTimeoutMs,
              ioTimeoutMs,
              work.centerId,
              group,
              work.storeId,
              nullptr,
              revoked,
              receiver,
            )
          : _withBatchDownloadConfig(
              core,
              work.centerId,
              arena,
              onDownloadOffered!,
              downloadConnectTimeoutMs!,
              downloadHeaderTimeoutMs!,
              downloadIdleTimeoutMs!,
              (config) => serveDownloads!(
                work.listenerId,
                acceptTimeoutMs,
                ioTimeoutMs,
                work.centerId,
                group,
                work.storeId,
                nullptr,
                revoked,
                receiver,
                config,
              ),
            );
      idle = status == NativeCallStatus.deadlineExceeded.index;
      return idle ? NativeCallStatus.ok.index : status;
    },
  );
  return !idle;
}
