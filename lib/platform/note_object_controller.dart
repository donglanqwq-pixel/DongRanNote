part of 'note_sync_controller_io.dart';

/// A single writer owns each business transaction. Only the transport crosses
/// to the account isolate; editor saves and receipts use the open repository.
class _LibraryExchange {
  _LibraryExchange(this.host, this.client)
    : repo = host.repository,
      epoch = host.repository.restoreEpoch,
      scope = jsonEncode([
        host._status['instanceId'],
        host._status['groupId'],
        host.installationId,
      ]);
  final WindowsNoteSyncController host;
  final _RuntimeClient client;
  final LibraryRepository repo;
  final int epoch;
  final String scope;
  late final images = NoteImageAccess(repo, scope);
  ImageEditHost? _imageHost;
  String? imageError;
  bool get current =>
      !stopped &&
      !host._exiting &&
      host._closing == null &&
      !host._disposed &&
      host._exchange == this &&
      host.registered &&
      repo.restoreEpoch == epoch &&
      scope ==
          jsonEncode([
            host._status['instanceId'],
            host._status['groupId'],
            host.installationId,
          ]);
  bool get _configured => selected.isNotEmpty || images.configured;
  final peers = <String, NoteObjectSession>{};
  final selected = <String, String>{};
  final states = <String, NoteExchangeState>{};
  late final _native = loadNoteSyncSdk(
    packagedLibraryPath: host._runtimeConfig['dllPath'] as String?,
  ).objectLibrary;
  final _operations = SerialQueue();
  bool stopped = false;
  bool _wakeQueued = false, _wakeAgain = false, _reconnect = false;
  int revision = 0;
  String? library;
  Timer? refresh, coalesce;
  int _retrySeconds = 5;

  NoteExchangeState state(NoteSyncDevice device) =>
      selected[device.installationId] == device.deviceId
      ? states[device.installationId] ?? NoteExchangeState.waiting
      : NoteExchangeState.off;
  void _set(String peer, NoteExchangeState state) {
    if (!stopped && selected.containsKey(peer) && states[peer] != state) {
      states[peer] = state;
      host._emit();
    }
  }

  Future<void> _serial(Future<void> Function() action) =>
      _operations.run(() async {
        if (!stopped) await action();
      });

  void start() {
    revision = repo.committedExchangeRevision;
    repo.addListener(_changed);
    unawaited(
      _serial(() async {
        selected.addAll(await repo.exchangePeers(scope));
        if (host.supportsImageRelay) {
          try {
            await images.load();
            images.update(host.imageRelayDevices);
          } catch (_) {
            _imageFailure('无法读取图片接力授权，请重新选择');
          }
        }
        if (_configured && current) {
          host._emit();
          await _connect();
        }
      }).catchError((Object _) {
        host._emit();
      }),
    );
  }

  void _changed() {
    if (stopped) return;
    if (epoch != repo.restoreEpoch) {
      unawaited(
        stop()
            .then((_) async {
              if (host._exchange != this || host._closing != null) return;
              await client.call('object-stop');
              if (host._exchange != this || host._closing != null) return;
              host._exchange = _LibraryExchange(host, client)..start();
              host._emit();
            })
            .catchError((Object _) {}),
      );
      return;
    }
    if (revision == repo.committedExchangeRevision) return;
    revision = repo.committedExchangeRevision;
    if (selected.isEmpty) return;
    coalesce ??= Timer(const Duration(milliseconds: 350), () {
      coalesce = null;
      wake();
    });
  }

  Future<void> select(NoteSyncDevice device, bool enabled) => _serial(() async {
    final id = device.installationId;
    final next = Map.of(selected);
    if (enabled) {
      next[id] = device.deviceId;
    } else {
      next.remove(id);
    }
    await repo.selectExchangePeers(scope, next);
    selected
      ..clear()
      ..addAll(next);
    states.remove(id);
    await peers.remove(id)?.session.close();
    host._emit();
    await _connect();
  });

  void _imageFailure(String? message) {
    if (imageError == message || stopped) return;
    imageError = message;
    host._emit();
  }

  void detachImages() {
    _imageHost?.close();
    _imageHost = null;
  }

