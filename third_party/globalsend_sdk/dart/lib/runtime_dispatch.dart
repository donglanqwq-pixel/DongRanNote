part of 'globalsend_runtime.dart';

/// Coalesces notifications on the existing executor. A step returns the
/// native retryAfterMs: -1 sleeps without a timer, 0 yields the event loop.
/// Work and deadlines always come from the original dispatcher.
final class RuntimeDispatchLoop {
  RuntimeDispatchLoop({
    required this.step,
    required this.onError,
    this.onIdle,
    this.retryBusy = RuntimeApplications.busy,
    this.onBusy,
  });

  final Future<int> Function() step;
  final void Function(Object, StackTrace) onError;
  final Future<void> Function()? onIdle;
  final bool Function(Object) retryBusy;
  final void Function(Object)? onBusy;

  Future<void>? _running;
  Completer<void>? _wait;
  bool _again = false, _closed = false;
  bool get running => _running != null;
  bool get waiting => _wait != null;

  void wake() {
    if (_closed) return;
    _again = true;
    final wait = _wait;
    if (wait != null && !wait.isCompleted) wait.complete();
    _running ??= Future.microtask(_run).whenComplete(() {
      _running = null;
      if (_again) wake();
    });
  }

  Future<void> _run() async {
    try {
      while (!_closed) {
        _again = false;
        int delay;
        try {
          delay = await step();
        } catch (error) {
          if (_closed) break;
          if (!retryBusy(error)) rethrow;
          onBusy?.call(error);
          delay = 200;
        }
        if (_closed) break;
        if (_again) continue;
        if (delay < 0) break;
        final wait = _wait = Completer<void>();
        final timer = Timer(Duration(milliseconds: delay), () {
          if (!wait.isCompleted) wait.complete();
        });
        try {
          await wait.future;
        } finally {
          _wait = null;
          timer.cancel();
        }
      }
    } catch (error, stack) {
      if (!_closed) onError(error, stack);
    } finally {
      try {
        await onIdle?.call();
      } catch (error, stack) {
        if (!_closed) onError(error, stack);
      }
    }
  }

  /// Call without awaiting first if the host must also interrupt blocking I/O.
  Future<void> close() async {
    _closed = true;
    final wait = _wait;
    if (wait != null && !wait.isCompleted) wait.complete();
    await _running;
  }
}

extension RuntimeBatchRecovery on NativeBatchStore {
  /// Stable journal range. Empty physical pages can still have a successor.
  Iterable<NativeOutboundRecoveryEntry> outboundRange({
    int after = 0,
    int? through,
    bool pendingOnly = true,
    int pageSize = 64,
  }) sync* {
    final end = through ?? metadataSequence;
    if (after < 0 || end < after) throw ArgumentError('Invalid recovery range');
    while (after < end) {
      final page = recoveryOutbound(
        afterSequence: after,
        throughSequence: end,
        pendingOnly: pendingOnly,
        scanLimit: pageSize,
      );
      yield* page.entries;
      if (!page.hasMore) break;
      if (page.nextSequence <= after || page.nextSequence > end) {
        throw StateError('Invalid outbound recovery cursor');
      }
      after = page.nextSequence;
    }
  }
}

/// `sequence` is the original outbound declaration number, or null when
/// a relay offer is outside the recovery page. Identify it by `batchId` then.
typedef RuntimeTargetActivity = ({
  String batchId,
  int? sequence,
  NativeDispatchTarget target,
  NativeBatchStage stage,
  NativeDispatchActivity activity,
  bool approval,
  NativeDispatchEvidence? evidence,
});

typedef RuntimeDispatchScope = ({String instanceId, String groupId});

