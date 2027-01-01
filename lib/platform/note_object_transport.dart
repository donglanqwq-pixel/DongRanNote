part of 'note_sync_runtime_windows.dart';

const _objectSpace = 'note-objects-v1';

class _ObjectRoute {
  _ObjectRoute(this.device, this.replica, this.round, this.page);
  final String device, replica;
  final int round;
  NativeDirectoryPage page;
}

/// Runs on the existing account isolate. The listener borrows its handles
/// only while serving, and is joined before any grants or rounds are retired.
class _ObjectTransport {
  _ObjectTransport(
    this.owner,
    this.reply,
    this.library,
    this.root,
    this.publishedIp,
  );
  final _Session owner;
  final SendPort reply;
  final String library;
  final Directory root;
  final String? publishedIp;
  final routes = <String, _ObjectRoute>{};
  NativeBatchStore? _store;
  NativeBatchStore get store => _store!;
  NativeCenterClient get center => owner.identity.center;
  NativeWindowsBatchListener? windows;
  NativeAppleBatchListener? apple;
  int port = 0;
  String? _listeningAddress;
  bool needsRebind = false;
  bool _stopping = false;
  bool _imagesReady = false;
  Future<void>? _listening;
  NativeDispatchWork get work => store.createDispatchWork(center: center);

  Future<void> _openStore() async {
    if (_store == null) {
      final files = await Directory('${root.path}/temp')
          .create(recursive: true);
      _store = owner.core.openBatchStore(
        NativeBatchOptions(
          databasePath: '${root.path}/access.sqlite',
          privateAttachmentRoot: files.path,
          applicationId: _app,
          spaceId: _objectSpace,
          replicaId: utf8.decode(center.copy(NativeCenterField.replicaId)!),
          maxRecordBytes: 1024 * 1024,
          maxAttachmentBytes: 1024 * 1024,
        ),
        engineOwnerScope: owner.identity.engineOwnerScope,
      );
    }
  }

  Future<void> _bind(String address) async {
    final bridge = owner.androidTransport;
    if (port != 0) {
      // iOS can discard a suspended socket and keep the same Wi-Fi address.
      if (_listeningAddress == address && !needsRebind) return;
      await _closeListener();
      _stopping = false;
    }
    if (bridge != null) {
      port = await bridge.openObjects(work, owner.group, address);
    } else if (Platform.isIOS) {
      apple = center.openAppleBatchListener(
        groupId: owner.group,
        bindAddress: address,
        knownRevoked: owner.denied,
      );
      port = apple!.port;
    } else {
      windows = owner.core.openWindowsBatchListener(bindAddress: address);
      port = windows!.port;
    }
    _listeningAddress = address;
    needsRebind = false;
  }

