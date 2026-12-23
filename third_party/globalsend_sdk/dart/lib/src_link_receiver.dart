part of 'globalsend_native.dart';

enum NativeLinkLaunch { accepted, failed, indeterminate }

typedef NativeLinkAuthorize = bool Function(
  NativeLinkEndpoint source,
  NativeLinkKind kind,
  NativeLinkEndpoint localTarget,
);
typedef NativeLinkLaunchUrl = NativeLinkLaunch Function(String url);
typedef NativeLinkReceived = void Function(
  NativeLinkEndpoint source,
  String requestId,
  NativeLinkKind kind,
  String content,
);
typedef NativeWindowsLinkWork = ({
  int centerId,
  int listenerId,
  String groupId,
});
typedef NativeLinkActionAudience = ({
  String installationId,
  List<NativeLinkKind> capabilities,
});

typedef _AuthorizeLinkC = Int32 Function(
  Pointer<Void>,
  Pointer<_LinkEndpoint>,
  Int32,
  Pointer<_LinkEndpoint>,
);
typedef _LaunchLinkC = Int32 Function(Pointer<Void>, _IdentityView);
typedef _ObserveLinkC = Void Function(
  Pointer<Void>,
  Pointer<_LinkEndpoint>,
  _IdentityView,
  Int32,
  _IdentityView,
  Int32,
);

final class _LinkReceiver extends Struct {
  @UintPtr()
  external int structSize;
  external _IdentityView inboxRoot;
  external Pointer<Void> context;
  external Pointer<NativeFunction<_AuthorizeLinkC>> authorize;
  external Pointer<NativeFunction<_LaunchLinkC>> launch;
  external Pointer<NativeFunction<_ObserveLinkC>> onReceived;
  @Uint32()
  external int flags;
}

typedef _ServeLinkC = Int32 Function(
  Uint64,
  Uint32,
  Uint32,
  Uint64,
  _IdentityView,
  Pointer<Void>,
  Pointer<NativeFunction<_KnownRevokedC>>,
  Pointer<_LinkReceiver>,
);
typedef _ServeLinkDart = int Function(
  int,
  int,
  int,
  int,
  _IdentityView,
  Pointer<Void>,
  Pointer<NativeFunction<_KnownRevokedC>>,
  Pointer<_LinkReceiver>,
);

extension NativeWindowsLinkListenerWork on NativeWindowsBatchListener {
  /// Reserve a listener for link traffic only. Keep both original owners open
  /// until the background worker has returned.
  NativeWindowsLinkWork createLinkWork({
    required NativeCenterClient center,
    required String groupId,
  }) {
    center._requireLive();
    if (_closed || center._api.core._library != _core._library) {
      throw StateError('Listener and center must be open on the same SDK');
    }
    if (!_core.supportsWindowsLinkListener) {
      throw const GlobalSendNativeException(4);
    }
    _identityEncoded(groupId, _identityMaxIdBytes);
    return (centerId: center._handle, listenerId: _handle, groupId: groupId);
  }
}

extension NativeWindowsLinkReceiver on GlobalSendNative {
  bool get supportsWindowsLinkListener =>
      abiVersion >> 16 == 1 &&
      abiVersion >= 0x0001002f &&
      supportsWindowsDirectoryLink &&
      supportsWindowsBatchListener &&
      _library.providesSymbol('gs_batch_listener_serve_link_windows_once');

  /// Publish the open-web service only to the specified devices in the bound
  /// group. With an empty audience, withdraw this entry. Run on a worker; this
  /// can perform HTTPS and never closes either original owner.
  int? updateWindowsOpenWebDirectory(
    NativeWindowsLinkWork work, {
    required String address,
    required int port,
    required List<String> audience,
  }) {
    if (!supportsWindowsLinkListener) throw const GlobalSendNativeException(4);
    _unsigned(work.centerId, 'centerId');
    final center = NativeCenterClient._(_CenterApi(this), work.centerId);
    if (audience.isEmpty) {
      center.withdrawDirectory(work.groupId);
      return null;
    }
    return center.publishDirectory(
      Uint8List.fromList(
        utf8.encode(
          jsonEncode({
            'groupId': work.groupId,
            'audience': audience,
            'addresses': [
              {'ip': address, 'port': port},
            ],
            'capabilities': ['openWeb'],
          }),
        ),
      ),
    );
  }

