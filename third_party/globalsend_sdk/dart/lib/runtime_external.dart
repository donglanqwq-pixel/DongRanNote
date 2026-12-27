part of 'globalsend_runtime.dart';

/// The existing business executor owns the message format, transaction,
/// protected references, deduplication and exact target groups.
enum RuntimePublication { startup, reconcile, changes, manual }

/// The outcome of one explicit approval, not a transfer or delivery result.
enum RuntimeRelayApproval {
  /// The original batch may use relay if the direct recheck still fails.
  approved,

  /// The target has received or applied this batch. No approval was made.
  alreadyReceived,

  /// The original token, batch, installation or space no longer matches.
  stale,

  /// The task is not actionable, e.g. paused or awaiting authorization.
  blocked,

  /// The session, network window or authorization changed during this action.
  interrupted,
}

/// The publisher returned a local result, but the requested execution window
/// was replaced or could not be opened. Do not resubmit under a new ID.
final class RuntimePublicationDeferred<T> implements Exception {
  RuntimePublicationDeferred(this.result, this.cause);
  final T result;
  final Object cause;
  @override
  String toString() => 'Publication returned; dispatch window unavailable';
}

/// Use this binding when old receipts prove selected revisions, not a complete
/// remote inventory. No synthetic peer identity or outbound ID is generated.
final class RuntimeExternalSyncSession<T> extends RuntimeScopedSession {
  RuntimeExternalSyncSession._(
    GlobalSendNative core,
    RuntimeDispatcher dispatcher,
    RuntimeDispatchScope scope,
    this._publish,
    this._onError,
    this._automatic,
    this._allowCurrent,
  ) : super._(core, dispatcher, scope) {
    if (scope.instanceId.isEmpty ||
        scope.groupId.isEmpty ||
        dispatcher.store.owner?.spaceId == nativeFileInboxSpace) {
      throw ArgumentError('A scoped sync store is required');
    }
    if (dispatcher.store.isClosed ||
        dispatcher._closed ||
        dispatcher._bound ||
        RuntimeScopedSession._owners[dispatcher.store] != null) {
      throw StateError('A live unbound dispatcher and store are required');
    }
    _claim();
    final drain = dispatcher._hold();
    recovered = _lane.run(() async {
      await drain;
      _requireOpen();
      dispatcher.selectSync(NativeSyncMode.paused);
      return _run(RuntimePublication.startup, 0);
    });
    _observe(recovered);
  }

  final Future<T> Function(RuntimePublication) _publish;
  final void Function(Object, StackTrace) _onError;
  final bool Function(T)? _allowCurrent;
  final _lane = RuntimeOwnerLane();
  final _published =
      StreamController<({RuntimePublication reason, T result})>.broadcast();
  Stream<({RuntimePublication reason, T result})> get publications =>
      _published.stream;
  late final Future<T> recovered;
  bool _automatic, _paused = false, _started = false, _dirty = false;
  int _generation = 0;
  int _maintenanceEpoch = 0;
  int _authorizationEpoch = 0;
  Future<T>? _manual;
  Future<void>? _closing;
  Timer? _quiet, _maximum;

  void _observe(Future<T> result) {
    unawaited(
      result.then<void>(
        (_) {},
        onError: (Object e, StackTrace s) {
          if (!_closed) _onError(e, s);
        },
      ),
    );
  }

  void _cancelNotice() {
    _quiet?.cancel();
    _maximum?.cancel();
    _maximum = null;
  }

  /// A notice is never itself the source of truth. During suspension remember
  /// one wake and let the durable business cursor supply the missed changes.
  void notifyChanged() {
    if (_closed) return;
    _dirty = true;
    if (_paused) return;
    _quiet?.cancel();
    _quiet = Timer(const Duration(milliseconds: 200), _flushNotice);
    _maximum ??= Timer(const Duration(seconds: 1), _flushNotice);
  }

  void _flushNotice() {
    if (!_dirty || _closed || _paused) return;
    _observe(flush());
  }

  Future<T> flush() => _request(RuntimePublication.changes);
  Future<T> reconcile() => _request(RuntimePublication.reconcile);

  /// Duplicate taps while the same manual publication is in flight share one
  /// result. The callback must finish its protected local admission before
  /// returning, and must not run a pump or set a sync mode itself.
  Future<T> syncNow() {
    final existing = _manual;
    if (existing != null) return existing;
    _supersedeMaintenance();
    late final Future<T> call;
    call = _request(RuntimePublication.manual).whenComplete(() {
      if (identical(_manual, call)) _manual = null;
    });
    return _manual = call;
  }

