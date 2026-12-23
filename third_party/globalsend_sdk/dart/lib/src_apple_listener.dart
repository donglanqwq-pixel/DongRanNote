part of 'globalsend_native.dart';

typedef NativeAppleLinkWork = NativeWindowsLinkWork;

typedef _AppleRoutedServeC = Int32 Function(
  Uint64,
  Uint32,
  Uint32,
  Pointer<Uint64>,
  UintPtr,
  Pointer<Void>,
  Pointer<NativeFunction<_KnownRevokedC>>,
  Pointer<_RoutedSyncReceiver>,
  Pointer<_BatchDownloadConfig>,
);
typedef _AppleRoutedServeDart = int Function(
  int,
  int,
  int,
  Pointer<Uint64>,
  int,
  Pointer<Void>,
  Pointer<NativeFunction<_KnownRevokedC>>,
  Pointer<_RoutedSyncReceiver>,
  Pointer<_BatchDownloadConfig>,
);
typedef _AppleBatchServeC = Int32 Function(
  Uint64,
  Uint32,
  Uint32,
  Uint64,
  Pointer<Void>,
  Pointer<NativeFunction<_KnownRevokedC>>,
  Pointer<_BatchReceiver>,
  Pointer<_BatchDownloadConfig>,
);
typedef _AppleBatchServeDart = int Function(
  int,
  int,
  int,
  int,
  Pointer<Void>,
  Pointer<NativeFunction<_KnownRevokedC>>,
  Pointer<_BatchReceiver>,
  Pointer<_BatchDownloadConfig>,
);
typedef _AppleAttachmentServeC = Int32 Function(
  Uint64,
  Uint32,
  Uint32,
  Uint64,
  Pointer<Void>,
  Pointer<NativeFunction<_KnownRevokedC>>,
  Pointer<Void>,
  Pointer<NativeFunction<_BatchAuthorizeC>>,
);
typedef _AppleAttachmentServeDart = int Function(
  int,
  int,
  int,
  int,
  Pointer<Void>,
  Pointer<NativeFunction<_KnownRevokedC>>,
  Pointer<Void>,
  Pointer<NativeFunction<_BatchAuthorizeC>>,
);
typedef _AppleLinkServeC = Int32 Function(
  Uint64,
  Uint32,
  Uint32,
  Pointer<Void>,
  Pointer<NativeFunction<_KnownRevokedC>>,
  Pointer<_LinkReceiver>,
);
typedef _AppleLinkServeDart = int Function(
  int,
  int,
  int,
  Pointer<Void>,
  Pointer<NativeFunction<_KnownRevokedC>>,
  Pointer<_LinkReceiver>,
);

typedef _AppleListenerOpenC = Int32 Function(
  Uint64,
  _IdentityView,
  _IdentityView,
  Uint16,
  Uint32,
  Pointer<Void>,
  Pointer<NativeFunction<_KnownRevokedC>>,
  Pointer<Uint64>,
  Pointer<Uint16>,
);
typedef _AppleListenerOpenDart = int Function(
  int,
  _IdentityView,
  _IdentityView,
  int,
  int,
  Pointer<Void>,
  Pointer<NativeFunction<_KnownRevokedC>>,
  Pointer<Uint64>,
  Pointer<Uint16>,
);

extension NativeAppleListenerOwner on NativeCenterClient {
  /// Bind one numeric address with this center's existing Apple identity.
  /// Startup trust is synchronous; no Dart callback is retained after open.
  NativeAppleLinkListener openAppleLinkListener({
    required String groupId,
    required String bindAddress,
    int port = 0,
    int startTimeoutMs = 5000,
    required NativeKnownRevoked knownRevoked,
  }) {
    _requireLive();
    if (!_api.core.supportsAppleLinkListener)
      throw const GlobalSendNativeException(4);
    final opened = _openAppleListener(
      this,
      'gs_center_open_link_listener_apple',
      groupId,
      bindAddress,
      port,
      startTimeoutMs,
      knownRevoked,
    );
    return NativeAppleLinkListener._(this, groupId, opened.id, opened.port);
  }