  /// Publish or withdraw the exact action audience using the original
  /// Windows listener's center owner. Run on a worker.
  int? updateWindowsScopedLinkDirectory(
    NativeWindowsLinkWork work, {
    required String address,
    required int port,
    required List<NativeLinkActionAudience> audience,
    bool text = false,
  }) {
    if (!supportsWindowsLinkListener) throw const GlobalSendNativeException(4);
    _unsigned(work.centerId, 'centerId');
    final center = NativeCenterClient._(_CenterApi(this), work.centerId);
    return center.updateScopedLinkDirectory(
      groupId: work.groupId,
      address: address,
      port: port,
      audience: audience,
      text: text,
    );
  }

  /// Run on a worker with a private inbox root. [authorize] always receives
  /// the verified source and exact local target, even for status queries.
  /// The launcher reports actual OS acceptance; an exception is indeterminate
  /// and never causes the SDK to open the same request again.
  /// [onReceived] signals durable text/link acceptance, including retries.
  /// [recoverableInbox] allows [openLinkInboxRecovery] to reread that inbox
  /// after restart without a sender retry. Use a dedicated private inbox.
  bool serveWindowsLinkWorkOnce(
    NativeWindowsLinkWork work, {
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
    if (!supportsWindowsLinkListener) throw const GlobalSendNativeException(4);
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
    final serve = _library.lookupFunction<_ServeLinkC, _ServeLinkDart>(
      'gs_batch_listener_serve_link_windows_once',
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
          error = failure;
          trace = stack;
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
              } catch (_) {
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
                error = failure;
                trace = stack;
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
            work.centerId,
            _linkString(work.groupId, _identityMaxIdBytes, arena),
            nullptr,
            revoked,
            receiver,
          );
          rethrowTrust();
          if (error != null) Error.throwWithStackTrace(error!, trace!);
          if (status == NativeCallStatus.deadlineExceeded.index) return false;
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
}

extension NativeScopedLinkDirectorySupport on GlobalSendNative {
  bool get supportsScopedLinkDirectory =>
      abiVersion >> 16 == 1 &&
      abiVersion >= 0x0001005f &&
      supportsCenterDirectory;
}

extension NativeScopedLinkDirectoryOwner on NativeCenterClient {
  /// Use after the center advertises sdkScopedLinkAudience. An empty audience
  /// withdraws only this service. Directory presence does not grant receive
  /// permission; the host's exact installation/action checks still apply.
  int? updateScopedLinkDirectory({
    required String groupId,
    required String address,
    required int port,
    required List<NativeLinkActionAudience> audience,
    bool text = false,
  }) {
    if (!_api.core.supportsScopedLinkDirectory) {
      throw const GlobalSendNativeException(4);
    }
    if (audience.isEmpty) {
      withdrawDirectory(groupId, service: text ? 'textMessage' : null);
      return null;
    }
    return publishDirectory(
      Uint8List.fromList(
        utf8.encode(
          jsonEncode({
            'groupId': groupId,
            if (text) 'service': 'textMessage',
            'addresses': [
              {'ip': address, 'port': port},
            ],
            'audience': const <String>[],
            'capabilities': {
              for (final row in audience)
                for (final capability in row.capabilities) capability.name,
            }.toList(growable: false),
            'actionAudience': [
              for (final row in audience)
                {
                  'installationId': row.installationId,
                  'capabilities': [
                    for (final capability in row.capabilities) capability.name,
                  ],
                },
            ],
          }),
        ),
      ),
    );
  }
}

extension NativeScopedLinkDirectoryExecutor on GlobalSendNative {
  /// Publishes while borrowing the host's live center; the owner must outlive
  /// the call. No second center session or state directory is opened.
  int? updateScopedLinkDirectoryForCenterWork(
    NativeCenterRefreshWork work, {
    required String groupId,
    required String address,
    required int port,
    required List<NativeLinkActionAudience> audience,
    bool text = false,
  }) => NativeCenterClient._(_CenterApi(this), work._centerId)
      .updateScopedLinkDirectory(
        groupId: groupId,
        address: address,
        port: port,
        audience: audience,
        text: text,
      );
}

NativeLinkEndpoint _copyEndpoint(Pointer<_LinkEndpoint> endpoint) {
  if (endpoint == nullptr) throw StateError('Missing verified endpoint');
  return NativeLinkEndpoint(
    deviceId: _copyLinkId(endpoint.ref.deviceId),
    applicationId: _copyLinkId(endpoint.ref.applicationId),
    installationId: _copyLinkId(endpoint.ref.installationId),
  );
}
