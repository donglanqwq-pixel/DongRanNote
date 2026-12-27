part of 'globalsend_runtime.dart';

/// One consistent cut of the business log or snapshot. A stream error
/// indicates an incomplete read: do not checkpoint it or infer removals.
typedef RuntimeCut = ({int through, Stream<RuntimeTransaction> transactions});

/// Cursor is a source-read watermark, never a receipt or a baseline.
/// Key it by the full peer, original source replica and business epoch.
/// Return null from changes when the log no longer covers after.
abstract class RuntimeChangeSource {
  Future<int?> checkpoint(RuntimePeer peer);
  Future<RuntimeCut> snapshot(RuntimePeer peer);
  Future<RuntimeCut?> changes(RuntimePeer peer, int after) async => null;
  Future<void> advance(
    RuntimePeer peer, {
    required int? expected,
    required int through,
  });
}

typedef RuntimeCutResult = ({
  int accepted,
  int unchanged,
  int blocked,
  bool checkpointed,
});

/// Read and admit on the provider's business executor. One independent
/// checkpoint per installation. No long lock around encoding or source I/O.
final class RuntimeChanges {
  RuntimeChanges({
    required this.space,
    required this.source,
    required this.inventory,
    required this.onError,
    required this.onBlocked,
    this.onSettled,
  });
  final RuntimeSyncSpace space;
  final RuntimeChangeSource source;
  final Future<List<RuntimeInventory>> Function() inventory;
  final void Function(RuntimePeer?, Object, StackTrace) onError;
  final void Function(RuntimeSyncPlan) onBlocked;
  final void Function(RuntimePeer, RuntimeCutResult)? onSettled;
  bool _closed = false;
  bool _audit = false;
  bool _all = false;
  final _needsSnapshot = <RuntimePeer>{};
  final _busy = <RuntimePeer>{};
  Timer? _quiet, _maximum;
  late final _loop = RuntimeDispatchLoop(
    step: _run,
    onError: (e, s) => onError(null, e, s),
  );

  /// Call on startup and after recovering the account, policy or inventory.
  void reconcile() {
    _audit = true;
    flush();
  }

  /// Only a wakeup. The host must commit its source changes before notifying.
  void notifyChanged() {
    if (_closed) return;
    _quiet?.cancel();
    _quiet = Timer(const Duration(milliseconds: 200), flush);
    _maximum ??= Timer(const Duration(seconds: 1), flush);
  }

  void flush() {
    _quiet?.cancel();
    _maximum?.cancel();
    _maximum = null;
    if (_closed) return;
    _all = true;
    _loop.wake();
  }

  Future<int> _run() async {
    final audit = _audit;
    final all = _all;
    _audit = false;
    _all = false;
    late final List<RuntimeInventory> targets;
    try {
      targets = await inventory();
    } catch (_) {
      // A busy directory can fail before the first peer. Its retry must
      // still reconcile from a snapshot even if an old cursor exists.
      _audit |= audit;
      _all |= all;
      rethrow;
    }
    // A timed retry belongs to the contended installation. An explicit
    // new wake still observes all installations, including a newly added one.
    final peers = {for (final target in targets) target.peer};
    _needsSnapshot.retainAll(peers);
    _busy.retainAll(peers);
    if (audit) _needsSnapshot.addAll(peers);
    for (final target in targets) {
      if (_closed) break;
      if (!all && !_busy.contains(target.peer)) continue;
      _busy.remove(target.peer);
      try {
        final result = await _read(
          target,
          _needsSnapshot.contains(target.peer),
        );
        if (result.checkpointed) _needsSnapshot.remove(target.peer);
        if (!_closed) onSettled?.call(target.peer, result);
      } catch (error, stack) {
        if (_closed) break;
        if (RuntimeApplications.busy(error)) {
          _busy.add(target.peer);
        } else {
          onError(target.peer, error, stack);
        }
      }
    }
    return _busy.isNotEmpty ? 200 : -1;
  }