  NativeAppleBatchListener openAppleBatchListener({
    required String groupId,
    required String bindAddress,
    int port = 0,
    int startTimeoutMs = 5000,
    required NativeKnownRevoked knownRevoked,
  }) => _openAppleBatch(
    groupId,
    bindAddress,
    port,
    startTimeoutMs,
    knownRevoked,
    false,
  );
  NativeAppleBatchListener openAppleBatchAttachmentListener({
    required String groupId,
    required String bindAddress,
    int port = 0,
    int startTimeoutMs = 5000,
    required NativeKnownRevoked knownRevoked,
  }) => _openAppleBatch(
    groupId,
    bindAddress,
    port,
    startTimeoutMs,
    knownRevoked,
    true,
  );
  NativeAppleBatchListener _openAppleBatch(
    String group,
    String address,
    int port,
    int timeout,
    NativeKnownRevoked revoked,
    bool attachment,
  ) {
    _requireLive();
    final core = _api.core;
    if (!(attachment
        ? core.supportsAppleBatchAttachmentListener
        : core.supportsAppleBatchListener)) {
      throw const GlobalSendNativeException(4);
    }
    final opened = _openAppleListener(
      this,
      attachment
          ? 'gs_center_open_batch_attachment_listener_apple'
          : 'gs_center_open_batch_listener_apple',
      group,
      address,
      port,
      timeout,
      revoked,
    );
    return NativeAppleBatchListener._(
      this,
      group,
      opened.id,
      opened.port,
      attachment,
    );
  }
}

({int id, int port}) _openAppleListener(
  NativeCenterClient center,
  String symbol,
  String group,
  String address,
  int port,
  int timeout,
  NativeKnownRevoked revoked,
) {
  RangeError.checkValueInInterval(port, 0, 65535, 'port');
  RangeError.checkValueInInterval(timeout, 1, 0x7fffffff, 'startTimeoutMs');
  final open = center._api.core._library
      .lookupFunction<_AppleListenerOpenC, _AppleListenerOpenDart>(symbol);
  return _withBatchRevocation(
    revoked,
    (callback, rethrowTrust) => using((arena) {
      final handle = arena<Uint64>();
      final actualPort = arena<Uint16>();
      final status = open(
        center._handle,
        _linkString(group, _identityMaxIdBytes, arena),
        _linkString(address, 128, arena),
        port,
        timeout,
        nullptr,
        callback,
        handle,
        actualPort,
      );
      rethrowTrust();
      _textCheck(status);
      return (id: handle.value, port: actualPort.value);
    }),
  );
}

/// Explicit owner. close wakes accept/TLS; wait for the serving worker before
/// closing the original center/inbox. Only plain Work records cross isolates.
final class NativeAppleLinkListener {
  NativeAppleLinkListener._(
    this._center,
    this.groupId,
    this._handle,
    this.port,
  );
  final NativeCenterClient _center;
  final String groupId;
  final int _handle;
  final int port;
  bool _closed = false;
  NativeAppleLinkWork createLinkWork() {
    if (_closed) throw StateError('Apple link listener is closed');
    _center._requireLive();
    return (centerId: _center._handle, listenerId: _handle, groupId: groupId);
  }

  void close() {
    if (_closed) return;
    _closeAppleListener(_center._api.core, _handle, true);
    _closed = true;
  }
}

/// Separate control/attachment listener owner, bound to one center and group.
/// Keep this object, its center and all stores alive until every worker exits.
/// Native inbox/metadata admission may still report BUSY; callbacks do not
/// permit arbitrary parallel access or cross-process handle delegation.
final class NativeAppleBatchListener {
  NativeAppleBatchListener._(
    this._center,
    this.groupId,
    this._handle,
    this.port,
    this._attachment,
  );
  final NativeCenterClient _center;
  final String groupId;
  final int _handle;
  final int port;
  final bool _attachment;
  bool _closed = false;
  void _requireStore(NativeBatchStore store, bool attachment) {
    if (_closed) throw StateError('Apple batch listener is closed');
    if (_attachment != attachment)
      throw StateError('Listener protocol does not match work');
    _center._requireLive();
    store._requireLive();
    if (store._api.library != _center._api.core._library) {
      throw ArgumentError(
        'Listener, center and store must share the native SDK',
      );
    }
  }

  NativeBatchReceiveWork createReceiveWork({required NativeBatchStore store}) {
    _requireStore(store, false);
    return (
      listenerId: _handle,
      centerId: _center._handle,
      storeId: store._handle,
      groupId: groupId,
    );
  }

  NativeRoutedSyncReceiveWork createRoutedSyncWork({
    required List<NativeBatchStore> stores,
  }) {
    if (!_center._api.core.supportsAppleRoutedSync)
      throw const GlobalSendNativeException(4);
    RangeError.checkValueInInterval(stores.length, 1, 64, 'stores');
    final spaces = <String>{};
    for (final store in stores) {
      _requireStore(store, false);
      if (!spaces.add(store._spaceId))
        throw ArgumentError('Routed stores must have distinct spaces');
    }
    return (
      listenerId: _handle,
      centerId: _center._handle,
      storeIds: List.unmodifiable(stores.map((s) => s._handle)),
      groupId: groupId,
    );
  }

