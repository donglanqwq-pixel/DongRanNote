part of 'globalsend_runtime.dart';

typedef RuntimeFolderDelivery = ({String space, String replica, String batch});
typedef RuntimeFolderApplication = ({int status, int? writtenAt});

final class _FolderApplyLane {
  // IDs only: the original SDK inbox remains the durable source of truth.
  final pending = <RuntimeFolderDelivery>{};
  final firstAttempt = Completer<void>();
  Future<void>? running;
  bool waiting = false;
  Timer? timer;
  Completer<void>? retry;

  void resume() {
    final next = retry;
    retry = null;
    timer?.cancel();
    timer = null;
    next?.complete();
  }

  Future<void> pause() {
    final delay = retry = Completer<void>();
    timer = Timer(const Duration(milliseconds: 150), resume);
    return delay.future;
  }
}

typedef RuntimeFolderWork = ({
  NativeDispatchWork dispatch,
  NativeFolderWatchWork watch,
});

/// Each space has its own ordered retry stream. Only a native attempt borrows
/// the shared history lane; a blocked directory never monopolizes the worker.
final class RuntimeFolderInbox {
  RuntimeFolderInbox({
    required this.apply,
    required this.checkActive,
    required this.onWaiting,
    required this.onApplied,
    required this.onError,
  });

  final Future<List<RuntimeFolderApplication>> Function(
    String space,
    List<RuntimeFolderDelivery> batches,
  )
  apply;
  final void Function() checkActive;
  final void Function(Set<String> spaces) onWaiting;
  final void Function(String space, int writtenAt) onApplied;
  final void Function(Object, StackTrace) onError;
  final _owner = RuntimeOwnerLane();
  final _lanes = <String, _FolderApplyLane>{};
  bool _closed = false;

  Future<T> history<T>(Future<T> Function() work) => _owner.run(() {
    checkActive();
    return work();
  });

  Future<void> recover(
    String space,
    NativeBatchStore store, {
    int pageSize = 64,
  }) async {
    RangeError.checkValueInInterval(pageSize, 1, 256, 'pageSize');
    if (_closed) return;
    checkActive();
    final end = store.metadataSequence;
    var after = 0;
    while (!_closed && after < end) {
      checkActive();
      final page = store.recoveryInbound(
        afterSequence: after,
        throughSequence: end,
        scanLimit: pageSize,
      );
      if (page.throughSequence != end ||
          page.nextSequence <= after ||
          page.nextSequence > end ||
          page.hasMore != (page.nextSequence < end)) {
        throw StateError('Invalid folder recovery cursor');
      }
      if (page.entries.isNotEmpty) {
        await receive([
          for (final row in page.entries)
            (space: space, replica: row.sourceReplicaId, batch: row.batchId),
        ]);
      }
      after = page.nextSequence;
      if (page.hasMore) await Future<void>.delayed(Duration.zero);
    }
  }

  /// Completes after a first opportunity for this space. The native journal
  /// remains authoritative; this future is never a receipt.
  Future<void> receive(List<RuntimeFolderDelivery> batches) {
    if (_closed || batches.isEmpty) return Future.value();
    final space = batches.first.space;
    if (batches.any((item) => item.space != space)) {
      throw ArgumentError('Mixed folder delivery scopes');
    }
    final lane = _lanes.putIfAbsent(space, _FolderApplyLane.new);
    lane.pending.addAll(batches);
    lane.running ??= _drain(space, lane);
    return lane.firstAttempt.future;
  }

  void _waiting() => onWaiting(
    Set.unmodifiable({
      for (final entry in _lanes.entries)
        if (entry.value.waiting) entry.key,
    }),
  );

  Future<void> _drain(String space, _FolderApplyLane lane) async {
    try {
      while (!_closed && lane.pending.isNotEmpty) {
        final pending = lane.pending.take(64).toList(growable: false);
        List<RuntimeFolderApplication> outcomes;
        try {
          outcomes = await history(() => apply(space, pending));
        } catch (e) {
          if (!RuntimeApplications.busy(e)) rethrow;
          outcomes = [(status: NativeCallStatus.busy.index, writtenAt: null)];
        }
        if (_closed) break;
        if (outcomes.isEmpty ||
            outcomes.length > pending.length ||
            (outcomes.length < pending.length &&
                outcomes.last.status != NativeCallStatus.busy.index)) {
          throw StateError('Missing folder apply outcome');
        }
        lane.waiting = false;
        int? latestWrite;
        for (var index = 0; index < outcomes.length; index++) {
          final (:status, :writtenAt) = outcomes[index];
          if (status == NativeCallStatus.busy.index) {
            lane.waiting = true;
            break;
          }
          lane.pending.remove(pending[index]);
          if (writtenAt != null) latestWrite = writtenAt;
          if (status != NativeCallStatus.ok.index &&
              status != NativeCallStatus.authenticationFailed.index) {
            onError(GlobalSendNativeException(status), StackTrace.current);
          }
        }
        if (latestWrite != null) onApplied(space, latestWrite);
        _waiting();
        if (!lane.firstAttempt.isCompleted) lane.firstAttempt.complete();
        if (!_closed && lane.waiting) {
          await lane.pause();
        }
      }
    } catch (error, stack) {
      if (!_closed) onError(error, stack);
    } finally {
      _lanes.remove(space);
      if (!lane.firstAttempt.isCompleted) lane.firstAttempt.complete();
      _waiting();
    }
  }