  Future<RuntimeCutResult> _read(RuntimeInventory inventory, bool audit) async {
    final peer = inventory.peer;
    if (peer.instanceId != space.instanceId ||
        peer.groupId != space.groupId ||
        peer.dataset != space.dataset ||
        peer.replicaId.isEmpty ||
        peer.deviceId.isEmpty ||
        peer.installationId.isEmpty ||
        peer.businessEpoch.isEmpty) {
      throw StateError(
        'Source cursor belongs to another dataset or installation',
      );
    }
    final after = await source.checkpoint(peer);
    final changes = !audit && after != null
        ? await source.changes(peer, after)
        : null;
    if (changes == null) _needsSnapshot.add(peer);
    final cut = changes ?? await source.snapshot(peer);
    if (cut.through < (after ?? 0))
      throw StateError('Source cursor regressed within an epoch');
    var accepted = 0, unchanged = 0, blocked = 0;
    await for (final unit in cut.transactions) {
      if (_closed) break;
      final plan = await space.preview(unit, inventory);
      if (_closed) break;
      switch (plan.action) {
        case RuntimeSyncAction.upToDate:
          unchanged++;
        case RuntimeSyncAction.alreadyAccepted:
          accepted++;
        case RuntimeSyncAction.snapshot:
        case RuntimeSyncAction.delta:
          space.admit(plan);
          accepted++;
        case RuntimeSyncAction.blocked:
        case RuntimeSyncAction.requiresUpgrade:
          blocked++;
          onBlocked(plan);
      }
    }
    final advance = !_closed && blocked == 0;
    if (advance) {
      await source.advance(peer, expected: after, through: cut.through);
    }
    return (
      accepted: accepted,
      unchanged: unchanged,
      blocked: blocked,
      checkpointed: advance,
    );
  }

  Future<void> close() {
    _closed = true;
    _quiet?.cancel();
    _maximum?.cancel();
    return _loop.close();
  }
}

/// A single read model and approval gate for both publication modes.
sealed class RuntimeScopedSession {
  RuntimeScopedSession._(this._core, this.dispatcher, this._scope);

  static final _owners = Expando<RuntimeScopedSession>();
  final GlobalSendNative _core;
  final RuntimeDispatcher dispatcher;
  final RuntimeDispatchScope _scope;

  void _claim() {
    _owners[dispatcher.store] = this;
    dispatcher._bound = true;
    _subscription = dispatcher.changes.listen((_) => _invalidate());
  }

  void _releaseOwner() {
    _owners[dispatcher.store] = null;
    unawaited(_events.close());
  }

  late final _index = RuntimePendingIndex(
    dispatcher.store,
    service: 'syncBatch',
    scope: _scope,
  );
  late final StreamSubscription<void> _subscription;
  final _events = StreamController<void>.broadcast();
  bool _closed = false, _policyReady = false;
  Stream<void> get changes => _events.stream;

  /// Subscribe before reading the first page. Coalesce invalidations while
  /// reading or paused, so a slow observer never holds up the original pump.
  Stream<RuntimeActivity> watch({int limit = 3}) {
    _requireOpen();
    if (limit < 1) throw ArgumentError.value(limit, 'limit');
    late final StreamController<RuntimeActivity> output;
    late final StreamSubscription<void> subscription;
    var dirty = true, reading = false, cancelled = false;
    Future<void> refresh() async {
      if (reading || cancelled || output.isPaused || output.isClosed) return;
      reading = true;
      try {
        while (dirty && !cancelled && !_closed && !output.isPaused) {
          dirty = false;
          try {
            final row = await activity(limit: limit);
            if (!cancelled && !_closed) output.add(row);
          } catch (error, stack) {
            if (!cancelled && !_closed) output.addError(error, stack);
          }
        }
      } finally {
        reading = false;
      }
    }

    output = StreamController<RuntimeActivity>(
      onListen: () {
        subscription = changes.listen((_) {
          dirty = true;
          unawaited(refresh());
        }, onDone: output.close);
        unawaited(refresh());
      },
      onResume: refresh,
      onCancel: () {
        cancelled = true;
        return subscription.cancel();
      },
    );
    return output.stream;
  }