  Future<T> _request(RuntimePublication reason) {
    if (_closed || _paused)
      return Future.error(StateError('No execution window'));
    if (reason != RuntimePublication.manual) {
      _cancelNotice();
      _dirty = false;
    }
    final generation = _generation;
    return _lane.run(() async {
      if (generation != _generation || _paused) {
        _dirty = true;
        throw StateError('Execution window changed before publication');
      }
      if (!_started && reason != RuntimePublication.reconcile) {
        throw StateError('Reconcile startup before publishing changes');
      }
      if (_started && !_policyReady) throw StateError('Network policy pending');
      return _run(reason, generation);
    });
  }

  Future<T> _run(RuntimePublication reason, int generation) async {
    final manual = reason == RuntimePublication.manual && !_automatic;
    if (manual) {
      _policyReady = false;
      _invalidate();
      await dispatcher._hold();
      if (_closed || _paused || generation != _generation) {
        throw StateError('Execution window changed before publication');
      }
    }
    late final T result;
    try {
      result = await _publish(reason);
    } catch (_) {
      if (manual && !_closed && generation == _generation) {
        // A failed business cut never opens CURRENT. The old policy still
        // bounds any ordinary work already accepted by the original store.
        _release();
      }
      rethrow;
    }
    final first = !_started;
    _started = true;
    if (!_closed) {
      _published.add((reason: reason, result: result));
      _invalidate();
    }
    if (_closed || _paused || generation != _generation) {
      if (manual)
        throw RuntimePublicationDeferred(
          result,
          StateError('Execution window changed'),
        );
      return result;
    }
    try {
      if (first) {
        _selectAutomatic();
        _release();
      } else if (manual) {
        if (_allowCurrent == null || _allowCurrent(result)) {
          dispatcher.selectSync(NativeSyncMode.current);
        }
        _release();
      } else {
        dispatcher.wake();
      }
    } catch (error) {
      // Never retry CURRENT: a second snapshot could include a later edit.
      throw RuntimePublicationDeferred(result, error);
    }
    return result;
  }

  void _release() {
    _policyReady = true;
    dispatcher._release();
    _invalidate();
  }

  void _selectAutomatic() => dispatcher.selectSync(
    _automatic ? NativeSyncMode.auto : NativeSyncMode.paused,
  );

  void _supersedeMaintenance() {
    _maintenanceEpoch++;
    dispatcher._notifyIdleWaiters();
  }

  /// For expendable work such as refreshing a discovery announcement. Leaves
  /// both pumps and the publisher available until an exclusive gap exists.
  /// False means the action never started: let the next normal notice retry it.
  /// Never await this from a publisher, pump, or another owner-lane callback.
  Future<bool> runDeferredMaintenance(Future<void> Function() action) async {
    final epoch = _maintenanceEpoch;
    bool eligible() =>
        !_closed &&
        !_paused &&
        _started &&
        _policyReady &&
        !dispatcher._closed &&
        dispatcher._policyReady &&
        !dispatcher._held &&
        _manual == null &&
        epoch == _maintenanceEpoch;

    while (eligible()) {
      if (dispatcher._borrowed) {
        await dispatcher._borrowReturned;
        continue;
      }
      var started = false;
      try {
        final result = await _lane.run<bool?>(() async {
          if (!eligible()) return false;
          // A borrow may have started while a publication owned the lane.
          // Never wait for it here: management must be able to cut in.
          if (!dispatcher._tryIdleFence()) return null;
          final generation = _generation;
          started = true;
          try {
            await action();
            return true;
          } finally {
            if (!_closed && generation == _generation) dispatcher._release();
          }
        });
        if (result != null) return result;
      } on StateError {
        // OwnerLane rejects queued callbacks on close. Propagate errors
        // thrown by an action which has actually acquired the handles.
        if (_closed && !started) return false;
        rethrow;
      }
    }
    return false;
  }