/// Fixed upper bound for declarations; each target's progress is read when
/// visited. Never hold a native query, lock or lease across a stalled reader.
Stream<NativeDispatchEvidence> _pendingDispatchEvidence({
  required NativeBatchStore store,
  required RuntimeDispatchScope scope,
  required String service,
  required void Function() requireLive,
  required int pageSize,
  bool singleTarget = false,
}) async* {
  RangeError.checkValueInInterval(pageSize, 1, 256, 'pageSize');
  requireLive();
  final end = store.metadataSequence;
  var cursor = 0;
  while (cursor < end) {
    requireLive();
    final page = store.recoveryOutbound(
      afterSequence: cursor,
      throughSequence: end,
      scanLimit: pageSize,
    );
    if (page.nextSequence <= cursor ||
        page.nextSequence > end ||
        page.hasMore != (page.nextSequence < end)) {
      throw StateError('Invalid dispatch recovery cursor');
    }
    for (final entry in page.entries) {
      if (singleTarget && entry.targets.length != 1) continue;
      for (final target in entry.targets) {
        requireLive();
        final row = store.dispatchEvidence(entry.batchId, target.deviceId);
        if (row == null ||
            row.service != service ||
            row.instanceId != scope.instanceId ||
            row.groupId != scope.groupId ||
            row.stage == NativeBatchStage.applied ||
            (row.cancelled && !row.cancellationPending))
          continue;
        yield row;
      }
    }
    cursor = page.nextSequence;
    if (page.hasMore) await Future<void>.delayed(Duration.zero);
  }
}

/// Supply only pending sync declarations from this owner. The approval
/// always names the original target, including offers outside the page.
({List<RuntimeTargetActivity> targets, int omitted, int? token})
runtimeSyncActivity({
  required GlobalSendNative core,
  required NativeBatchStore store,
  required List<NativeOutboundRecoveryEntry> batches,
  required bool canSend,
  RuntimeDispatchScope? scope,
  int limit = 3,
}) {
  if (limit < 1) throw ArgumentError.value(limit, 'limit');
  final detailed = core.supportsDispatchEvidence;
  final offer = canSend && core.abiVersion >= 0x0001007c
      ? store.waitingSyncRelayDetails
      : null;
  final legacy =
      canSend &&
      scope == null &&
      core.abiVersion >= 0x00010077 &&
      core.abiVersion < 0x0001007c;
  return _projectRuntimeActivity(
    batches: batches,
    offer: offer,
    readEvidence: detailed ? store.dispatchEvidence : null,
    legacyStore: detailed ? null : store,
    scope: scope,
    limit: limit,
    token: legacy ? store.waitingSyncRelay : null,
  );
}

typedef RuntimeSyncActivity = ({
  List<RuntimeTargetActivity> targets,
  int omitted,
  int? token,
});

/// Bounded read through a Java owner. The owner adds the original waiting
/// target to the same observation, including an offer beyond the preview.
Future<RuntimeSyncActivity?> runtimePlatformSyncActivity({
  required List<NativeOutboundRecoveryEntry> batches,
  required bool canSend,
  required RuntimeDispatchScope scope,
  required Future<Map<String, Object?>> Function(
    List<Map<String, String>> queries,
  )
  observe,
  int limit = 3,
}) async {
  RangeError.checkValueInInterval(limit, 1, 16, 'limit');
  final queries = <Map<String, String>>[];
  for (final complete in [false, true]) {
    for (final entry in batches) {
      for (final target in entry.targets) {
        if (queries.length >= limit) break;
        if (target.cancelled ||
            (target.stage == NativeBatchStage.applied) != complete)
          continue;
        queries.add({'batchId': entry.batchId, 'deviceId': target.deviceId});
      }
      if (queries.length >= limit) break;
    }
  }
  final page = await observe(queries);
  if (page.isEmpty) return null;
  final evidence = <(String, String), NativeDispatchEvidence>{};
  for (final bytes in (page['evidence'] as List).cast<Uint8List>()) {
    final row = NativeDispatchEvidence.decode(bytes);
    evidence[(row.batchId, row.target.deviceId)] = row;
  }
  final offer = !canSend || page['token'] == null
      ? null
      : (
          batchId: page['batch'] as String,
          targetDeviceId: page['device'] as String,
          token: page['token'] as int,
        );
  return _projectRuntimeActivity(
    batches: batches,
    scope: scope,
    limit: limit,
    offer: offer,
    readEvidence: (batch, device) => evidence[(batch, device)],
  );
}

