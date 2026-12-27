part of 'globalsend_runtime.dart';

/// The group catalog supplies discovery visibility only, never space approval.
/// Work runs on the original owner and does not open another identity or store.
Future<List<NativeLinkEndpoint>> readSdkSyncDirectoryAudience({
  required String library,
  required NativeCenterRefreshWork work,
  required String group,
  required String localDevice,
}) => Isolate.run(() {
  final sdk = GlobalSendNative.open(library);
  final peers = <NativeLinkEndpoint>[];
  var after = '';
  final seen = {after};
  do {
    final data = jsonDecode(
      utf8.decode(
        sdk.listDeviceCatalogForCenterWork(work, groupId: group, after: after),
      ),
    ) as Map<String, dynamic>;
    if (data['groupId'] != group) throw StateError('设备目录与当前分组不符');
    for (final row in data['installations'] as List) {
      if (row['deviceId'] != localDevice) {
        peers.add(
          NativeLinkEndpoint(
            deviceId: row['deviceId'] as String,
            applicationId: row['applicationId'] as String,
            installationId: row['installationId'] as String,
          ),
        );
      }
    }
    final next = data['nextAfter'] as String?;
    if (next == null) break;
    if (!seen.add(next)) throw StateError('设备目录分页未推进');
    after = next;
  } while (true);
  return peers;
});

Future<int?> publishSdkSyncDirectory({
  required String library,
  required NativeCenterRefreshWork work,
  required String group,
  required String address,
  required int port,
  required List<String> audience,
}) => Isolate.run(
  () => GlobalSendNative.open(library).updateSyncDirectoryForCenterWork(
    work,
    groupId: group,
    address: address,
    port: port,
    audience: audience,
  ),
);

/// Declare or clear a short syncBatch receiver pause on the original owner.
/// With no explicit audience, the center uses its last effective audience.
/// Zero means no visible pause lease, never evidence that a service is online.
/// Re-publishing the listener also clears its pause declaration.
Future<int> setSdkSyncServicePaused({
  required String library,
  required NativeCenterRefreshWork work,
  required String group,
  required bool paused,
  List<String> audience = const [],
}) => Isolate.run(
  () => GlobalSendNative.open(library).setSyncServicePausedForCenterWork(
    work,
    groupId: group,
    paused: paused,
    audience: audience,
  ),
);

Future<Uint8List> _querySyncDirectory(
  String library,
  NativeCenterRefreshWork work,
  String group,
  String after,
) => Isolate.run(
  () => GlobalSendNative.open(library).listDirectoryForCenterWork(
    work,
    groupId: group,
    service: 'syncBatch',
    after: after,
  ),
);

/// Reverify a worker's signed page on this same owner. A directory outage can
/// use existing verified LAN hints; an identity/TLS failure is not downgraded.
Future<NativeDirectoryPage?> readSdkSyncDirectoryPage({
  required NativeCenterClient center,
  required String library,
  required String group,
  required NativeKnownRevoked knownRevoked,
  String after = '',
  String? installationId,
}) async {
  if (center.state().hasSession) {
    try {
      var cursor = after;
      final seen = {cursor};
      do {
        final raw = await _querySyncDirectory(
          library,
          center.createRefreshWork(),
          group,
          cursor,
        );
        final page = center.restoreDirectoryHints(
          raw,
          groupId: group,
          service: 'syncBatch',
          after: cursor,
        );
        var retained = false;
        String? next;
        try {
          final data =
              jsonDecode(utf8.decode(page.copyJson())) as Map<String, dynamic>;
          final installations = [
            for (final device in data['devices'] as List)
              ...device['installations'] as List,
          ];
          if (installationId == null && installations.isNotEmpty ||
              installationId != null &&
                  installations.any(
                    (row) => row['installationId'] == installationId,
                  )) {
            retained = true;
            return page;
          }
          next = data['nextAfter'] as String?;
        } finally {
          if (!retained) page.close();
        }
        if (next == null) break;
        if (!seen.add(next)) throw StateError('设备目录分页未推进');
        cursor = next;
      } while (true);
    } on NativeCenterException catch (error) {
      final unavailable =
          error.callStatus == NativeCallStatus.networkError ||
          error.callStatus == NativeCallStatus.deadlineExceeded ||
          error.httpStatus == 429 ||
          (error.httpStatus >= 500 && error.httpStatus <= 599);
      if (!unavailable) {
        rethrow;
      }
    }
  }
  return center.openDiscoveredDirectoryPage(
    groupId: group,
    service: 'syncBatch',
    after: after,
    installationId: installationId,
    knownRevoked: knownRevoked,
  );
}

