part of 'globalsend_native.dart';

enum NativeLinkOperation { receive, execute, query, deliver }

/// Synchronous revocation check for a verified membership claim.
/// Return true to deny a revoked member. Never reenter SDK operations here.
typedef NativeKnownRevoked = bool Function(NativeLinkEndpoint member);

typedef _KnownRevokedC = Int32 Function(Pointer<Void>, Pointer<_LinkEndpoint>);

T _withLinkRevocation<T>(
  NativeCenterClient center,
  NativeKnownRevoked knownRevoked,
  T Function(Pointer<NativeFunction<_KnownRevokedC>>, void Function(int)) work,
) {
  Object? failure;
  StackTrace? failureStack;
  final callback = NativeCallable<_KnownRevokedC>.isolateLocal((
    Pointer<Void> _,
    Pointer<_LinkEndpoint> endpoint,
  ) {
    if (failure != null || endpoint == nullptr) return 1;
    try {
      final member = endpoint.ref;
      return knownRevoked(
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
  center._sendingListedLink = true;
  try {
    return work(callback.nativeFunction, (status) {
      if (failure != null) Error.throwWithStackTrace(failure!, failureStack!);
      _textCheck(status);
    });
  } finally {
    center._sendingListedLink = false;
    callback.close();
  }
}

typedef _SendListedC = Int32 Function(
  Uint64,
  Uint64,
  _IdentityView,
  _IdentityView,
  _IdentityView,
  Int32,
  Uint32,
  Uint32,
  Pointer<Void>,
  Pointer<NativeFunction<_KnownRevokedC>>,
  Pointer<Int32>,
);
typedef _SendListedDart = int Function(
  int,
  int,
  _IdentityView,
  _IdentityView,
  _IdentityView,
  int,
  int,
  int,
  Pointer<Void>,
  Pointer<NativeFunction<_KnownRevokedC>>,
  Pointer<Int32>,
);

extension GlobalSendWindowsDirectoryLink on GlobalSendNative {
  bool get supportsWindowsDirectoryLink =>
      abiVersion >= 0x00010009 &&
      supportsCenterDirectory &&
      supportsWindowsLinkActions &&
      (featureBits & 2048) != 0;

  bool get supportsWindowsDirectoryDeviceLink =>
      abiVersion >= 0x00010052 && supportsWindowsDirectoryLink;
}

enum NativeDeviceLinkState { waiting, pinned, reselect, finished }

final class NativeDeviceLinkProgress {
  const NativeDeviceLinkProgress._(this.state, this.receipt, this.attempt);
  final NativeDeviceLinkState state;
  final NativeLinkReceipt? receipt;
  final int attempt;
}

/// An installation from a verified directory page. Supply activity/priority
/// only from trusted host observations, not arbitrary values in announcements.
final class NativeListedDeviceLinkCandidate {
  const NativeListedDeviceLinkCandidate({
    required this.page,
    required this.installationId,
    required this.live,
    required this.authorized,
    this.verifiedGlobalSend = false,
    this.foregroundActionOrdinal = 0,
  });

  final NativeDirectoryPage page;
  final String installationId;
  final bool live, authorized, verifiedGlobalSend;
  final int foregroundActionOrdinal;
}

final class _ListedDeviceLinkCandidate extends Struct {
  @UintPtr()
  external int structSize;
  @Uint64()
  external int page;
  external _IdentityView installationId;
  @Uint64()
  external int foregroundActionOrdinal;
  @Uint32()
  external int flags;
}

final class _DeviceLinkProgress extends Struct {
  @UintPtr()
  external int structSize;
  @Int32()
  external int state;
  @Int32()
  external int receipt;
  @Uint32()
  external int attempt;
}

typedef _DriveDeviceLinkC = Int32 Function(
  Uint64,
  _IdentityView,
  _IdentityView,
  _IdentityView,
  _IdentityView,
  Pointer<_LinkRequest>,
  Pointer<_ListedDeviceLinkCandidate>,
  UintPtr,
  Uint32,
  Uint32,
  Pointer<Void>,
  Pointer<NativeFunction<_KnownRevokedC>>,
  Pointer<_DeviceLinkProgress>,
);
typedef _DriveDeviceLinkDart = int Function(
  int,
  _IdentityView,
  _IdentityView,
  _IdentityView,
  _IdentityView,
  Pointer<_LinkRequest>,
  Pointer<_ListedDeviceLinkCandidate>,
  int,
  int,
  int,
  Pointer<Void>,
  Pointer<NativeFunction<_KnownRevokedC>>,
  Pointer<_DeviceLinkProgress>,
);

extension NativeCenterDeviceLinks on NativeCenterClient {
  /// Windows. Drives one bounded attempt on a background isolate using only
  /// already-owned pages. Reuse the original request and outbox on retry.
  NativeDeviceLinkProgress driveListedDeviceLink({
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
    apple: false,
  );

  NativeDeviceLinkProgress _driveListedDeviceLink({
    required String groupId,
    required String targetDeviceId,
    String? applicationId,
    required String privateOutboxRoot,
    required NativeLinkRequest request,
    required List<NativeListedDeviceLinkCandidate> candidates,
    required int connectTimeoutMs,
    required int ioTimeoutMs,
    required NativeKnownRevoked knownRevoked,
    required bool apple,
  }) {
    _requireLive();
    final core = _api.core;
    if (!(apple
        ? core.supportsAppleDirectoryDeviceLink
        : core.supportsWindowsDirectoryDeviceLink)) {
      throw const GlobalSendNativeException(4);
    }
    if (candidates.length > 64 ||
        connectTimeoutMs < 1 ||
        connectTimeoutMs > 0xffffffff ||
        ioTimeoutMs < 1 ||
        ioTimeoutMs > 0xffffffff) {
      throw const GlobalSendNativeException(1);
    }
    final service = request.kind == NativeLinkKind.receiveText
        ? 'textMessage'
        : '';
    for (final candidate in candidates) {
      if (!candidate.page.hasScope(this, groupId, service) ||
          candidate.foregroundActionOrdinal < 0) {
        throw ArgumentError(
          'Candidate belongs to another directory scope or has invalid activity',
        );
      }
    }
    final drive = core._library
        .lookupFunction<_DriveDeviceLinkC, _DriveDeviceLinkDart>(
          apple
              ? 'gs_center_drive_listed_device_link_apple'
              : 'gs_center_drive_listed_device_link_windows',
        );
    return _withLinkRevocation(this, knownRevoked, (callback, finish) {
      return using((arena) {
        final rows = candidates.isEmpty
            ? nullptr.cast<_ListedDeviceLinkCandidate>()
            : arena<_ListedDeviceLinkCandidate>(candidates.length);
        for (var index = 0; index < candidates.length; index++) {
          final candidate = candidates[index];
          rows[index]
            ..structSize = sizeOf<_ListedDeviceLinkCandidate>()
            ..page = candidate.page._handle
            ..installationId = _linkString(
              candidate.installationId,
              _identityMaxIdBytes,
              arena,
            )
            ..foregroundActionOrdinal = candidate.foregroundActionOrdinal
            ..flags =
                (candidate.live ? 1 : 0) |
                (candidate.authorized ? 4 : 0) |
                (candidate.verifiedGlobalSend ? 8 : 0);
        }
        final output = arena<_DeviceLinkProgress>();
        output.ref.structSize = sizeOf<_DeviceLinkProgress>();
        finish(
          drive(
            _handle,
            _linkString(groupId, _identityMaxIdBytes, arena),
            _linkString(targetDeviceId, _identityMaxIdBytes, arena),
            applicationId == null
                ? _identityBytes(Uint8List(0), arena)
                : _linkString(applicationId, _identityMaxIdBytes, arena),
            _linkString(privateOutboxRoot, _linkPathLimit, arena),
            _linkRequest(request, arena),
            rows,
            candidates.length,
            connectTimeoutMs,
            ioTimeoutMs,
            nullptr,
            callback,
            output,
          ),
        );
        final result = output.ref;
        if (result.state < 0 ||
            result.state >= NativeDeviceLinkState.values.length) {
          throw StateError('Invalid native device link state');
        }
        return NativeDeviceLinkProgress._(
          NativeDeviceLinkState.values[result.state],
          result.receipt == 0 ? null : _linkReceipt(result.receipt),
          result.attempt,
        );
      });
    });
  }
}

/// A verified immutable snapshot owned by this isolate and its center client.
/// Close explicitly, even if the center has already closed.
final class NativeDirectoryPage {
  NativeDirectoryPage._(this._center, this._handle, this.groupId, this.service);

  final NativeCenterClient _center;
  final int _handle;
  final String groupId, service;
  bool _closed = false;
  bool get isClosed => _closed;
  _CenterDirectoryApi get _directory => _center._api.directory;

  bool hasScope(NativeCenterClient owner, String group, String capability) =>
      !_closed &&
      identical(owner, _center) &&
      groupId == group &&
      service == capability;

  void _requireLive() {
    if (_closed) throw StateError('Directory page is closed');
    _center._requireLive();
  }

  /// Copies the original verified UTF-8 JSON without contacting the center.
  Uint8List copyJson() {
    _requireLive();
    return using((arena) {
      final required = arena<UintPtr>();
      final status = _directory.copy(_handle, nullptr, 0, required);
      if (status != NativeCallStatus.bufferTooSmall.index) {
        _textCheck(status);
        return Uint8List(0);
      }
      final length = required.value;
      final buffer = arena<Uint8>(length);
      _textCheck(_directory.copy(_handle, buffer, length, required));
      return Uint8List.fromList(buffer.asTypedList(required.value));
    });
  }

  /// Sends the original queued request to an installation on this page.
  /// Run on the host's background isolate. On uncertainty query the same ID.
  NativeLinkReceipt sendListedLink({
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
    apple: false,
  );

  NativeLinkReceipt _sendListedLink({
    required String installationId,
    required String privateOutboxRoot,
    required String requestId,
    required NativeLinkOperation operation,
    required int connectTimeoutMs,
    required int ioTimeoutMs,
    required NativeKnownRevoked knownRevoked,
    required bool apple,
  }) {
    _requireLive();
    final core = _center._api.core;
    if (!(apple
        ? core.supportsAppleDirectoryLink
        : core.supportsWindowsDirectoryLink)) {
      throw const GlobalSendNativeException(4);
    }
    if (connectTimeoutMs < 1 ||
        connectTimeoutMs > 0xffffffff ||
        ioTimeoutMs < 1 ||
        ioTimeoutMs > 0xffffffff) {
      throw const GlobalSendNativeException(1);
    }
    final send = core._library.lookupFunction<_SendListedC, _SendListedDart>(
      apple
          ? 'gs_center_send_listed_link_apple'
          : 'gs_center_send_listed_link_windows',
    );
    return _withLinkRevocation(_center, knownRevoked, (callback, finish) {
      return using((arena) {
        final output = arena<Int32>();
        final status = send(
          _center._handle,
          _handle,
          _linkString(installationId, _identityMaxIdBytes, arena),
          _linkString(privateOutboxRoot, _linkPathLimit, arena),
          _linkString(requestId, _identityMaxIdBytes, arena),
          operation.index + 1,
          connectTimeoutMs,
          ioTimeoutMs,
          nullptr,
          callback,
          output,
        );
        finish(status);
        return _linkReceipt(output.value);
      });
    });
  }

  void close() {
    if (_closed) return;
    if (_center._sendingListedLink)
      throw StateError('Listed link send is active');
    _textCheck(_directory.release(_handle));
    _closed = true;
  }
}

String _copyLinkId(_IdentityView view) {
  if (view.data == nullptr ||
      view.length < 1 ||
      view.length > _identityMaxIdBytes) {
    throw StateError('Invalid native link endpoint ID');
  }
  return utf8.decode(view.data.asTypedList(view.length));
}