RuntimeSyncActivity _projectRuntimeActivity({
  required List<NativeOutboundRecoveryEntry> batches,
  required ({String batchId, String targetDeviceId, int token})? offer,
  required NativeDispatchEvidence? Function(String, String)? readEvidence,
  required RuntimeDispatchScope? scope,
  required int limit,
  NativeBatchStore? legacyStore,
  int? token,
}) {
  final detailed = readEvidence != null;
  final rows = <RuntimeTargetActivity>[];
  final selected = <(String, String)>{};
  void add(
    String batch,
    String device,
    int? sequence, {
    bool approval = false,
  }) {
    if (selected.contains((batch, device))) return;
    final evidence = readEvidence?.call(batch, device);
    final plan = legacyStore?.dispatchPlan(batch);
    if ((evidence?.service ?? plan?.service) != 'syncBatch') return;
    if (scope != null &&
        ((evidence?.instanceId ?? plan?.instanceId) != scope.instanceId ||
            (evidence?.groupId ?? plan?.groupId) != scope.groupId))
      return;
    final target =
        evidence?.target ??
        plan?.targets.where((t) => t.deviceId == device).firstOrNull;
    if (target == null) return;
    final legacy = legacyStore?.progress(batch, device);
    final stage = evidence?.stage ?? legacy?.stage;
    if (stage == null || (evidence?.cancelled ?? legacy?.cancelled) != false)
      return;
    final activity =
        evidence?.activity ??
        switch (stage) {
          NativeBatchStage.queued =>
            approval
                ? NativeDispatchActivity.relayOffer
                : NativeDispatchActivity.queued,
          NativeBatchStage.received =>
            NativeDispatchActivity.awaitingApplication,
          NativeBatchStage.applied => NativeDispatchActivity.applied,
        };
    // A token can survive a fresh direct offer. Do not offer an action
    // while that installation is transferring, paused or waiting for a grant.
    final actionable =
        approval &&
        stage == NativeBatchStage.queued &&
        (activity == NativeDispatchActivity.relayOffer ||
            activity == NativeDispatchActivity.relayCapacity);
    if (actionable) token = offer!.token;
    selected.add((batch, device));
    rows.add((
      batchId: batch,
      // The evidence cursor advances on unrelated journal events. It must
      // never stand in for the declaration's stable number.
      sequence: sequence,
      target: target,
      stage: stage,
      activity: activity,
      approval: actionable,
      evidence: evidence,
    ));
  }

  if (offer != null) {
    final entry = batches.where((b) => b.batchId == offer.batchId).firstOrNull;
    add(offer.batchId, offer.targetDeviceId, entry?.sequence, approval: true);
  }
  // The existing page contains unfinished batches. A single batch may also
  // contain already-applied siblings; show those after outstanding targets.
  if (detailed) {
    for (final complete in [false, true]) {
      for (final batch in batches) {
        for (final t in batch.targets) {
          if (selected.length >= limit) break;
          if (t.cancelled || (t.stage == NativeBatchStage.applied) != complete)
            continue;
          add(batch.batchId, t.deviceId, batch.sequence);
        }
        if (selected.length >= limit) break;
      }
    }
  }
  final omitted = detailed
      ? batches.fold<int>(0, (count, batch) {
          return count +
              batch.targets
                  .where(
                    (target) =>
                        !target.cancelled &&
                        !selected.contains((batch.batchId, target.deviceId)),
                  )
                  .length;
        })
      : 0;

  return (targets: List.unmodifiable(rows), omitted: omitted, token: token);
}

/// Two borrowed execution opportunities, not two queues. General work always
/// goes through the native scheduler. Only explicitly admitted ordinary files
/// may also use the independent low-latency file pump.
final class RuntimeDispatcher {
  RuntimeDispatcher({
    required this.store,
    required this.general,
    required this.file,
    required this.onError,
    this.onReport,
  });

  factory RuntimeDispatcher.windows({
    required String library,
    required NativeBatchStore store,
    required NativeCenterClient center,
    required NativeDispatchOptions options,
    required String groupId,
    required bool restrictedRelay,
    required void Function(Object, StackTrace) onError,
    void Function(String? fileId, NativeDispatchReport report)? onReport,
  }) {
    final work = store.createDispatchWork(center: center);
    Future<NativeDispatchReport> run(String? request) =>
        _windowsStep(library, work, options, groupId, restrictedRelay, request);
    return RuntimeDispatcher(
      store: store,
      general: () => run(null),
      file: run,
      onError: onError,
      onReport: onReport,
    );
  }

