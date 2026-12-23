part of 'globalsend_native.dart';

enum NativeLinkKind { receiveLink, openWeb, receiveText }

enum NativeLinkReceipt {
  notFound,
  received,
  executingUnknown,
  launchAccepted,
  failed,
  expired,
  conflict,
  denied,
}

final class NativeLinkEndpoint {
  const NativeLinkEndpoint({
    required this.deviceId,
    required this.applicationId,
    required this.installationId,
  });

  final String deviceId, applicationId, installationId;
}

final class NativeLinkRequest {
  const NativeLinkRequest({
    required this.requestId,
    required this.url,
    required this.kind,
    required this.issuedAtMs,
    required this.expiresAtMs,
  });

  final String requestId, url;
  final NativeLinkKind kind;
  final int issuedAtMs, expiresAtMs;
}

final class NativeLinkProgress {
  const NativeLinkProgress._(this.targetReceived, this.execution, this.refusal);

  final bool targetReceived;
  final NativeLinkReceipt? execution, refusal;
}

final class _LinkEndpoint extends Struct {
  external _IdentityView deviceId, applicationId, installationId;
}

final class _LinkRequest extends Struct {
  @UintPtr()
  external int structSize;
  external _IdentityView requestId, url;
  @Int32()
  external int kind;
  @Int64()
  external int issuedAtMs;
  @Int64()
  external int expiresAtMs;
}

final class _LinkProgress extends Struct {
  @UintPtr()
  external int structSize;
  @Int32()
  external int targetReceived;
  @Int32()
  external int execution;
  @Int32()
  external int refusal;
}

typedef _LinkSubmitC = Int32 Function(
  _IdentityView,
  Pointer<_LinkEndpoint>,
  Pointer<_LinkEndpoint>,
  Pointer<_LinkRequest>,
);
typedef _LinkSubmitDart = int Function(
  _IdentityView,
  Pointer<_LinkEndpoint>,
  Pointer<_LinkEndpoint>,
  Pointer<_LinkRequest>,
);
typedef _LinkProgressC = Int32 Function(
  _IdentityView,
  Pointer<_LinkEndpoint>,
  _IdentityView,
  Pointer<_LinkProgress>,
);
typedef _LinkProgressDart = int Function(
  _IdentityView,
  Pointer<_LinkEndpoint>,
  _IdentityView,
  Pointer<_LinkProgress>,
);
typedef _LinkReceivedUrlC = Int32 Function(
  _IdentityView,
  Pointer<_LinkEndpoint>,
  Pointer<_LinkEndpoint>,
  _IdentityView,
  Pointer<Uint8>,
  UintPtr,
  Pointer<UintPtr>,
);
typedef _LinkReceivedUrlDart = int Function(
  _IdentityView,
  Pointer<_LinkEndpoint>,
  Pointer<_LinkEndpoint>,
  _IdentityView,
  Pointer<Uint8>,
  int,
  Pointer<UintPtr>,
);

const _linkUrlLimit = 4096;
const _linkTextLimit = 32768;
const _linkPathLimit = 4 * 32767;

_IdentityView _linkString(String value, int limit, Arena arena) =>
    _identityBytes(_identityEncoded(value, limit), arena);

Pointer<_LinkRequest> _linkRequest(NativeLinkRequest request, Arena arena) {
  final input = arena<_LinkRequest>();
  input.ref
    ..structSize = sizeOf<_LinkRequest>()
    ..requestId = _linkString(request.requestId, _identityMaxIdBytes, arena)
    ..url = _linkString(
      request.url,
      request.kind == NativeLinkKind.receiveText
          ? _linkTextLimit
          : _linkUrlLimit,
      arena,
    )
    ..kind = request.kind.index + 1
    ..issuedAtMs = request.issuedAtMs
    ..expiresAtMs = request.expiresAtMs;
  return input;
}

Pointer<_LinkEndpoint> _linkEndpoint(NativeLinkEndpoint endpoint, Arena arena) {
  final output = arena<_LinkEndpoint>();
  output.ref
    ..deviceId = _linkString(endpoint.deviceId, _identityMaxIdBytes, arena)
    ..applicationId = _linkString(
      endpoint.applicationId,
      _identityMaxIdBytes,
      arena,
    )
    ..installationId = _linkString(
      endpoint.installationId,
      _identityMaxIdBytes,
      arena,
    );
  return output;
}