  Future<Map<String, ({String replica, int storeHandle, int round})>> reconcile(
    Map<String, String> selected,
    Set<String> imageAudience,
  ) async {
    await _openStore();
    final bindings = <String, ({String replica, int storeHandle, int round})>{};
    final grants = <String, NativeBatchWriteGrant>{};
    NativeLinkEndpoint? after;
    do {
      final page = center.listBatchWriteGrants(
        store: store,
        groupId: owner.group,
        knownRevoked: owner.denied,
        after: after,
      );
      for (final grant in page.grants) {
        final subject = grant.sender;
        if (!grant.state.isActiveAt(DateTime.now().millisecondsSinceEpoch)) {
          continue;
        }
        if (selected[subject.installationId] != subject.deviceId ||
            subject.applicationId != _app) {
          center.revokeBatchWriteGrant(
            groupId: owner.group,
            store: store,
            subject: subject,
            expectedVersion: grant.state.version,
            knownRevoked: owner.denied,
          );
        } else {
          grants[subject.installationId] = grant;
        }
      }
      after = page.nextAfter;
    } while (after != null);
    // GS discovers only this listener. Never feed its devices into the
    // notebook write grants, per-installation rounds, or outgoing sessions.
    final audience = {...selected.values, ...imageAudience};
    if (audience.isEmpty) {
      center.withdrawDirectory(owner.group, service: 'syncBatch');
      return {};
    }
    final local = await noteSyncLocalAddresses(owner.boundAddress);
    if (local.isEmpty) throw StateError('未找到局域网地址');
    await _bind(local.first);
    if (publishedIp != null) {
      debugPrint('NoteExchange fixture port=$port');
    }
    center.publishDirectory(
      encodeJson({
        'groupId': owner.group,
        'service': 'syncBatch',
        'capabilities': ['syncBatch'],
        'audience': audience.toList(),
        'addresses': [
          {'ip': publishedIp ?? _listeningAddress, 'port': port},
        ],
      }),
    );
    for (final entry in selected.entries) {
      final id = entry.key, device = entry.value;
      try {
        final page = Platform.isIOS
            ? _appleDirectory(id)
            : await readSdkSyncDirectoryPage(
                center: center,
                library: owner.dll,
                group: owner.group,
                knownRevoked: owner.denied,
                installationId: id,
              );
        if (page == null) {
          // An absent directory row is not a revocation. Keep callbacks for an
          // already authenticated, still-authorized route so a peer that alone
          // can dial us remains able to return its edits.
          final old = routes[id];
          if (old != null && old.device == device && grants.containsKey(id)) {
            bindings[id] = (
              replica: old.replica,
              storeHandle: store.objectStoreHandle,
              round: old.round,
            );
          }
          continue;
        }
        var retained = false;
        try {
          final data = jsonDecode(utf8.decode(page.copyJson())) as Map;
          final rows = [
            for (final d in data['devices'] as List)
              if (d['deviceId'] == device)
                for (final row in d['installations'] as List)
                  if (row['installationId'] == id &&
                      row['applicationId'] == _app)
                    row,
          ];
          if (rows.length != 1) continue;
          final claim =
              jsonDecode(rows.single['credential']['payload'] as String) as Map;
          final replica = claim['replicaId'] as String;
          final peer = NativeLinkEndpoint(
            deviceId: device,
            applicationId: _app,
            installationId: id,
          );
          if (claim['deviceId'] != device ||
              claim['applicationId'] != _app ||
              claim['installationId'] != id ||
              owner.denied(peer)) {
            continue;
          }
          if (!grants.containsKey(id)) {
            final grant = center.getBatchWriteGrant(
              groupId: owner.group,
              store: store,
              subject: peer,
              knownRevoked: owner.denied,
            );
            page.approveListedBatchWrite(
              installationId: id,
              store: store,
              expiresAtMs: 0,
              expectedVersion: grant?.version ?? (generation: 0, revision: 0),
              knownRevoked: owner.denied,
            );
          }
          final old = routes[id];
          // The business isolate must detach its callbacks before we can end
          // an old round. A replacement joins on the next directory refresh.
          if (old != null && (old.replica != replica || old.device != device)) {
            continue;
          }
          if (old == null) {
            final round = store.beginObjectExchange(
              instanceId: owner.profile.instanceId,
              groupId: owner.group,
              localInstallationId: owner.profile.installationId,
              peerDeviceId: device,
              peerInstallationId: id,
              peerReplicaId: replica,
            );
            routes[id] = _ObjectRoute(device, replica, round, page);
          } else {
            old.page.close();
            old.page = page;
          }
          retained = true;
          bindings[id] = (
            replica: replica,
            storeHandle: store.objectStoreHandle,
            round: routes[id]!.round,
          );
        } finally {
          if (!retained) page.close();
        }
      } catch (error, stack) {
        // A bad or unavailable installation must not prevent the other
        // selected installations from binding and receiving.
        if (publishedIp != null) {
          reply.send({
            'event': 'status',
            'value': {
              'testNativeFailure': {
                'operation': 'object-route',
                'type': error.runtimeType.toString(),
                if (error is GlobalSendNativeException) 'status': error.status,
                'stack': '$stack',
              },
            },
          });
        }
      }
    }
    return bindings;
  }

  Future<void> ready(Set<String> bound, {required bool images}) async {
    _imagesReady = images;
    final expired = routes.keys.where((id) => !bound.contains(id)).toList();
    if (expired.isNotEmpty) {
      _stopping = true;
      await _listening;
      for (final id in expired) {
        retire(id);
      }
      _stopping = false;
    }
    if (bound.isNotEmpty || images) _listening ??= _listen();
  }