  void _invalidate() {
    if (!_closed) _events.add(null);
  }

  void _requireOpen() {
    if (_closed) throw StateError('Session closed');
  }

  /// Forward a verified LAN update to this scope. No network transition,
  /// new CURRENT cutoff, observation reset or implicit relay approval.
  void signalNearby(NativeDiscoveryTarget target) {
    _requireOpen();
    if (target.instanceId != _scope.instanceId ||
        target.groupId != _scope.groupId)
      return;
    dispatcher.signalNearby(target);
  }

  /// The authenticated directory for this session was manually refreshed
  /// without a network or authorization change. Does not publish new work,
  /// replace CURRENT, reset observations or approve a relay. ABI 1.134.
  bool signalDirectoryRefreshed() {
    _requireOpen();
    return dispatcher.signalDirectoryRefreshed(
      instanceId: _scope.instanceId,
      groupId: _scope.groupId,
    );
  }

  /// Read once on [changes], without walking pending tasks or dispatching.
  /// A cursor is valid only for this opened store. Keep one per consumer.
  /// An invalidation applies even when no targets in this scope changed.
  NativeSyncDispatchChanges syncDispatchChanges({int after = 0}) {
    _requireOpen();
    final page = dispatcher.store.syncDispatchChanges(after: after);
    return (
      cursor: page.cursor,
      reset: page.reset,
      targets: List.unmodifiable(
        page.targets.where(
          (row) =>
              row.instanceId == _scope.instanceId &&
              row.groupId == _scope.groupId,
        ),
      ),
    );
  }

  /// Read the last exchange for this exact outgoing sync target. This also
  /// works after APPLIED, when the batch has left the pending preview.
  RuntimeTargetReachability targetReachability({
    required String batchId,
    required NativeDispatchTarget target,
  }) {
    _requireOpen();
    const unknown = RuntimeTargetReachability.unknown();
    if (!_policyReady ||
        !dispatcher._policyReady ||
        dispatcher._closed ||
        batchId.isEmpty ||
        target.deviceId.isEmpty) {
      return unknown;
    }
    final beforeRead = dispatcher._clock.elapsedMilliseconds;
    final row = dispatcher.store.dispatchEvidence(batchId, target.deviceId);
    final changed = dispatcher._authorizationChangedAtMs;
    final attempt = row?.lastAttempt;
    if (attempt == null ||
        (changed != null && attempt.ageMs >= beforeRead - changed)) {
      return unknown;
    }
    return RuntimeTargetReachability.evaluate(
      scope: _scope,
      batchId: batchId,
      target: target,
      evidence: row,
    );
  }

  /// Observe the existing executor. An idle session has no polling loop:
  /// the only timer rereads when the earliest current fact expires. It does
  /// not dispatch or request fresh center evidence.
  Stream<RuntimeTargetReachability> watchTargetReachability({
    required String batchId,
    required NativeDispatchTarget target,
  }) {
    _requireOpen();
    late final StreamController<RuntimeTargetReachability> output;
    StreamSubscription<void>? subscription;
    Timer? expiry;
    var scheduled = false;
    void schedule() {
      if (scheduled || output.isPaused || !output.hasListener) return;
      scheduled = true;
      scheduleMicrotask(() {
        scheduled = false;
        if (_closed || !output.hasListener || output.isPaused) return;
        expiry?.cancel();
        try {
          final value = targetReachability(batchId: batchId, target: target);
          final remaining = value.validFor;
          if (remaining != null) expiry = Timer(remaining, schedule);
          output.add(value);
        } catch (error, stack) {
          output.addError(error, stack);
        }
      });
    }

    output = StreamController<RuntimeTargetReachability>(
      sync: true,
      onListen: () {
        if (_closed) {
          scheduleMicrotask(output.close);
          return;
        }
        subscription = changes.listen(
          (_) => schedule(),
          onDone: () {
            expiry?.cancel();
            output.close();
          },
        );
        schedule();
      },
      onPause: () => expiry?.cancel(),
      onResume: schedule,
      onCancel: () {
        expiry?.cancel();
        return subscription?.cancel();
      },
    );
    return output.stream;
  }