  /// iOS/iPadOS, on the host's existing execution window. A restricted
  /// relay may open only the current installation's original Keychain key.
  /// Hosts using another signer must instead supply their own two workers.
  factory RuntimeDispatcher.apple({
    required NativeBatchStore store,
    required NativeCenterClient center,
    required NativeDispatchOptions options,
    required String groupId,
    required bool restrictedRelay,
    int? maxUploadChunks,
    required void Function(Object, StackTrace) onError,
    void Function(String? fileId, NativeDispatchReport report)? onReport,
  }) {
    if (!Platform.isIOS) throw const GlobalSendNativeException(4);
    if (maxUploadChunks != null) {
      if (!restrictedRelay) throw ArgumentError('Chunk cap requires relay');
      RangeError.checkValueInInterval(maxUploadChunks, 1, 32);
    }
    final core = GlobalSendNative.linked();
    if (!core.supportsAppleFileDispatch ||
        (restrictedRelay && !core.supportsAppleRestrictedRelay) ||
        (maxUploadChunks != null && !core.supportsAppleLimitedRelay)) {
      throw const GlobalSendNativeException(4);
    }
    String field(NativeCenterField name) {
      final bytes = center.copy(name);
      if (bytes == null || bytes.isEmpty)
        throw const GlobalSendNativeException(6);
      return utf8.decode(bytes);
    }

    final work = store.createDispatchWork(center: center);
    final signer = restrictedRelay
        ? (
            app: field(NativeCenterField.applicationId),
            installation: field(NativeCenterField.installationId),
          )
        : null;
    Future<NativeDispatchReport> run(String? request) =>
        _appleStep(work, options, groupId, signer, maxUploadChunks, request);
    return RuntimeDispatcher(
      store: store,
      general: () => run(null),
      file: run,
      onError: onError,
      onReport: onReport,
    );
  }

  final NativeBatchStore store;
  final Future<NativeDispatchReport> Function() general;
  final Future<NativeDispatchReport> Function(String requestId) file;
  final void Function(Object, StackTrace) onError;
  final void Function(String? fileId, NativeDispatchReport report)? onReport;
  final _clock = Stopwatch()..start();
  int? _authorizationChangedAtMs;
  final _due = <String, int>{};
  final _nearby = <NativeDiscoveryTarget>{};
  late final _regular = RuntimeDispatchLoop(step: _next, onError: onError);
  late final _files = RuntimeDispatchLoop(step: _nextFile, onError: onError);
  bool _closed = false;
  bool _bound = false;
  bool _held = false, _resumeRegular = false;
  bool _policyReady = true;
  String? _active;
  bool _fileDirectoryChanged = false;
  bool _generalBorrowed = false;
  Completer<void>? _idleNotice;
  bool get _borrowed => _generalBorrowed || _active != null;

  // A sleeping retry loop owns no native handles. Only wait on actual borrows,
  // never on its retry timer. A policy change can also invalidate the waiter.
  Future<void> get _borrowReturned =>
      (_idleNotice ??= Completer<void>()).future;

  void _notifyIdleWaiters() {
    final pending = _idleNotice;
    _idleNotice = null;
    pending?.complete();
    _flushNearby();
  }

  final _activity = StreamController<void>.broadcast();
  Stream<void> get changes => _activity.stream;

  void wake() {
    if (_held) {
      _resumeRegular = true;
    } else {
      _regular.wake();
    }
  }

  // No await between checking both borrows and fencing their next step.
  // A soft fence keeps an unexpired retry asleep.
  bool _tryIdleFence() {
    if (_borrowed || _held || _closed) return false;
    _held = true;
    return true;
  }

  /// Fence both lanes synchronously. Wake sleeping timers to drain them;
  /// preserve the native journal and the original file retry deadlines.
  Future<void> _hold() async {
    _held = true;
    _resumeRegular |= _regular.running;
    for (final loop in [_regular, _files]) {
      if (loop.running) loop.wake();
    }
    await Future.wait([?_regular._running, ?_files._running]);
  }

  void _release() {
    if (_closed) return;
    _held = false;
    _flushNearby();
    if (_resumeRegular) _regular.wake();
    _resumeRegular = false;
    if (_due.isNotEmpty) _files.wake();
  }

  /// Call after durable file admission and attachment publication.
  void fileReady(String requestId) {
    if (_closed || _active == requestId || _due.containsKey(requestId)) return;
    if (store.dispatchPlan(requestId)?.service != nativeFileTransferService) {
      throw ArgumentError('An admitted ordinary file request is required');
    }
    _due[requestId] = 0;
    if (!_held) _files.wake();
  }