NativeLinkReceipt _linkReceipt(int value) {
  if (value < 1 || value > NativeLinkReceipt.values.length) {
    throw StateError('Invalid native link receipt');
  }
  return NativeLinkReceipt.values[value - 1];
}

extension GlobalSendWindowsLinks on GlobalSendNative {
  bool get supportsWindowsLinkActions =>
      abiVersion >= 0x00010008 && (featureBits & 512) != 0;

  void _requireWindowsLinkActions() {
    if (!supportsWindowsLinkActions) {
      throw const GlobalSendNativeException(4);
    }
  }

  /// Persists local admission only. The caller owns the request ID and time window.
  void submitWindowsLink({
    required String privateOutboxRoot,
    required NativeLinkEndpoint source,
    required NativeLinkEndpoint target,
    required NativeLinkRequest request,
  }) {
    _requireWindowsLinkActions();
    _submitLink(
      'gs_link_submit_windows',
      privateOutboxRoot,
      source,
      target,
      request,
    );
  }

  /// Returns null when this Windows outbox has no such admission.
  NativeLinkProgress? windowsLinkProgress({
    required String privateOutboxRoot,
    required NativeLinkEndpoint source,
    required String requestId,
  }) {
    _requireWindowsLinkActions();
    return _linkProgress(
      'gs_link_progress_windows',
      privateOutboxRoot,
      source,
      requestId,
    );
  }

  /// Reads the original ordinary-link URL from this Windows inbox.
  String? readWindowsReceivedLinkUrl({
    required String privateInboxRoot,
    required NativeLinkEndpoint localTarget,
    required NativeLinkEndpoint source,
    required String requestId,
  }) {
    _requireWindowsLinkActions();
    return _readLinkUrl(
      'gs_link_received_url_windows',
      privateInboxRoot,
      localTarget,
      source,
      requestId,
    );
  }
}

extension GlobalSendLinkStorage on GlobalSendNative {
  /// Local outbox/inbox support; does not indicate network transport support.
  bool get supportsLinkStorage =>
      abiVersion >= 0x0001000f && (featureBits & 65536) != 0;
  bool get supportsTextDelivery =>
      abiVersion >= 0x0001004d && (featureBits & (1 << 59)) != 0;

  void _requireLinkStorage() {
    if (!supportsLinkStorage) {
      throw const GlobalSendNativeException(4);
    }
  }

  /// Persists local admission only. The caller owns the request ID and time window.
  void submitLink({
    required String privateOutboxRoot,
    required NativeLinkEndpoint source,
    required NativeLinkEndpoint target,
    required NativeLinkRequest request,
  }) {
    _requireLinkStorage();
    _submitLink('gs_link_submit', privateOutboxRoot, source, target, request);
  }

  /// Admits original plain text for a selected installation. Use the
  /// textMessage directory service for sending and querying its receipt.
  void submitText({
    required String privateOutboxRoot,
    required NativeLinkEndpoint source,
    required NativeLinkEndpoint target,
    required String requestId,
    required String text,
    required int issuedAtMs,
    required int expiresAtMs,
  }) => submitLink(
    privateOutboxRoot: privateOutboxRoot,
    source: source,
    target: target,
    request: NativeLinkRequest(
      requestId: requestId,
      url: text,
      kind: NativeLinkKind.receiveText,
      issuedAtMs: issuedAtMs,
      expiresAtMs: expiresAtMs,
    ),
  );

  /// Returns null when the request has not been admitted to this outbox.
  NativeLinkProgress? linkProgress({
    required String privateOutboxRoot,
    required NativeLinkEndpoint source,
    required String requestId,
  }) {
    _requireLinkStorage();
    return _linkProgress(
      'gs_link_get_progress',
      privateOutboxRoot,
      source,
      requestId,
    );
  }