  NativeBatchAttachmentServiceWork createAttachmentServiceWork({
    required NativeBatchStore store,
  }) {
    _requireStore(store, true);
    return (
      listenerId: _handle,
      centerId: _center._handle,
      storeId: store._handle,
      groupId: groupId,
    );
  }

  void close() {
    if (_closed) return;
    _closeAppleListener(_center._api.core, _handle, false);
    _closed = true;
  }
}

void _closeAppleListener(GlobalSendNative core, int id, bool link) {
  _unsigned(id, 'listenerId');
  final close = core._library
      .lookupFunction<Int32 Function(Uint64), int Function(int)>(
        link ? 'gs_link_listener_close_apple' : 'gs_batch_listener_close_apple',
      );
  final status = close(id);
  if (status != NativeCallStatus.invalidHandle.index) _textCheck(status);
}

extension NativeAppleListenerWork on GlobalSendNative {
  /// Wake accept/TLS, then await the serving worker before releasing owners.
  void closeAppleLinkListenerForWork(NativeAppleLinkWork work) {
    if (!supportsAppleLinkListener) throw const GlobalSendNativeException(4);
    _closeAppleListener(this, work.listenerId, true);
  }

  void closeAppleBatchListenerForWork(Object work) {
    if (!supportsAppleBatchListener) throw const GlobalSendNativeException(4);
    final listener = switch (work) {
      NativeBatchReceiveWork(:final listenerId) => listenerId,
      NativeRoutedSyncReceiveWork(:final listenerId) => listenerId,
      _ => throw ArgumentError.value(
        work,
        'work',
        'Expected batch listener Work',
      ),
    };
    _closeAppleListener(this, listener, false);
  }