  void signal(NativeDispatchSignal change) {
    if (_closed) return;
    store.signalDispatch(change);
    if (change != NativeDispatchSignal.reconciled) _nearby.clear();
    if (change == NativeDispatchSignal.authorizationChanged) {
      // Network changes clear native observations. The authorization signal
      // wakes denied tasks but retains their previous observations in 1.130.
      _authorizationChangedAtMs = _clock.elapsedMilliseconds;
    }
    _activity.add(null);
    wake();
    _retryFiles();
  }

  /// Same-network refresh of a known directory, not a change of transport
  /// or grants. The native store records the hint per original task while
  /// either worker is in flight. A file must not wait for a long sync.
  bool signalDirectoryRefreshed({
    required String instanceId,
    required String groupId,
  }) {
    if (_closed ||
        !store.signalDirectoryRefreshed(
          instanceId: instanceId,
          groupId: groupId,
        )) {
      return false;
    }
    if (_active != null) _fileDirectoryChanged = true;
    wake();
    _retryFiles();
    return true;
  }

  /// Pass only the result of receiveDiscoveryTarget. Coalesce notices while
  /// either pump owns its handle. Never fence a running transfer for a beacon.
  void signalNearby(NativeDiscoveryTarget target) {
    if (_closed ||
        (target.service != 'syncBatch' &&
            target.service != nativeFileTransferService))
      return;
    _nearby.add(target);
    _flushNearby();
  }

  void _flushNearby() {
    if (_nearby.isEmpty || _borrowed || _held || _closed || !_policyReady)
      return;
    final hints = _nearby.toList(growable: false);
    _nearby.clear();
    var matched = false, files = false;
    for (final hint in hints) {
      try {
        if (store.signalNearby(hint)) {
          matched = true;
          files |= hint.service == nativeFileTransferService;
        }
      } catch (error, stack) {
        onError(error, stack);
      }
    }
    if (matched) wake();
    if (files) _retryFiles();
  }

  void _retryFiles() {
    if (_due.isNotEmpty) {
      _due.updateAll((_, _) => 0);
      if (!_held) _files.wake();
    }
  }

  /// CURRENT takes the original tail exactly once. Notifications never
  /// repeat this call. A network transition must first re-evaluate policy.
  void selectSync(NativeSyncMode mode) {
    if (_closed) throw StateError('Dispatcher closed');
    // A BUSY mode change must not let a pending timer advance the old
    // policy. In particular never retry CURRENT with a newly expanded tail.
    _policyReady = false;
    store.setSyncMode(mode);
    if (mode == NativeSyncMode.paused) _nearby.clear();
    _policyReady = true;
    _activity.add(null);
    wake();
  }

  void approve(int displayedToken) {
    if (_closed || _held || !_policyReady) throw StateError('Sync unavailable');
    _commitApproval(displayedToken);
  }

  // Also called by the owning session after it has fenced both workers
  // and revalidated the original approval. A held wake runs on release.
  void _commitApproval(int displayedToken) {
    store.approveSyncRelay(displayedToken);
    _activity.add(null);
    wake();
  }

  Future<int> _next() async {
    if (_held) {
      _resumeRegular = true;
      return -1;
    }
    if (!_policyReady) return -1;
    _generalBorrowed = true;
    try {
      final report = await general();
      if (!_closed) _activity.add(null);
      if (!_closed) onReport?.call(null, report);
      return report.retryAfterMs;
    } finally {
      _generalBorrowed = false;
      if (!_borrowed) _notifyIdleWaiters();
    }
  }