  void directoryChanged({required bool renewal}) {
    if (!host.supportsImageRelay || !current) return;
    final previous = images.audience;
    images.update(host.imageRelayDevices);
    _imageHost?.recheck();
    final next = images.audience;
    if (next.isEmpty) detachImages();
    if (!renewal && !setEquals(next, previous)) wake(reconnect: true);
  }

  Future<void> selectImage(NoteSyncDevice device, bool allow) =>
      _serial(() async {
        if (!current) throw StateError('账号已切换，请刷新设备');
        await images.select(device, allow);
        if (!current) return;
        _imageHost?.recheck();
        host._emit();
        await _connect();
      });

  void _bindImages(int storeHandle) {
    if (storeHandle == 0 || images.audience.isEmpty || !current) return;
    _imageHost ??= ImageEditHost.bind(
      library: _native,
      storeHandle: storeHandle,
      groupId: host._status['groupId'] as String,
      isAllowed: (peer) => current && images.sender(peer) != null,
      onRequest: (request) async {
        final sender = images.sender(request.peer);
        final open = host.onImageRequest;
        if (!current || sender == null || open == null) {
          request.cancel();
          return;
        }
        await open(sender, NativeNoteImageRequest(request));
      },
    );
  }

  void wake({bool reconnect = false}) {
    if (stopped || !_configured) return;
    _reconnect |= reconnect || peers.length < selected.length;
    _wakeAgain = true;
    if (_wakeQueued) return;
    _wakeQueued = true;
    unawaited(
      _serial(() async {
        try {
          while (_wakeAgain && current && _configured) {
            _wakeAgain = false;
            final reconnect = _reconnect;
            _reconnect = false;
            if (reconnect) {
              await _connect();
            } else {
              final ok = await _synchronizePeers();
              if (!ok && _retrySeconds == 5) _retry();
            }
          }
        } finally {
          _wakeQueued = false;
        }
      }).catchError((Object error, StackTrace stack) {
        _wakeQueued = false;
        _diagnose('wake', error, stack);
        _retry();
      }),
    );
  }

  Future<bool> _synchronizePeers() async {
    // NotesSyncObjectTransport owns one outgoing borrow on Android.
    if (Platform.isAndroid) {
      var ok = true;
      for (final entry in peers.entries.toList()) {
        if (!await _synchronize(entry.key, entry.value)) ok = false;
      }
      return ok;
    }
    final results = await Future.wait([
      for (final entry in peers.entries.toList())
        _synchronize(entry.key, entry.value),
    ]);
    return results.every((ok) => ok);
  }

  void _retry() {
    _schedule(_retrySeconds);
    _retrySeconds = (_retrySeconds * 2).clamp(5, 45);
  }

  void _schedule(int seconds) {
    if (stopped || !_configured) return;
    refresh?.cancel();
    refresh = Timer(Duration(seconds: seconds), () async {
      if (!current) return;
      if (images.configured) {
        // Renew only opted-in invitations, on the existing directory lease.
        // A background renewal must not clear ordinary file retry deadlines.
        try {
          await host._refreshView(renewal: true);
        } catch (_) {
          // The authenticated listener still checks the SDK revocation cache.
        }
      }
      if (current) wake(reconnect: true);
    });
  }

  NoteExchangeState _unavailable(String peer, NoteExchangeState fallback) {
    if (peers[peer]?.conflicts.isNotEmpty == true ||
        states[peer] == NoteExchangeState.conflict) {
      return NoteExchangeState.conflict;
    }
    return fallback;
  }

  Future<void> _detach(String peer, NoteExchangeState fallback) async {
    final state = _unavailable(peer, fallback);
    await peers.remove(peer)?.session.close();
    _set(peer, state);
  }