  /// Reads the original ordinary-link URL; null means there is no such receipt.
  String? readReceivedLinkUrl({
    required String privateInboxRoot,
    required NativeLinkEndpoint localTarget,
    required NativeLinkEndpoint source,
    required String requestId,
  }) {
    _requireLinkStorage();
    return _readLinkUrl(
      'gs_link_received_url',
      privateInboxRoot,
      localTarget,
      source,
      requestId,
    );
  }

  /// Reads durable plain text only. A URL receipt is not returned as text.
  String? readReceivedText({
    required String privateInboxRoot,
    required NativeLinkEndpoint localTarget,
    required NativeLinkEndpoint source,
    required String requestId,
  }) {
    if (!supportsTextDelivery) throw const GlobalSendNativeException(4);
    return _readLinkUrl(
      'gs_link_received_text',
      privateInboxRoot,
      localTarget,
      source,
      requestId,
      maxBytes: _linkTextLimit,
    );
  }
}

extension _GlobalSendLinkStorageCalls on GlobalSendNative {
  void _submitLink(
    String symbol,
    String privateOutboxRoot,
    NativeLinkEndpoint source,
    NativeLinkEndpoint target,
    NativeLinkRequest request,
  ) {
    final plainText = request.kind == NativeLinkKind.receiveText;
    if (plainText && !supportsTextDelivery)
      throw const GlobalSendNativeException(4);
    final submit = _library.lookupFunction<_LinkSubmitC, _LinkSubmitDart>(
      symbol,
    );
    using((arena) {
      _textCheck(
        submit(
          _linkString(privateOutboxRoot, _linkPathLimit, arena),
          _linkEndpoint(source, arena),
          _linkEndpoint(target, arena),
          _linkRequest(request, arena),
        ),
      );
    });
  }

  NativeLinkProgress? _linkProgress(
    String symbol,
    String privateOutboxRoot,
    NativeLinkEndpoint source,
    String requestId,
  ) {
    final progress = _library.lookupFunction<_LinkProgressC, _LinkProgressDart>(
      symbol,
    );
    return using((arena) {
      final output = arena<_LinkProgress>();
      output.ref.structSize = sizeOf<_LinkProgress>();
      final status = progress(
        _linkString(privateOutboxRoot, _linkPathLimit, arena),
        _linkEndpoint(source, arena),
        _linkString(requestId, _identityMaxIdBytes, arena),
        output,
      );
      if (status == NativeCallStatus.noContent.index) return null;
      _textCheck(status);
      final result = output.ref;
      if (result.targetReceived != 0 && result.targetReceived != 1) {
        throw StateError('Invalid native link progress');
      }
      return NativeLinkProgress._(
        result.targetReceived == 1,
        result.execution == 0 ? null : _linkReceipt(result.execution),
        result.refusal == 0 ? null : _linkReceipt(result.refusal),
      );
    });
  }

  String? _readLinkUrl(
    String symbol,
    String privateInboxRoot,
    NativeLinkEndpoint localTarget,
    NativeLinkEndpoint source,
    String requestId, {
    int maxBytes = _linkUrlLimit,
  }) {
    final read = _library
        .lookupFunction<_LinkReceivedUrlC, _LinkReceivedUrlDart>(symbol);
    return using((arena) {
      final root = _linkString(privateInboxRoot, _linkPathLimit, arena);
      final target = _linkEndpoint(localTarget, arena);
      final sender = _linkEndpoint(source, arena);
      final id = _linkString(requestId, _identityMaxIdBytes, arena);
      final required = arena<UintPtr>();
      final status = read(root, target, sender, id, nullptr, 0, required);
      if (status == NativeCallStatus.noContent.index) return null;
      if (status != NativeCallStatus.bufferTooSmall.index) _textCheck(status);
      final length = required.value;
      if (length <= 0 || length > maxBytes) {
        throw StateError('Invalid native link content length');
      }
      final buffer = arena<Uint8>(length);
      final copied = read(root, target, sender, id, buffer, length, required);
      if (copied == NativeCallStatus.noContent.index) return null;
      _textCheck(copied);
      if (required.value != length) {
        throw StateError('Native link content length changed during read');
      }
      return utf8.decode(buffer.asTypedList(length));
    });
  }
}