  Future<int> _nextFile() async {
    if (_held) return -1;
    final now = _clock.elapsedMilliseconds;
    final key = _due.keys.where((id) => _due[id]! <= now).firstOrNull;
    if (key != null) {
      _due.remove(key);
      _active = key;
      try {
        final report = await file(key);
        if (!_closed) {
          _activity.add(null);
          if (report.retryAfterMs >= 0) {
            // The native report can predate a refresh that arrived while its
            // result was crossing the isolate/channel boundary. Recheck once;
            // native deadlines and grants still decide whether to send.
            _due[key] = _fileDirectoryChanged
                ? 0
                : _clock.elapsedMilliseconds + report.retryAfterMs;
          }
          onReport?.call(key, report);
        }
      } catch (error, stack) {
        if (!_closed) {
          if (RuntimeApplications.busy(error)) {
            _due[key] = _clock.elapsedMilliseconds + 200;
          } else {
            onError(error, stack);
          }
        }
      } finally {
        _active = null;
        _fileDirectoryChanged = false;
        if (!_borrowed) _notifyIdleWaiters();
      }
    }
    if (_due.isEmpty) return -1;
    final earliest = _due.values.reduce((a, b) => a < b ? a : b);
    final delay = earliest - _clock.elapsedMilliseconds;
    return delay > 0 ? delay : 0;
  }

  Future<void> close() async {
    _closed = true;
    _nearby.clear();
    _due.clear();
    await Future.wait([_regular.close(), _files.close()]);
    unawaited(_activity.close());
  }
}

Future<NativeDispatchReport> _appleStep(
  NativeDispatchWork work,
  NativeDispatchOptions options,
  String groupId,
  ({String app, String installation})? identity,
  int? chunks,
  String? request,
) => Isolate.run(() {
  final core = GlobalSendNative.linked();
  bool revoked(NativeLinkEndpoint peer) => core.peerDeniedForCenterWork(
    centerId: work.centerId,
    groupId: groupId,
    peer: peer,
  );
  NativeKeyStoreIdentity? key;
  Uint8List sign(Uint8List message) {
    final local = key ??= core.openKeyStoreIdentity(
      applicationId: identity!.app,
      installationId: identity.installation,
    );
    return local.sign(message);
  }

  try {
    if (request != null) {
      return core.pumpAppleFileDispatchWork(
        work,
        requestId: request,
        options: options,
        knownRevoked: revoked,
        signer: identity == null ? null : sign,
        maxUploadChunks: chunks,
      );
    }
    if (identity == null) {
      return core.pumpAppleBatchDispatchWork(
        work,
        options: options,
        knownRevoked: revoked,
      );
    }
    if (chunks != null) {
      return core.pumpAppleLimitedRelayBatchDispatchWork(
        work,
        options: options,
        knownRevoked: revoked,
        signer: sign,
        maxUploadChunks: chunks,
      );
    }
    return core.pumpAppleRestrictedRelayBatchDispatchWork(
      work,
      options: options,
      knownRevoked: revoked,
      signer: sign,
    );
  } finally {
    key?.close();
  }
});

Future<NativeDispatchReport> _windowsStep(
  String library,
  NativeDispatchWork work,
  NativeDispatchOptions options,
  String groupId,
  bool relay,
  String? request,
) => Isolate.run(() {
  final core = GlobalSendNative.open(library);
  bool revoked(NativeLinkEndpoint peer) => core.peerDeniedForCenterWork(
    centerId: work.centerId,
    groupId: groupId,
    peer: peer,
  );
  if (request == null) {
    return core.pumpDispatchWindowsWork(
      work,
      options: options,
      knownRevoked: revoked,
      restrictedRelay: relay,
    );
  }
  return core.pumpFileDispatchWindowsWork(
    work,
    requestId: request,
    options: options,
    knownRevoked: revoked,
    restrictedRelay: relay,
  );
});

typedef RuntimePendingView = ({
  List<NativeOutboundRecoveryEntry> entries,
  bool hasMore,
  bool awaitingConfirmation,
});

/// Disposable range projection shared by native and platform-owned stores.
/// State is committed only after every page succeeds. It is not a durable cursor.
final class _RuntimePendingRanges {
  _RuntimePendingRanges(this.pageSize, this.window) {
    RangeError.checkValueInInterval(pageSize, 1, 256, 'pageSize');
    if (window < 1) throw ArgumentError.value(window, 'window');
  }
  final int pageSize, window;
  int cursor = 0, through = -1;
  RuntimePendingView? last;