  void stopAccepting() {
    _closed = true;
    for (final lane in _lanes.values) {
      lane.resume();
    }
  }

  Future<void> close() async {
    stopAccepting();
    await Future.wait([
      _owner.close(),
      for (final lane in _lanes.values) lane.running!,
    ]);
  }
}

Future<List<RuntimeFolderApplication>> applyRuntimeWindowsFolders(
  String library,
  String group,
  List<RuntimeFolderDelivery> batches,
  RuntimeFolderWork work,
) => Isolate.run(() {
  final sdk = GlobalSendNative.open(library);
  bool revoked(NativeLinkEndpoint peer) => sdk.peerDeniedForCenterWork(
    centerId: work.dispatch.centerId,
    groupId: group,
    peer: peer,
  );
  RuntimeFolderApplication apply(RuntimeFolderDelivery batch) {
    try {
      final first = sdk.applyReceivedWindowsFolderWorkObserved(
        work.dispatch,
        watch: work.watch,
        groupId: group,
        sourceReplicaId: batch.replica,
        batchId: batch.batch,
        knownRevoked: revoked,
      );
      return (
        status: NativeCallStatus.ok.index,
        writtenAt: first == true ? DateTime.now().millisecondsSinceEpoch : null,
      );
    } on GlobalSendNativeException catch (error) {
      return (status: error.status, writtenAt: null);
    }
  }

  final statuses = <RuntimeFolderApplication>[];
  for (final batch in batches) {
    final result = apply(batch);
    statuses.add(result);
    if (result.status == NativeCallStatus.busy.index) break;
  }
  return statuses;
});

// A journal page is limited by scanned events, not by pending batches.
// Keep the cursor on the open store, never on a reusable path/space ID.
typedef FolderPendingPage = ({
  int count,
  bool awaitingConfirmation,
  int next,
  int through,
  bool more,
});

final class FolderPending {
  int _settledThrough = 0;

  Future<Map<String, Object?>> read(
    Future<FolderPendingPage> Function(int after, int? through) fetch,
  ) async {
    var after = _settledThrough;
    int? through;
    var count = 0;
    var awaitingConfirmation = false;
    while (true) {
      final page = await fetch(after, through);
      through ??= page.through;
      if (page.through != through ||
          page.next < after ||
          page.next > through ||
          page.more != (page.next < through) ||
          (page.more && page.next == after)) {
        throw StateError('同步队列读取中断');
      }
      count += page.count;
      // A retry can fail after RECEIVED. Only a durable APPLIED or cancellation
      // clears the need for confirmation, even across a process restart.
      awaitingConfirmation |= page.awaitingConfirmation;
      // Only applied or cancelled batches are terminal. Never skip a
      // pending page on the next poll, even if later pages are empty.
      if (count == 0) _settledThrough = page.next;
      if (!page.more || count >= 64) {
        return {
          'pendingCount': count,
          'morePending': page.more,
          'awaitingConfirmation': awaitingConfirmation,
        };
      }
      after = page.next;
      await Future<void>.delayed(Duration.zero);
    }
  }
}

/// Stable fields for native-platform activity bridges and command consumers.
Map<String, Object?> runtimeFolderActivityFields(
  RuntimeSyncActivity preview,
  String Function(String) deviceName, {
  RuntimeDispatchScope? scope,
}) {
  Map<String, int> routeFields(RuntimeTargetActivity row) {
    if (scope == null || row.stage != NativeBatchStage.queued ||
        row.activity != NativeDispatchActivity.relayOffer) {
      return const {};
    }
    final facts = RuntimeTargetReachability.evaluate(
      scope: scope,
      batchId: row.batchId,
      target: row.target,
      evidence: row.evidence,
    );
    return {
      if (facts.servicePausedValidFor case final lifetime?)
        'syncPausedForMs': lifetime.inMilliseconds,
      if (facts.relayAvailableValidFor case final lifetime?)
        'syncRelayAvailableForMs': lifetime.inMilliseconds,
    };
  }

  return {
    'dispatchTargets': [
      for (final row in preview.targets)
        {
          'batchId': row.batchId,
          'sequence': row.sequence,
          'deviceId': row.target.deviceId,
          'deviceName': deviceName(row.target.deviceId),
          'applicationId': row.target.applicationId,
          'installationId': row.target.installationId,
          'spaceId': row.target.spaceId,
          'stage': row.stage.name,
          'activity': row.activity.name,
          'approval': row.approval,
          ...routeFields(row),
        },
    ],
    'omittedTargets': preview.omitted,
    'relayToken': preview.token,
  };
}