  /// One bounded control exchange. False means idle accept only. Download
  /// callbacks hand off plain Work; run jobs after this serve has returned.
  bool serveAppleBatchOnce(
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
  }) {
    if (!supportsAppleBatchListener) throw const GlobalSendNativeException(4);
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
    final serve = _library
        .lookupFunction<_AppleBatchServeC, _AppleBatchServeDart>(
          'gs_batch_listener_serve_apple_once',
        );
    var idle = false;
    _serveWindowsBatch(
      null,
      null,
      knownRevoked,
      onReceived,
      lookupApplication,
      (arena, revoked, receiver) {
        int invoke(Pointer<_BatchDownloadConfig> config) => serve(
          work.listenerId,
          acceptTimeoutMs,
          ioTimeoutMs,
          work.storeId,
          nullptr,
          revoked,
          receiver,
          config,
        );
        final status = onDownloadOffered == null
            ? invoke(nullptr)
            : _withBatchDownloadConfig(
                this,
                work.centerId,
                arena,
                (job) => onDownloadOffered(job.toWork()),
                downloadConnectTimeoutMs!,
                downloadHeaderTimeoutMs!,
                downloadIdleTimeoutMs!,
                invoke,
              );
        idle = status == NativeCallStatus.noContent.index;
        return idle ? NativeCallStatus.ok.index : status;
      },
    );
    return !idle;
  }

  bool serveAppleLinkOnce(
    NativeAppleLinkWork work, {
    required String privateInboxRoot,
    required int acceptTimeoutMs,
    required int ioTimeoutMs,
    required NativeKnownRevoked knownRevoked,
    required NativeLinkAuthorize authorize,
    NativeLinkLaunchUrl? launch,
    bool acceptText = false,
    bool recoverableInbox = false,
    NativeLinkReceived? onReceived,
  }) {
    if (!supportsAppleLinkListener) throw const GlobalSendNativeException(4);
    if (acceptText && !supportsTextDelivery)
      throw const GlobalSendNativeException(4);
    if (recoverableInbox && !supportsLinkInboxRecovery) {
      throw const GlobalSendNativeException(4);
    }
    _unsigned(work.listenerId, 'listenerId');
    _unsigned(work.centerId, 'centerId');
    RangeError.checkValueInInterval(
      acceptTimeoutMs,
      1,
      0x7fffffff,
      'acceptTimeoutMs',
    );
    RangeError.checkValueInInterval(ioTimeoutMs, 1, 0x7fffffff, 'ioTimeoutMs');
    final serve = _library
        .lookupFunction<_AppleLinkServeC, _AppleLinkServeDart>(
          'gs_link_listener_serve_apple_once',
        );
    return _withBatchRevocation(knownRevoked, (revoked, rethrowTrust) {
      Object? error;
      StackTrace? trace;
      final allowed = NativeCallable<_AuthorizeLinkC>.isolateLocal((
        Pointer<Void> _,
        Pointer<_LinkEndpoint> source,
        int kind,
        Pointer<_LinkEndpoint> target,
      ) {
        try {
          return authorize(
                _copyEndpoint(source),
                NativeLinkKind.values[kind - 1],
                _copyEndpoint(target),
              )
              ? 1
              : 0;
        } catch (failure, stack) {
          error ??= failure;
          trace ??= stack;
          return 0;
        }
      }, exceptionalReturn: 0);
      final launchCallback = launch == null
          ? null
          : NativeCallable<_LaunchLinkC>.isolateLocal((
              Pointer<Void> _,
              _IdentityView url,
            ) {
              try {
                if (url.data == nullptr ||
                    url.length < 1 ||
                    url.length > _linkUrlLimit) {
                  return NativeLinkLaunch.failed.index + 1;
                }
                return launch(utf8.decode(url.data.asTypedList(url.length)))
                        .index +
                    1;
              } catch (failure, stack) {
                error ??= failure;
                trace ??= stack;
                return NativeLinkLaunch.indeterminate.index + 1;
              }
            }, exceptionalReturn: 3);
      final receivedCallback = onReceived == null
          ? null
          : NativeCallable<_ObserveLinkC>.isolateLocal((
              Pointer<Void> _,
              Pointer<_LinkEndpoint> source,
              _IdentityView id,
              int type,
              _IdentityView body,
              int receipt,
            ) {
              try {
                if (receipt != NativeLinkReceipt.received.index + 1) {
                  throw StateError('Invalid native link receipt');
                }
                final kind = _linkMessageKind(type);
                onReceived(
                  _copyEndpoint(source),
                  _copyLinkId(id),
                  kind,
                  _linkMessageBody(kind, body),
                );
              } catch (failure, stack) {
                error ??= failure;
                trace ??= stack;
              }
            });
      try {
        return using((arena) {
          final receiver = arena<_LinkReceiver>();
          receiver.ref
            ..structSize = sizeOf<_LinkReceiver>()
            ..inboxRoot = _linkString(privateInboxRoot, _linkPathLimit, arena)
            ..authorize = allowed.nativeFunction
            ..launch = launchCallback?.nativeFunction ?? nullptr
            ..onReceived = receivedCallback?.nativeFunction ?? nullptr
            ..flags = (acceptText ? 1 : 0) | (recoverableInbox ? 2 : 0);
          final status = serve(
            work.listenerId,
            acceptTimeoutMs,
            ioTimeoutMs,
            nullptr,
            revoked,
            receiver,
          );
          rethrowTrust();
          if (error != null) Error.throwWithStackTrace(error!, trace!);
          if (status == NativeCallStatus.noContent.index) return false;
          _textCheck(status);
          return true;
        });
      } finally {
        receivedCallback?.close();
        launchCallback?.close();
        allowed.close();
      }
    });
  }

  bool serveAppleRoutedSyncOnce(
    NativeRoutedSyncReceiveWork work, {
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
    if (!supportsAppleRoutedSync)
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
    final serve = _library
        .lookupFunction<_AppleRoutedServeC, _AppleRoutedServeDart>(
          'gs_batch_listener_serve_routed_sync_apple_once',
        );
    return _withWindowsBatchHost(null, null, knownRevoked, (
      arena,
      revoked,
      rethrowTrust,
    ) {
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
          if (status == NativeCallStatus.noContent.index) return false;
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

  bool serveAppleBatchAttachmentOnce(
    NativeBatchAttachmentServiceWork work, {
    required int acceptTimeoutMs,
    required int ioTimeoutMs,
    required NativeKnownRevoked knownRevoked,
    required NativeBatchAttachmentAuthorize authorize,
  }) {
    if (!supportsAppleBatchAttachmentListener) {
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
        .lookupFunction<_AppleAttachmentServeC, _AppleAttachmentServeDart>(
          'gs_batch_listener_serve_attachment_apple_once',
        );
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
            work.storeId,
            nullptr,
            revoked,
            nullptr,
            scope,
          );
          rethrowTrust();
          rethrowAuthorization();
          if (status == NativeCallStatus.noContent.index) return false;
          _textCheck(status);
          return true;
        });
      });
    });
  }
}