/// Refreshes only active grants when the host already wakes.
/// Known-revoked callbacks keep reading the same native cache offline.
final class SdkPeerStatus {
  final _clock = Stopwatch()..start();
  int _dueMs = 0;
  NativeCenterClient? _owner;
  String? _group;
  Set<({String device, String application, String installation})> _last = {};

  Future<void> refreshIfDue({
    required NativeCenterClient center,
    required String library,
    required String group,
    required Iterable<NativeLinkEndpoint> approved,
  }) async {
    final peers = {
      for (final peer in approved)
        (
          device: peer.deviceId,
          application: peer.applicationId,
          installation: peer.installationId,
        ),
    };
    if (peers.isEmpty) {
      _last = peers;
      return;
    }
    final now = _clock.elapsedMilliseconds;
    if (identical(center, _owner) &&
        group == _group &&
        now < _dueMs &&
        _last.length == peers.length &&
        _last.containsAll(peers)) {
      return;
    }
    if (!center.state().hasSession) return;
    await _refreshPeers(
      library,
      center.createRefreshWork(),
      group,
      peers.toList(),
    );
    _owner = center;
    _group = group;
    _last = peers;
    _dueMs =
        _clock.elapsedMilliseconds + const Duration(minutes: 1).inMilliseconds;
  }
}

Future<List<NativeLinkEndpoint>> activeSdkWritePeers(
  FutureOr<NativeBatchWriteGrantPage> Function(NativeLinkEndpoint? after) read,
) async {
  final now = DateTime.now().millisecondsSinceEpoch;
  final active = <NativeLinkEndpoint>[];
  final cursors = <(String, String, String)>{};
  NativeLinkEndpoint? after;
  do {
    final page = await read(after);
    for (final grant in page.grants) {
      if (grant.state.isActiveAt(now)) {
        active.add(grant.sender);
      }
    }
    after = page.nextAfter;
    if (after != null &&
        !cursors.add((
          after.deviceId,
          after.applicationId,
          after.installationId,
        ))) {
      throw StateError('授权分页未推进');
    }
  } while (after != null);
  return active;
}

Future<void> _refreshPeers(
  String library,
  NativeCenterRefreshWork work,
  String group,
  List<({String device, String application, String installation})> peers,
) => Isolate.run(() {
  final sdk = GlobalSendNative.open(library);
  if (!sdk.supportsPeerCatalog) return;
  const pageSize = 32;
  for (var start = 0; start < peers.length; start += pageSize) {
    final request = jsonEncode({
      'groupId': group,
      'peers': [
        for (final peer in peers.skip(start).take(pageSize))
          {
            'deviceId': peer.device,
            'applicationId': peer.application,
            'installationId': peer.installation,
          },
      ],
    });
    sdk.refreshPeerStatusForCenterWork(
      work,
      Uint8List.fromList(utf8.encode(request)),
    );
  }
});

/// Refresh the existing installation without putting HTTPS on the UI isolate.
Future<bool> refreshRuntimeCredential({
  required NativeCenterClient center,
  required String library,
  required String installation,
  required String application,
  bool onlyIfDue = true,
}) => _refreshCredential(
  library,
  application,
  installation,
  center.createRefreshWork(),
  onlyIfDue,
);

Future<bool> _refreshCredential(
  String library,
  String application,
  String installation,
  NativeCenterRefreshWork work,
  bool onlyIfDue,
) => Isolate.run(() {
  final sdk = GlobalSendNative.open(library);
  final key = sdk.openKeyStoreIdentity(
    applicationId: application,
    installationId: installation,
  );
  try {
    return sdk.refreshSignedForCenterWork(
      work,
      signer: key.sign,
      onlyIfDue: onlyIfDue,
    );
  } finally {
    key.close();
  }
});