  Future<RuntimePendingView> read(
    Future<NativeMetadataPage<NativeOutboundRecoveryEntry>> Function(
      int after,
      int? through,
    )
    fetch,
    void Function() checkActive,
  ) async {
    checkActive();
    // Even an unchanged platform journal must supply a fresh transport snapshot.
    final first = await fetch(cursor, null);
    checkActive();
    final end = first.throughSequence;
    if (end < cursor || end < through) {
      throw StateError('Outbound journal changed identity');
    }
    void validate(
      NativeMetadataPage<NativeOutboundRecoveryEntry> page,
      int after,
      int bound,
    ) {
      if (page.throughSequence != bound ||
          page.nextSequence < after ||
          page.nextSequence > bound ||
          page.hasMore != (page.nextSequence < bound) ||
          (after < bound && page.nextSequence == after)) {
        throw StateError('Invalid outbound cursor');
      }
      var sequence = after;
      for (final row in page.entries) {
        if (row.sequence <= sequence || row.sequence > page.nextSequence) {
          throw StateError('Invalid outbound entry sequence');
        }
        sequence = row.sequence;
      }
    }

    validate(first, cursor, end);
    if (through == end && last != null) return last!;
    if (first.hasMore) {
      await Future<void>.delayed(Duration.zero);
      checkActive();
    }
    final entries = <NativeOutboundRecoveryEntry>[];
    Future<int> page(int after, int bound) async {
      checkActive();
      final result = await fetch(after, bound);
      checkActive();
      validate(result, after, bound);
      entries.addAll(result.entries);
      await Future<void>.delayed(Duration.zero);
      checkActive();
      return result.nextSequence;
    }

    // Only ranges containing previously unfinished declarations need revisiting.
    // Do not walk the completed gap between an old pending item and the tail.
    var visited = 0;
    for (final row in last?.entries ?? const <NativeOutboundRecoveryEntry>[]) {
      if (row.sequence <= visited) continue;
      final upper = row.sequence + pageSize - 1;
      visited = await page(row.sequence - 1, upper < cursor ? upper : cursor);
    }
    var next = cursor;
    if (next < end && entries.length < window) {
      entries.addAll(first.entries);
      next = first.nextSequence;
    }
    while (next < end && entries.length < window) {
      next = await page(next, end);
    }
    checkActive();
    final view = (
      entries: List<NativeOutboundRecoveryEntry>.unmodifiable(entries),
      hasMore: next < end,
      awaitingConfirmation: entries.any(
        (e) => e.targets.any(
          (t) => !t.cancelled && t.stage == NativeBatchStage.received,
        ),
      ),
    );
    cursor = next;
    through = end;
    return last = view;
  }
}

/// Disposable projection on one open store. Never advances a durable cursor.
/// Revisit unfinished declarations only, then scan the newly appended range.
final class RuntimePendingIndex {
  RuntimePendingIndex(
    this.store, {
    this.pageSize = 64,
    this.window = 64,
    this.service,
    this.scope,
  }) : _ranges = _RuntimePendingRanges(pageSize, window);

  final NativeBatchStore store;
  final int pageSize, window;
  final String? service;
  final RuntimeDispatchScope? scope;
  final _RuntimePendingRanges _ranges;
  Future<RuntimePendingView>? _reading;

  Future<void> get idle async {
    await _reading?.then<void>((_) {}, onError: (Object _, StackTrace _) {});
  }

  Future<RuntimePendingView> read() =>
      _reading ??= _read().whenComplete(() => _reading = null);

  Future<RuntimePendingView> _read() async {
    final end = store.metadataSequence;
    if (end < _ranges.cursor || end < _ranges.through) {
      throw StateError('Outbound journal changed identity');
    }
    if (_ranges.through == end && _ranges.last != null) return _ranges.last!;
    return _ranges.read((after, through) async {
      final page = store.recoveryOutbound(
        afterSequence: after,
        throughSequence: through ?? end,
        scanLimit: pageSize,
      );
      final entries = page.entries
          .where((row) {
            if (service == null && scope == null) return true;
            final plan = store.dispatchPlan(row.batchId);
            return plan != null &&
                (service == null || plan.service == service) &&
                (scope == null ||
                    (plan.instanceId == scope!.instanceId &&
                        plan.groupId == scope!.groupId));
          })
          .toList(growable: false);
      return NativeMetadataPage(
        entries,
        page.nextSequence,
        page.throughSequence,
        page.hasMore,
      );
    }, () {});
  }
}