  /// Call once from the user action, outside a publisher, pump or management
  /// callback. Pass the displayed offer, not the next one in the queue.
  /// A direct retry can temporarily hide an otherwise valid offer. Wait for
  /// that retry without cancelling it or selecting a new CURRENT cutoff.
  Future<RuntimeRelayApproval> approveWhenIdle({
    required int token,
    required String batchId,
    required NativeDispatchTarget target,
  }) async {
    final epoch = _authorizationEpoch;
    final generation = _generation;
    bool interrupted() =>
        _closed ||
        _paused ||
        generation != _generation ||
        epoch != _authorizationEpoch ||
        dispatcher._closed ||
        dispatcher.store.isClosed;

    if (interrupted() || !_started || !_policyReady) {
      return RuntimeRelayApproval.interrupted;
    }
    if (!_core.supportsDispatchEvidence) return RuntimeRelayApproval.blocked;
    if (token <= 0 || batchId.isEmpty || target.deviceId.isEmpty) {
      return RuntimeRelayApproval.stale;
    }
    try {
      return await withDispatcherIdle(() async {
        if (interrupted()) return RuntimeRelayApproval.interrupted;
        if (!dispatcher._policyReady) return RuntimeRelayApproval.blocked;
        final store = dispatcher.store;
        final row = store.dispatchEvidence(batchId, target.deviceId);
        if (row == null ||
            !_sameSyncTarget(row, _scope, batchId, target) ||
            row.cancelled ||
            row.cancellationPending) {
          return RuntimeRelayApproval.stale;
        }
        // A verified direct receipt can supply the first replica ID for an
        // installation-only plan. Never relax an existing pin or a live grant.
        final delivered = row.stage != NativeBatchStage.queued;
        if (row.target.replicaId != target.replicaId &&
            (!delivered || target.replicaId != null)) {
          return RuntimeRelayApproval.stale;
        }
        if (delivered) return RuntimeRelayApproval.alreadyReceived;
        final offer = store.waitingSyncRelayDetails;
        if (offer == null ||
            offer.token != token ||
            offer.batchId != batchId ||
            offer.targetDeviceId != target.deviceId) {
          return RuntimeRelayApproval.stale;
        }
        if (row.activity != NativeDispatchActivity.relayOffer &&
            row.activity != NativeDispatchActivity.relayCapacity) {
          return RuntimeRelayApproval.blocked;
        }
        // No await from the scoped read to the native compare-and-consume.
        dispatcher._commitApproval(token);
        return RuntimeRelayApproval.approved;
      });
    } on GlobalSendNativeException catch (error) {
      if (error.callStatus == NativeCallStatus.noContent) {
        return RuntimeRelayApproval.stale;
      }
      rethrow;
    } on StateError {
      // A transition can invalidate queued management before its callback.
      if (interrupted()) return RuntimeRelayApproval.interrupted;
      rethrow;
    }
  }

  /// Drain both lanes for a temporary management or local transaction. No
  /// setSyncMode call: a prior CURRENT cutoff remains the original cutoff.
  /// Call from outside the publisher and pump, never from a borrowed worker.
  Future<R> withDispatcherIdle<R>(Future<R> Function() action) {
    _requireOpen();
    _supersedeMaintenance();
    final generation = _generation;
    return _lane.run(() async {
      final restore = _policyReady;
      _policyReady = false;
      _invalidate();
      await dispatcher._hold();
      if (_closed || generation != _generation) {
        throw StateError('Execution window changed before management');
      }
      try {
        return await action();
      } finally {
        if (!_closed && generation == _generation && restore) {
          _release();
        } else {
          _invalidate();
        }
      }
    });
  }

  /// Stop new general and file borrows before waiting for both current calls
  /// and any publication. A network notification alone cannot undo a pause.
  Future<void> pause() => _transition(paused: true);
  Future<void> resume({required bool allowAutomaticSync}) => _transition(
    paused: false,
    automatic: allowAutomaticSync,
    signal: NativeDispatchSignal.networkChanged,
  );
  Future<void> networkChanged({required bool allowAutomaticSync}) =>
      _transition(
        paused: _paused,
        automatic: allowAutomaticSync,
        signal: NativeDispatchSignal.networkChanged,
      );

  Future<void> _transition({
    required bool paused,
    bool? automatic,
    NativeDispatchSignal? signal,
  }) {
    _requireOpen();
    _supersedeMaintenance();
    final generation = ++_generation;
    _manual = null;
    _paused = paused;
    _policyReady = false;
    _automatic = automatic ?? _automatic;
    _cancelNotice();
    _invalidate();
    final drain = dispatcher._hold();
    return _lane.run(() async {
      await drain;
      if (_closed || generation != _generation) return;
      if (_paused || !_started) {
        dispatcher.selectSync(NativeSyncMode.paused);
      } else {
        _selectAutomatic();
      }
      if (signal != null) dispatcher.signal(signal);
      if (!_paused && _started) {
        _release();
        if (_dirty) notifyChanged();
      }
    });
  }

  Future<T> authorizationChanged() async {
    _requireOpen();
    if (_paused) throw StateError('No execution window');
    _authorizationEpoch++;
    await withDispatcherIdle(() async {
      dispatcher.signal(NativeDispatchSignal.authorizationChanged);
    });
    return reconcile();
  }

  void wake() {
    _requireOpen();
    dispatcher.wake();
  }

  /// Wait for all callbacks before closing borrowed store/center handles.
  Future<void> close() => _closing ??= _close();
  Future<void> _close() async {
    _closed = true;
    _supersedeMaintenance();
    _policyReady = false;
    _cancelNotice();
    try {
      await Future.wait([
        _subscription.cancel(),
        _lane.close(),
        dispatcher.close(),
        _index.idle,
      ]);
    } finally {
      _releaseOwner();
      unawaited(_published.close());
    }
  }
}