  NativeDirectoryPage? _appleDirectory(String installation) {
    String? after;
    do {
      final page = center.openDirectoryPage(
        owner.group,
        service: 'syncBatch',
        after: after,
      );
      var found = false;
      try {
        final data = jsonDecode(utf8.decode(page.copyJson())) as Map;
        for (final device in data['devices'] as List) {
          if ((device['installations'] as List).any(
            (p) => p['installationId'] == installation,
          )) {
            found = true;
            return page;
          }
        }
        after = data['nextAfter'] as String?;
      } finally {
        if (!found) page.close();
      }
    } while (after != null);
    return null;
  }

  Future<void> _listen() async {
    final borrowed =
        windows?.createReceiveWork(
          center: center,
          store: store,
          groupId: owner.group,
        ) ??
        apple?.createReceiveWork(store: store);
    final dll = owner.dll;
    try {
      while (!_stopping &&
          !owner.draining &&
          (routes.isNotEmpty || _imagesReady)) {
        try {
          if (borrowed == null) {
            await owner.androidTransport!.serveObject();
          } else {
            await Isolate.run(() => _serveObjects(dll, borrowed));
          }
        } catch (error, stack) {
          if (!_stopping) {
            if (publishedIp != null) {
              reply.send({
                'event': 'status',
                'value': {
                  'testNativeFailure': {
                    'operation': 'object-listen',
                    'type': error.runtimeType.toString(),
                    if (error is GlobalSendNativeException)
                      'status': error.status,
                    'stack': '$stack',
                  },
                },
              });
            }
            await Future<void>.delayed(const Duration(milliseconds: 200));
          }
        }
      }
    } finally {
      _listening = null;
    }
  }

  Future<void> send(String id, String replica, Uint8List bytes) async {
    final route = routes[id];
    if (route == null || route.replica != replica || _stopping) {
      throw StateError('设备需要重新连接');
    }
    final bridge = owner.androidTransport;
    if (bridge != null) {
      await bridge.sendObject(
        work,
        owner.group,
        route.device,
        id,
        _objectSpace,
        route.round,
        bytes,
      );
    } else {
      await _sendObjectOpening(
        owner.dll,
        route.page.createObjectFrameWork(store: store, round: route.round),
        id,
        bytes,
      );
    }
  }

  void retire(String id) {
    final route = routes.remove(id);
    if (route == null) return;
    store.endObjectExchange(route.round);
    route.page.close();
  }

  Future<void> _closeListener() async {
    _stopping = true;
    if (port != 0) await owner.androidTransport?.closeObjects();
    await _listening;
    windows?.close();
    apple?.close();
    windows = null;
    apple = null;
    port = 0;
    _listeningAddress = null;
  }

  Future<void> close() async {
    await _closeListener();
    for (final id in routes.keys.toList()) {
      retire(id);
    }
    _store?.close();
  }
}

// Capture only the SDK borrow and values, never the owning session or page.
// The RPC remains outstanding until the native exchange actually returns.
Future<void> _sendObjectOpening(
  String dll,
  NativeObjectFrameWork work,
  String installation,
  Uint8List bytes,
) => Isolate.run(() {
  final core = loadNoteSyncSdk(
    packagedLibraryPath: Platform.isIOS ? null : dll,
  );
  core.sendListedObjectFrameWork(
    work,
    installationId: installation,
    frame: bytes,
    connectTimeoutMs: 900,
    ioTimeoutMs: _ioTimeout,
  );
});

void _serveObjects(String dll, NativeBatchReceiveWork work) {
  final core = loadNoteSyncSdk(
    packagedLibraryPath: Platform.isIOS ? null : dll,
  );
  bool denied(NativeLinkEndpoint peer) => core.peerDeniedForCenterWork(
    centerId: work.centerId,
    groupId: work.groupId,
    peer: peer,
  );
  final serve = Platform.isIOS
      ? core.serveAppleBatchOnce
      : core.serveWindowsBatchWorkOnce;
  serve(
    work,
    acceptTimeoutMs: 1100,
    ioTimeoutMs: _ioTimeout,
    knownRevoked: denied,
    onReceived: (_, _) {},
    lookupApplication: (_) => null,
  );
}