/// The core owns the renewal window, credential persistence and revocation.
/// The runtime keeps one worker and retries transient network outages.
base class RuntimeMembership {
  RuntimeMembership({
    required this.center,
    required this.library,
    required this.installation,
    required this.group,
    required this.checkActive,
    required this.report,
    required this.onCredentialLost,
    this.onSessionRenewed,
    this.refreshPeerGrants,
    required this.application,
    this.requireSession = false,
  });

  final NativeCenterClient center;
  final String library, installation, group, application;
  final bool requireSession;
  final void Function() checkActive;
  final void Function(Object, StackTrace) report;
  final void Function() onCredentialLost;
  final void Function()? onSessionRenewed;
  final Future<bool> Function()? refreshPeerGrants;
  Timer? _timer;
  Future<void>? _running;
  bool _checkAgain = false;
  bool _closed = false;

  void check() {
    if (_closed) return;
    if (_running != null) {
      _checkAgain = true;
      return;
    }
    _timer?.cancel();
    _running = _check().whenComplete(() {
      _running = null;
      if (_checkAgain) {
        _checkAgain = false;
        check();
      }
    });
  }

  Future<void> _check() async {
    var delay = const Duration(hours: 1);
    try {
      checkActive();
      var state = center.state();
      final missingSession = requireSession && !state.hasSession;
      if (missingSession ||
          !state.hasCredential ||
          state.credentialExpiresAtMs <=
              DateTime.now()
                  .add(const Duration(hours: 24))
                  .millisecondsSinceEpoch) {
        final renewed = await refreshRuntimeCredential(
          center: center,
          library: library,
          installation: installation,
          application: application,
          onlyIfDue: !missingSession,
        );
        if (_closed) return;
        if (renewed && !_stillInGroup()) {
          onCredentialLost();
          return;
        }
        if (renewed) {
          state = center.state();
          onSessionRenewed?.call();
        }
      }
      final validFor =
          state.credentialExpiresAtMs - DateTime.now().millisecondsSinceEpoch;
      if (validFor > 0 && validFor < delay.inMilliseconds) {
        delay = Duration(milliseconds: validFor);
      }
      if (requireSession && delay > const Duration(minutes: 1)) {
        // Most checks only inspect in-memory expiry, not the network.
        delay = const Duration(minutes: 1);
      }
      if (state.hasSession && !_closed && refreshPeerGrants != null) {
        try {
          if (await refreshPeerGrants!() &&
              delay > const Duration(minutes: 1)) {
            delay = const Duration(minutes: 1);
          }
        } catch (error, stack) {
          if (!_closed &&
              (error is! NativeCenterException ||
                  error.callStatus != NativeCallStatus.busy)) {
            report(error, stack);
          }
          if (delay > const Duration(minutes: 1)) {
            delay = const Duration(minutes: 1);
          }
        }
      }
    } catch (error, stack) {
      if (_closed) return;
      if (error is NativeCenterException &&
          error.callStatus == NativeCallStatus.busy) {
        delay = const Duration(seconds: 2);
      } else {
        delay = const Duration(minutes: 5);
        report(error, stack);
      }
      try {
        if (!_stillInGroup()) {
          onCredentialLost();
          return;
        }
      } on NativeCenterException catch (stateError) {
        if (stateError.callStatus != NativeCallStatus.busy) {
          report(stateError, stack);
        }
      }
    }
    if (!_closed) _timer = Timer(delay, check);
  }

  bool _stillInGroup() {
    final state = center.state();
    if (!state.hasCredential) return false;
    for (var index = 0; index < state.groupCount; index++) {
      final raw = center.copy(NativeCenterField.groupId, groupIndex: index);
      if (raw != null && utf8.decode(raw) == group) return true;
    }
    return false;
  }

  Future<void> close() async {
    _closed = true;
    _timer?.cancel();
    await _running;
  }
}
