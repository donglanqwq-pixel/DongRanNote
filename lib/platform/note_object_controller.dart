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
        if (selected.isNotEmpty) {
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
  void wake({bool reconnect = false}) {
    if (stopped || selected.isEmpty) return;
    _reconnect |= reconnect || peers.length < selected.length;
    _wakeAgain = true;
    if (_wakeQueued) return;
    _wakeQueued = true;
    unawaited(
      _serial(() async {
        try {
          while (_wakeAgain && !stopped && selected.isNotEmpty) {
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
    if (stopped || selected.isEmpty) return;
    refresh?.cancel();
    refresh = Timer(Duration(seconds: seconds), () => wake(reconnect: true));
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
    try {
      final id = library ??= await repo.exchangeReplicaId();
      final path = (repo.store as StorePrivateDirectory).privateDirectoryPath!;
      final root = Directory('$path/object-exchange-v1');
      final rows = await client.call('object-config', {
        'library': id,
        'root': '${root.path}/$id/${host.installationId}',
        'selected': Map.of(selected),
      }) as Map;
      if (stopped) return;
      for (final peer in selected.keys) {
        try {
          final binding =
              rows[peer] as ({String replica, int storeHandle, int round})?;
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
      if (stopped || selected.isEmpty) return;
      await client.call('object-ready', peers.keys.toList());
      // A peer that cannot dial back can still have edits to return on our
      // next connection. Previous success is not evidence of an empty peer.
      final ok = await _synchronizePeers();
      if (ok && peers.length == selected.length) {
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
      if (selected.isEmpty) await client.call('object-stop');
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
    repo.removeListener(_changed);
    coalesce?.cancel();
    refresh?.cancel();
    await _operations.settled;
    await Future.wait([
      for (final adapter in peers.values) adapter.session.close(),
    ]);
  }
}
