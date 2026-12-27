part of 'globalsend_runtime.dart';

typedef RuntimeDelivery = ({String sourceReplicaId, String batchId});

/// One existing business writer, one scope (including installation, space
/// and epoch). Only wakeups live here; the native inbound journal survives
/// shutdown. A BUSY attempt releases the writer before its next deadline.
final class RuntimeApplications {
  RuntimeApplications({
    required this.apply,
    required this.publish,
    this.beforeApply,
  });

  final Future<NativeBatchBusinessReceipt?> Function(String, String) apply;
  final Future<void> Function(NativeBatchBusinessReceipt) publish;
  final Future<void> Function()? beforeApply;
  final _pending = <RuntimeDelivery, _ApplicationWake>{};
  Future<void> _tail = Future.value();
  bool _stopped = false;

  static bool busy(Object error) => switch (error) {
    GlobalSendNativeException e => e.callStatus == NativeCallStatus.busy,
    NativeCenterException e => e.callStatus == NativeCallStatus.busy,
    _ => false,
  };

  Future<void> enqueue(String sourceReplicaId, String batchId) {
    if (_stopped) return Future.value();
    final key = (sourceReplicaId: sourceReplicaId, batchId: batchId);
    final current = _pending[key];
    if (current != null) return current.done.future;
    final wake = _pending[key] = _ApplicationWake();
    _schedule(key, wake);
    return wake.done.future;
  }

  void _schedule(RuntimeDelivery key, _ApplicationWake wake) {
    _tail = _tail.then((_) async {
      if (_stopped) return;
      try {
        await beforeApply?.call();
        if (_stopped) return;
        final proof = await apply(key.sourceReplicaId, key.batchId);
        if (_stopped) return;
        if (proof != null) {
          if (proof.key.sourceReplicaId != key.sourceReplicaId ||
              proof.key.batchId != key.batchId) {
            throw StateError('Mismatched business receipt');
          }
          await publish(proof);
        }
        _pending.remove(key);
        wake.done.complete();
      } catch (error, stack) {
        if (_stopped) return;
        if (busy(error)) {
          wake.timer = Timer(Duration(milliseconds: wake.delayMs), () {
            if (!_stopped) _schedule(key, wake);
          });
          if (wake.delayMs < 800) wake.delayMs *= 2;
        } else {
          _pending.remove(key);
          wake.done.completeError(error, stack);
        }
      }
    });
  }

  /// Return all outstanding leases before the host closes its store.
  Future<void> stop() async {
    _stopped = true;
    for (final wake in _pending.values) {
      wake.timer?.cancel();
    }
    await _tail;
    for (final wake in _pending.values) {
      wake.done.complete();
    }
    _pending.clear();
  }
}

final class _ApplicationWake {
  final done = Completer<void>();
  Timer? timer;
  int delayMs = 50;
}

/// The existing application is the only business writer. The native store
/// owns the inbound declarations, intents, content and confirmation records.
/// Apply only authorized sources. A changed epoch requires rebinding.
final class RuntimeObjectInbox {
  RuntimeObjectInbox({
    required this.store,
    required this.instanceId,
    required this.groupId,
    required this.epoch,
    required this.business,
    required this.requireAuthorized,
    required this.publish,
  }) {
    if (store.owner == null ||
        store.owner!.spaceId == nativeFileInboxSpace ||
        instanceId.isEmpty ||
        groupId.isEmpty ||
        epoch.isEmpty) {
      throw ArgumentError(
        'Object inbox requires an owned, scoped provider store',
      );
    }
  }
  final NativeBatchStore store;
  final String instanceId, groupId, epoch;
  final NativeBatchBusinessReplica business;
  final void Function(NativeInboundBatchSource source) requireAuthorized;
  final Future<void> Function(NativeBatchBusinessReceipt receipt) publish;
  late final _lane = RuntimeApplications(apply: _apply, publish: publish);
  bool _closed = false;

  Future<NativeBatchBusinessReceipt?> _apply(
    String replica,
    String batch,
  ) async {
    final source = store.inboundSource(
      sourceReplicaId: replica,
      batchId: batch,
    );
    if (source == null ||
        source.groupId != groupId ||
        source.instanceId != instanceId ||
        source.replicaId != replica ||
        source.batchId != batch) {
      throw const GlobalSendNativeException(14);
    }
    void check() {
      if (_closed) throw const GlobalSendNativeException(10);
      requireAuthorized(source);
    }

    check();
    final result = await store.applyReceivedBatch(
      sourceReplicaId: replica,
      batchId: batch,
      business: _CurrentBusiness(business, epoch, check),
    );
    if (result == null) throw const GlobalSendNativeException(20);
    return result;
  }

  /// Queue after the listener has released its native callback. A business
  /// dependency or conflict must be resolved by the business adapter before
  /// returning a proof, not by skipping the missing predecessor.
  Future<void> received(String sourceReplicaId, String batchId) =>
      _lane.enqueue(sourceReplicaId, batchId);

  Future<void> recover({
    required void Function(NativeInboundRecoveryEntry, Object, StackTrace)
    onDeferred,
    // All fixed-tail pages have had a turn. BUSY retries may still be pending.
    void Function()? onScanned,
    int pageSize = 64,
  }) async {
    if (_closed) return;
    final end = store.metadataSequence;
    var after = 0;
    final outstanding = <Future<void>>{};
    (Object, StackTrace)? handlerFailure;
    void checkHandler() {
      final failure = handlerFailure;
      if (failure != null) Error.throwWithStackTrace(failure.$1, failure.$2);
    }

    while (!_closed && after < end) {
      final page = store.recoveryInbound(
        afterSequence: after,
        throughSequence: end,
        scanLimit: pageSize,
      );
      if (page.nextSequence <= after ||
          page.nextSequence > end ||
          page.hasMore != (page.nextSequence < end))
        throw StateError('Invalid inbound cursor');
      for (final row in page.entries) {
        late final Future<void> pending;
        pending = received(row.sourceReplicaId, row.batchId)
            .catchError((Object error, StackTrace trace) {
              try {
                onDeferred(row, error, trace);
              } catch (e, s) {
                handlerFailure ??= (e, s);
              }
            })
            .whenComplete(() => outstanding.remove(pending));
        outstanding.add(pending);
      }
      // Wait for one attempt per item, not for a BUSY item's future retry.
      // Otherwise an unrelated delivery on the next page can starve.
      await _lane._tail;
      checkHandler();
      after = page.nextSequence;
      if (page.hasMore) await Future<void>.delayed(Duration.zero);
    }
    if (!_closed) onScanned?.call();
    await Future.wait(outstanding);
    checkHandler();
  }

  Future<void> close() {
    _closed = true;
    return _lane.stop();
  }
}

final class _CurrentBusiness implements NativeBatchBusinessReplica {
  _CurrentBusiness(this.delegate, this.epoch, this.check);
  final NativeBatchBusinessReplica delegate;
  final String epoch;
  final void Function() check;
  @override
  Future<String> currentEpoch() async {
    if (await delegate.currentEpoch() != epoch)
      throw const GlobalSendNativeException(20);
    check();
    return epoch;
  }

  @override
  Future<NativeBatchBusinessReceipt?> lookup(NativeBatchApplicationKey key) {
    check();
    return delegate.lookup(key);
  }

  @override
  Future<void> applyOnce(NativeBatchApplication application) async {
    await currentEpoch();
    // The implementation must recheck epoch and versions inside its commit.
    return delegate.applyOnce(application);
  }
}