  Future<RuntimeActivity> activity({int limit = 3}) async {
    _requireOpen();
    final pending = await _index.read();
    _requireOpen();
    final sync = pending.entries;
    final preview = runtimeSyncActivity(
      core: _core,
      store: dispatcher.store,
      batches: sync,
      scope: _scope,
      canSend: _policyReady,
      limit: limit,
    );
    return (
      targets: preview.targets,
      omitted: preview.omitted,
      token: preview.token,
      pending: sync.length,
      more: pending.hasMore,
    );
  }

  /// Details beyond the preview window. This never approves a relay or
  /// resumes a task. Each row names its own original batch and installation.
  Stream<NativeDispatchEvidence> pendingTargets({int pageSize = 64}) =>
      _pendingDispatchEvidence(
        store: dispatcher.store,
        scope: _scope,
        service: 'syncBatch',
        requireLive: _requireOpen,
        pageSize: pageSize,
      );

  void approve(int displayedToken) {
    _requireOpen();
    final current = runtimeSyncActivity(
      core: _core,
      store: dispatcher.store,
      batches: const [],
      scope: _scope,
      canSend: _policyReady,
    );
    if (current.token != displayedToken)
      throw const GlobalSendNativeException(13);
    dispatcher.approve(displayedToken);
  }
}

/// One bound object space. Platform code supplies the actual network policy
/// before any pump and on each network change. No polling while idle.
final class RuntimeSyncSession extends RuntimeScopedSession {
  RuntimeSyncSession._(
    this.space,
    RuntimeDispatcher dispatcher,
    this._source,
    this._inventory,
    this._onError,
    this._onBlocked,
  ) : super._(space.core, dispatcher, (
        instanceId: space.instanceId,
        groupId: space.groupId,
      ));

  /// Preserve a host's original messages, admission and protection contract
  /// when an authenticated remote inventory is not available.
  static RuntimeExternalSyncSession<T> bindExternal<T>({
    required GlobalSendNative core,
    required RuntimeDispatcher dispatcher,
    required String instanceId,
    required String groupId,
    required Future<T> Function(RuntimePublication reason) publish,
    required void Function(Object, StackTrace) onError,
    required bool allowAutomaticSync,
    bool Function(T result)? allowCurrent,
  }) => RuntimeExternalSyncSession<T>._(
    core,
    dispatcher,
    (instanceId: instanceId, groupId: groupId),
    publish,
    onError,
    allowAutomaticSync,
    allowCurrent,
  );

  static RuntimeSyncSession bind({
    required RuntimeSyncSpace space,
    required RuntimeDispatcher dispatcher,
    required RuntimeChangeSource source,
    required Future<List<RuntimeInventory>> Function() inventory,
    required void Function(RuntimePeer?, Object, StackTrace) onError,
    required void Function(RuntimeSyncPlan) onBlocked,
    required bool allowAutomaticSync,
    RuntimeFileSender? files,
    RuntimeObjectInbox? inbox,
  }) {
    if (!identical(space.store, dispatcher.store))
      throw ArgumentError('Dispatcher must own the same store');
    if (dispatcher._closed ||
        dispatcher._bound ||
        RuntimeScopedSession._owners[space.store] != null) {
      throw StateError('A live unbound dispatcher and store are required');
    }
    if (files != null &&
        (!identical(files.dispatcher, dispatcher) ||
            files.instanceId != space.instanceId ||
            files.groupId != space.groupId)) {
      throw ArgumentError('File sender belongs to another owner');
    }
    if (inbox != null &&
        (!identical(inbox.store, space.store) ||
            inbox.instanceId != space.instanceId ||
            inbox.groupId != space.groupId ||
            inbox.epoch != space.localEpoch)) {
      throw ArgumentError('Object inbox belongs to another owner or epoch');
    }
    final session = RuntimeSyncSession._(
      space,
      dispatcher,
      source,
      inventory,
      onError,
      onBlocked,
    );
    session._setPolicy(allowAutomaticSync);
    session._claim();
    session.files = files;
    session.inbox = inbox;
    session._initialRecovery = session._recover();
    return session;
  }