/// Read-only pending projection for an existing platform store owner.
/// The first fetch of EACH read has a null through bound: return a current
/// transport snapshot and its first recovery page, starting at `after`. Later
/// fetches must use exactly the supplied bound. Pages are limited by scanned
/// journal events, with the same [pageSize] as the platform recovery callback.
/// Bind one index to one open store; [checkActive] must reject replaced owners.
/// Concurrent reads serialize; each receives its own fresh snapshot callback.
final class RuntimePlatformPendingIndex {
  RuntimePlatformPendingIndex({
    this.pageSize = 256,
    this.window = 64,
    void Function()? checkActive,
  }) : _checkActive = checkActive,
       _ranges = _RuntimePendingRanges(pageSize, window);

  final int pageSize, window;
  final void Function()? _checkActive;
  final _RuntimePendingRanges _ranges;
  Future<void> _tail = Future.value();
  bool _closed = false;

  void _check() {
    if (_closed) throw StateError('Pending index closed');
    _checkActive?.call();
  }

  Future<RuntimePendingView> read(
    Future<NativeMetadataPage<NativeOutboundRecoveryEntry>> Function(
      int after,
      int? through,
    )
    fetch,
  ) {
    final result = _tail.then((_) {
      _check();
      return _ranges.read(fetch, _check);
    });
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  Future<void> get idle => _tail;

  /// Reject queued reads, wait for the current callback, and discard its result.
  Future<void> close() {
    _closed = true;
    return idle;
  }
}

enum RuntimeFolderStep { stage, dispatch, history }

/// A folder's watcher, native admission, dispatch and bounded history
/// maintenance share one execution opportunity. Every successful rescan gets
/// a dispatch opportunity, even after an otherwise idle APPLIED report.
final class RuntimeFolderLoop {
  RuntimeFolderLoop({
    required this.stage,
    required this.dispatch,
    required this.retain,
    required this.onError,
  });
  final Future<({bool rescan, bool deferred})> Function() stage;
  final Future<NativeDispatchReport> Function()? dispatch;
  final Future<bool> Function()? retain;
  final void Function(RuntimeFolderStep, Object, StackTrace) onError;
  final _clock = Stopwatch()..start();
  bool _scan = false,
      _pump = false,
      _history = false,
      _deferred = false,
      _closed = false;
  int? _due;
  RuntimeFolderStep _step = RuntimeFolderStep.stage;
  late final _loop = RuntimeDispatchLoop(
    step: _turn,
    onBusy: (_) {
      switch (_step) {
        case RuntimeFolderStep.stage:
          _scan = true;
        case RuntimeFolderStep.dispatch:
          _pump = true;
        case RuntimeFolderStep.history:
          _history = true;
      }
    },
    onError: (e, s) => onError(_step, e, s),
  );
  bool get deferred => _deferred;
  bool get waitingForNetworkRetry => _due != null;

  void request({bool scan = false}) {
    if (_closed) return;
    _scan |= scan;
    _pump = dispatch != null;
    _loop.wake();
  }

  Future<int> _turn() async {
    if (_scan) {
      _step = RuntimeFolderStep.stage;
      _scan = false;
      final result = await stage();
      _deferred = result.deferred;
      _scan |= result.rescan;
      _history = retain != null;
      _pump = dispatch != null;
    }
    if (_closed) return -1;
    if (_pump || (_due != null && _clock.elapsedMilliseconds >= _due!)) {
      _step = RuntimeFolderStep.dispatch;
      _pump = false;
      _due = null;
      final result = await dispatch!();
      if (_closed) return -1;
      if (_deferred &&
          result.attempted &&
          result.transportStatus == NativeCallStatus.ok.index &&
          result.peerStatus == NativeBatchNetworkStatus.applied.index + 1) {
        _scan = true;
      }
      if (result.retryAfterMs >= 0)
        _due = _clock.elapsedMilliseconds + result.retryAfterMs;
    }
    if (!_closed && !_scan && _history) {
      _step = RuntimeFolderStep.history;
      _history = false;
      try {
        _history = await retain!();
      } catch (error, stack) {
        if (RuntimeApplications.busy(error)) rethrow;
        // A failed retention pass must not drop the network deadline.
        if (!_closed) onError(_step, error, stack);
      }
    }
    if (_scan || _pump || _history) return 0;
    if (_due == null) return -1;
    final delay = _due! - _clock.elapsedMilliseconds;
    return delay > 0 ? delay : 0;
  }

  Future<void> close() {
    _closed = true;
    return _loop.close();
  }
}
