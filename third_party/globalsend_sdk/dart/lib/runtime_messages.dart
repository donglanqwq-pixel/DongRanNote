part of 'globalsend_link_runtime.dart';

/// One explicit installation, one private outbox for the active identity
/// and group. Use the owning background worker, never a UI isolate.
final class RuntimeMessages {
  RuntimeMessages({
    required this.core,
    required this.source,
    required this.groupId,
    required this.privateOutboxRoot,
    required this.requireCurrent,
    required this.center,
    this.connectTimeoutMs = 5000,
    this.ioTimeoutMs = 5000,
  }) {
    if (groupId.isEmpty ||
        privateOutboxRoot.isEmpty ||
        connectTimeoutMs < 1 ||
        ioTimeoutMs < 1 ||
        connectTimeoutMs > 0xffffffff ||
        ioTimeoutMs > 0xffffffff) {
      throw ArgumentError('Invalid outbox scope or time budget');
    }
  }
  final GlobalSendNative core;
  final NativeLinkEndpoint source;
  final String groupId, privateOutboxRoot;
  final int connectTimeoutMs, ioTimeoutMs;
  final void Function() requireCurrent;
  final NativeCenterClient Function() center;

  NativeLinkProgress? progress(String requestId) {
    requireCurrent();
    return core.linkProgress(
      privateOutboxRoot: privateOutboxRoot,
      source: source,
      requestId: requestId,
    );
  }

  /// Keep the original intent for a cold restart. A repeated operation
  /// validates the full request in the core, then can only QUERY. Ordinary
  /// links and plain text never use the openWeb capability.
  RuntimeMessageTask admit(NativeLinkEndpoint to, NativeLinkRequest request) {
    final prior = progress(request.requestId);
    core.submitLink(
      privateOutboxRoot: privateOutboxRoot,
      source: source,
      target: to,
      request: request,
    );
    return RuntimeMessageTask._(this, to, request, prior != null);
  }

  NativeLinkReceipt send(NativeLinkEndpoint to, NativeLinkRequest request) =>
      admit(to, request).attempt();
}

/// No receipt is inferred from an attempted exchange, directory presence or
/// completion of a host callback. Native link progress remains authoritative.
final class RuntimeMessageTask {
  RuntimeMessageTask._(this._sender, this.to, this.request, this._query);
  final RuntimeMessages _sender;
  final NativeLinkEndpoint to;
  final NativeLinkRequest request;
  bool _query;

  NativeLinkProgress? get progress => _sender.progress(request.requestId);
  NativeLinkOperation get nextOperation =>
      _query ? NativeLinkOperation.query : NativeLinkOperation.deliver;
  String get service =>
      request.kind == NativeLinkKind.receiveText ? 'textMessage' : '';

  /// Windows / Apple. For a verified local discovery page use [attemptOn].
  /// Absence from a catalog is not an offline receipt or a new destination.
  NativeLinkReceipt attempt() {
    _sender.requireCurrent();
    final owner = _sender.center();
    final seen = <String>{};
    String? after;
    while (true) {
      final page = owner.openDirectoryPage(
        _sender.groupId,
        service: service.isEmpty ? null : service,
        after: after,
      );
      try {
        final data = jsonDecode(utf8.decode(page.copyJson())) as Map;
        for (final device in data['devices'] as List) {
          if (device['deviceId'] != to.deviceId) continue;
          for (final installation in device['installations'] as List) {
            if (installation['installationId'] == to.installationId &&
                installation['applicationId'] == to.applicationId) {
              return _attemptOn(owner, page);
            }
          }
        }
        after = data['nextAfter'] as String?;
        if (after == null) throw const GlobalSendNativeException(13);
        if (after.isEmpty || !seen.add(after)) {
          throw const GlobalSendNativeException(18);
        }
      } finally {
        page.close();
      }
    }
  }

  /// Borrows the page; the caller must release it. Only original native
  /// verified pages are accepted, never caller-supplied addresses.
  NativeLinkReceipt attemptOn(NativeDirectoryPage page) {
    _sender.requireCurrent();
    return _attemptOn(_sender.center(), page);
  }

  NativeLinkReceipt _attemptOn(
    NativeCenterClient owner,
    NativeDirectoryPage page,
  ) {
    _sender.requireCurrent();
    if (!page.hasScope(owner, _sender.groupId, service)) {
      throw const GlobalSendNativeException(14);
    }
    final apple = _sender.core.supportsAppleDirectoryLink;
    if (!apple && !_sender.core.supportsWindowsDirectoryLink) {
      throw const GlobalSendNativeException(4);
    }
    final operation = nextOperation;
    _query = true;
    final send = apple ? page.sendListedAppleLink : page.sendListedLink;
    return send(
      installationId: to.installationId,
      privateOutboxRoot: _sender.privateOutboxRoot,
      requestId: request.requestId,
      operation: operation,
      connectTimeoutMs: _sender.connectTimeoutMs,
      ioTimeoutMs: _sender.ioTimeoutMs,
      knownRevoked: (peer) => owner.peerDenied(
        _sender.groupId,
        peer.deviceId,
        peer.applicationId,
        peer.installationId,
      ),
    );
  }
}