  final RuntimeSyncSpace space;
  late final RuntimeFileSender? files;
  late final RuntimeObjectInbox? inbox;
  late final Future<void> _initialRecovery;

  /// Wait for startup recovery, not for network delivery or an empty queue.
  Future<void> get recovered => _initialRecovery;
  Future<void> _recover() async {
    Future<void> guard(Future<void> Function() work) async {
      try {
        await work();
      } catch (error, stack) {
        if (!_closed) _onError(null, error, stack);
      }
    }

    void deferred(Object entry, Object error, StackTrace stack) {
      if (!_closed)
        _onError(
          null,
          entry is RuntimeFileTask ? RuntimeFileDeferred(entry, error) : error,
          stack,
        );
    }

    var scanned = false;
    void startSource() {
      if (!_closed && !scanned) _changes.reconcile();
      scanned = true;
    }

    // Let each recovered item try once first, but never hold all outgoing
    // changes behind a single BUSY business writer.
    await Future.wait([
      guard(() async {
        await files?.recoverPending(onDeferred: deferred);
      }),
      guard(() async {
        await inbox?.recover(onDeferred: deferred, onScanned: startSource);
      }).whenComplete(startSource),
    ]);
  }

  final RuntimeChangeSource _source;
  final Future<List<RuntimeInventory>> Function() _inventory;
  final void Function(RuntimePeer?, Object, StackTrace) _onError;
  final void Function(RuntimeSyncPlan) _onBlocked;
  late final _changes = RuntimeChanges(
    space: space,
    source: _source,
    inventory: _inventory,
    onBlocked: _onBlocked,
    onError: _onError,
    onSettled: (_, result) {
      if (result.accepted != 0) dispatcher.wake();
      _invalidate();
    },
  );
  bool _automatic = false;
  Future<void>? _closing;

  void _setPolicy(bool automatic) {
    _policyReady = false;
    _invalidate();
    dispatcher.selectSync(
      automatic ? NativeSyncMode.auto : NativeSyncMode.paused,
    );
    _automatic = automatic;
    _policyReady = true;
  }

  void networkChanged({required bool allowAutomaticSync}) {
    _requireOpen();
    _setPolicy(allowAutomaticSync);
    dispatcher.signal(NativeDispatchSignal.networkChanged);
  }

  void authorizationChanged() {
    _requireOpen();
    dispatcher.signal(NativeDispatchSignal.authorizationChanged);
    _changes.reconcile();
  }

  void notifyChanged() => _changes.notifyChanged();
  void reconcile() => _changes.reconcile();

  /// Manual sync covers the journal tail already admitted at this call. No
  /// later edits are included and no relay token is implicitly approved.
  void syncNow() {
    _requireOpen();
    if (!_policyReady) throw StateError('Network policy pending');
    if (_automatic) {
      _changes.flush();
      dispatcher.wake();
    } else {
      _policyReady = false;
      dispatcher.selectSync(NativeSyncMode.current);
      _policyReady = true;
    }
  }

  /// Does not close borrowed center/store handles. Drain before releasing
  /// either, and stop platform listeners independently.
  Future<void> close() => _closing ??= _close();
  Future<void> _close() async {
    _closed = true;
    try {
      await Future.wait([
        _subscription.cancel(),
        _changes.close(),
        dispatcher.close(),
        _index.idle,
        if (inbox != null) inbox!.close(),
        if (files != null) files!.idle,
        _initialRecovery,
      ]);
    } finally {
      _releaseOwner();
    }
  }
}

typedef RuntimeActivity = ({
  List<RuntimeTargetActivity> targets,
  int omitted,
  int? token,
  int pending,
  bool more,
});