  Future<void> _connect() async {
    refresh?.cancel();
    final audience = images.audience;
    if (audience.isEmpty) {
      detachImages();
      _imageFailure(null);
      if (selected.isEmpty && library == null) {
        _schedule(45);
        return;
      }
    }
    try {
      final id = library ??= await repo.exchangeReplicaId();
      if (!current) return;
      final path = (repo.store as StorePrivateDirectory).privateDirectoryPath!;
      final root = Directory('$path/object-exchange-v1');
      final config = await client.call('object-config', {
        'library': id,
        'root': '${root.path}/$id/${host.installationId}',
        'selected': Map.of(selected),
        'imageAudience': audience,
      }) as NoteObjectConfig;
      if (!current) return;
      var imageReady = true;
      if (audience.isNotEmpty) {
        try {
          _bindImages(config.storeHandle);
        } catch (error, stack) {
          _diagnose('image-bind', error, stack);
          imageReady = false;
          _imageFailure('图片接力未连接，请刷新设备');
        }
      }
      for (final peer in selected.keys) {
        try {
          final binding = config.peers[peer];
          if (binding == null) {
            await _detach(peer, NoteExchangeState.waiting);
            continue;
          }
          final current = peers[peer] ??= NoteObjectSession(
            library: _native,
            repository: repo,
            directory: root,
            libraryId: id,
            instanceId: host._status['instanceId'] as String,
            groupId: host._status['groupId'] as String,
            applicationId: NoteSyncProfile.applicationId,
            spaceId: 'note-objects-v1',
            localDeviceId: host.deviceId!,
            localInstallationId: host.installationId!,
            localReplicaId: host._status['replicaId'] as String,
            peerDeviceId: selected[peer]!,
            peerInstallationId: peer,
            peerReplicaId: binding.replica,
          );
          current.session.bind(
            storeHandle: binding.storeHandle,
            round: binding.round,
            onChanged: () => _status(peer, current),
          );
        } catch (error, stack) {
          _diagnose('bind', error, stack);
          await _detach(peer, NoteExchangeState.failed);
        }
      }
      if (!current) return;
      if (selected.isEmpty && audience.isEmpty) {
        _schedule(45);
        return;
      }
      await client.call('object-ready', {
        'peers': peers.keys.toSet(),
        'images': _imageHost != null,
      });
      if (imageReady) _imageFailure(null);
      // A peer that cannot dial back can still have edits to return on our
      // next connection. Previous success is not evidence of an empty peer.
      final ok = await _synchronizePeers();
      if (imageReady && ok && peers.length == selected.length) {
        // Keep the established publication/authorization renewal cadence;
        // a successful object round does not renew the directory lease.
        _retrySeconds = 5;
        _schedule(45);
      } else {
        // Retry once per round, not once per unavailable installation.
        _retry();
      }
    } catch (error, stack) {
      _diagnose('config', error, stack);
      for (final id in selected.keys) {
        _set(id, _unavailable(id, NoteExchangeState.waiting));
      }
      _retry();
      if (audience.isNotEmpty) _imageFailure('图片接力未连接，请刷新设备');
      if (selected.isEmpty && audience.isEmpty) {
        await client.call('object-stop');
      }
    }
  }

  // Native callbacks go straight to the repository, never through _serial:
  // synchronize awaits the same connection that is making those callbacks.
  void _status(String peer, NoteObjectSession adapter) {
    if (stopped || peers[peer] != adapter) return;
    final session = adapter.session;
    if (session.busy) {
      _set(peer, NoteExchangeState.exchanging);
    } else if (adapter.conflicts.isNotEmpty) {
      _set(peer, NoteExchangeState.conflict);
    } else if (session.lastError != null) {
      _set(peer, NoteExchangeState.waiting);
    } else {
      _set(peer, NoteExchangeState.connected);
    }
  }

  Future<bool> _synchronize(String peer, NoteObjectSession adapter) async {
    final session = adapter.session;
    if (stopped) return false;
    try {
      await session.synchronize((opening) async {
        await client.call('object-frame', {
          'peer': peer,
          'library': library,
          'replica': session.peerReplicaId,
          'frame': opening,
        });
      });
      return true;
    } catch (error, stack) {
      _diagnose('dispatch', error, stack);
      _set(
        peer,
        adapter.conflicts.isNotEmpty
            ? NoteExchangeState.conflict
            : error is FormatException
            ? NoteExchangeState.failed
            : NoteExchangeState.waiting,
      );
      return false;
    }
  }

  void _diagnose(String phase, Object error, StackTrace stack) {
    if (host._runtimeConfig['testPublishedIp'] != null) {
      host.onRuntimeStatus?.call({
        'testDispatchFailure': {
          'phase': phase,
          'type': error.runtimeType.toString(),
          'stack': '$stack',
        },
      });
    }
  }

  Future<void> stop() async {
    stopped = true;
    detachImages();
    repo.removeListener(_changed);
    coalesce?.cancel();
    refresh?.cancel();
    await _operations.settled;
    await Future.wait([
      for (final adapter in peers.values) adapter.session.close(),
    ]);
  }
}
