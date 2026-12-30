part of 'globalsend_runtime.dart';

typedef RuntimeFolderIdentity = ({
  String instanceId,
  String groupId,
  String applicationId,
  String installationId,
  String replicaId,
});

typedef _FolderSenderWork = ({
  String library,
  RuntimeFolderIdentity scope,
  String spaceId,
  List<NativeFolderDispatchTarget> targets,
  int budgetBytes,
  NativeFolderWatchWork watch,
  NativeDispatchWork? dispatch,
  NativeBatchAttachmentServiceWork? attachment,
  int attachmentPort,
});
typedef _FolderWaitCommand = ({
  bool watching,
  _FolderSenderWork work,
  SendPort reply,
});
typedef _FolderWaitResult = ({bool dirty, int? status, String? failure});

/// One event loop for one folder. The local watcher needs no send target.
/// The native queue owns target binding, content custody, retry and receipts.
base class RuntimeWindowsFolderSender {
  RuntimeWindowsFolderSender({
    required GlobalSendNative core,
    required NativeCenterClient center,
    required this.store,
    required NativeWindowsFolderWatch watch,
    required String library,
    required RuntimeFolderIdentity scope,
    required String spaceId,
    required List<NativeFolderDispatchTarget> targets,
    required bool syncDeletes,
    required int auditMinutes,
    required int historyBudgetBytes,
    this.diagnostics = false,
    this.foreground = true,
    required String? address,
    required this.report,
    required this.onHistoryCapacityChanged,
    required this.onConfirmed,
  }) : _syncDeletes = syncDeletes,
       _retainHistory = core.supportsWindowsObservedHistory,
       _auditMinutes = auditMinutes {
    if (auditMinutes < 1 ||
        historyBudgetBytes < 1 ||
        targets.any(
          (t) =>
              t.instanceId != scope.instanceId ||
              t.groupId != scope.groupId ||
              t.spaceId != spaceId,
        )) {
      throw ArgumentError('Invalid folder policy or mismatched target');
    }
    final listener = address == null || targets.isEmpty
        ? null
        : core.openWindowsBatchListener(bindAddress: address);
    try {
      store.setAuthorizationRevalidation(true);
      _work = (
        library: library,
        scope: scope,
        spaceId: spaceId,
        targets: List.unmodifiable(targets),
        budgetBytes: historyBudgetBytes,
        watch: watch.toWork(),
        dispatch: listener == null
            ? null
            : store.createDispatchWork(center: center),
        attachment: listener?.createAttachmentServiceWork(
          center: center,
          store: store,
          groupId: scope.groupId,
        ),
        attachmentPort: listener?.port ?? 0,
      );
      _listener = listener;
    } catch (_) {
      listener?.close();
      rethrow;
    }
    _watching = _wait(watching: true);
    _serving = listener == null ? null : _wait(watching: false);
    _request(scan: true);
  }

  final NativeBatchStore store;
  final void Function(Object, StackTrace) report;
  final void Function(bool) onHistoryCapacityChanged;
  final bool _retainHistory;
  bool _historyAtCapacity = false;
  late final _FolderSenderWork _work;
  late final NativeWindowsBatchListener? _listener;
  late final Future<void> _watching;
  late final Future<void>? _serving;
  bool get canSend => _work.dispatch != null;
  int? get attachmentPortForTesting => _stopping ? null : _listener?.port;
  NativeDispatchReport? _debugDispatch;
  Map<String, Object?>? _debugFailure;
  late final _debugAttempts = <String, (int, int)>{};
  Map<String, Object?> get dispatchDiagnosticsForTesting {
    final state = _debugDispatch;
    return {
      'canSend': canSend,
      'stopping': _stopping,
      'attempts': {
        for (final entry in _debugAttempts.entries)
          entry.key: {'count': entry.value.$1, 'ms': entry.value.$2},
      },
      'report': state == null
          ? null
          : {
              'attempted': state.attempted,
              'transportStatus': state.transportStatus,
              'peerStatus': state.peerStatus,
              'directoryCacheStatus': state.directoryCacheStatus,
              'retryAfterMs': state.retryAfterMs,
              'waitingAuthorization': state.waitingAuthorization,
              'waitingRecovery': state.waitingRecovery,
              'unplanned': state.unplanned,
              'moreToScan': state.moreToScan,
            },
      'exception': _debugFailure == null
          ? null
          : Map<String, Object?>.from(_debugFailure!),
    };
  }

  void _recordDebugFailure(Object error, String activity) {
    if (!diagnostics) return;
    _debugFailure = {
      'activity': activity,
      'type': error.runtimeType.toString(),
      if (error is GlobalSendNativeException) 'nativeStatus': error.status,
      if (error is NativeCenterException) 'nativeStatus': error.status,
      if (error is NativeCenterException) 'httpStatus': error.httpStatus,
    };
  }

  Future<void>? _closing;
  bool _stopping = false;
  late final _loop = RuntimeFolderLoop(
    stage: _stage,
    dispatch: canSend ? _dispatchOnce : null,
    retain: _retainHistory ? _history : null,
    onError: (step, error, stack) {
      _failedStep = step.name;
      _recordDebugFailure(error, step.name);
      report(error, stack);
    },
  );
  final _nearby = <NativeDiscoveryTarget>{};
  bool _pumping = false;
  final bool diagnostics;
  bool foreground;
  int _auditMinutes;
  bool _syncDeletes;
  final _lastAudit = Stopwatch()..start();
  int get auditMinutes => foreground ? _auditMinutes : max(_auditMinutes, 15);

  void updatePolicy({
    required int auditMinutes,
    required bool propagateDeletes,
    required bool rulesChanged,
  }) {
    if (auditMinutes < 1) throw ArgumentError.value(auditMinutes);
    final changed = _syncDeletes != propagateDeletes;
    _auditMinutes = auditMinutes;
    _syncDeletes = propagateDeletes;
    if (changed || rulesChanged) audit();
  }

  void audit() {
    _lastAudit.reset();
    _request(scan: true);
  }

  NativeDispatchReport? lastDispatch;
  NativeDispatchReport? latestPoll;
  final void Function() onConfirmed;
  int? _checkedAt;
  bool _checking = false;
  // Null until the worker has opened its port or actually failed. Publishing
  // false during Isolate.spawn makes a healthy new binding flash an error.
  bool? _watchAlive, _sourceAlive;
  String? _failedStep;

  Map<String, Object?> get watchStatus => {
    if (_watchAlive != null || _stopping)
      'active': _watchAlive == true && !_stopping,
    'checking': _checking,
    'auditMinutes': auditMinutes,
    'deferred': _loop.deferred,
    'lastSuccessAt': _checkedAt,
    if (_failedStep != null) 'failedStep': _failedStep,
  };
  bool? get sourceAvailable => !canSend || _stopping ? false : _sourceAlive;

  /// A legacy unscoped wake cannot invalidate other installations' evidence.
  /// For immediate retry of a failed LAN endpoint use [signalNearby].
  void discoveredPeer() {
    if (_loop.waitingForNetworkRetry) _request();
  }

  /// The host refreshed the directory on the same network. Request a turn
  /// even during a pump: its result may already be on the way from the worker.
  void signalDirectoryRefreshed() {
    if (_stopping || !canSend) return;
    if (store.signalDirectoryRefreshed(
      instanceId: _work.scope.instanceId,
      groupId: _work.scope.groupId,
    )) {
      _request();
    }
  }

  /// An announcement received during a pump is applied before the next one.
  /// No extra scan and no changes to folder permissions or the network policy.
  void signalNearby(NativeDiscoveryTarget hint) {
    if (_stopping ||
        !canSend ||
        hint.service != 'syncBatch' ||
        (!_pumping && !_loop.waitingForNetworkRetry))
      return;
    if (_work.targets.any(
          (t) =>
              t.instanceId == hint.instanceId &&
              t.groupId == hint.groupId &&
              t.deviceId == hint.deviceId &&
              t.applicationId == hint.applicationId &&
              t.installationId == hint.installationId,
        ) &&
        _nearby.add(hint)) {
      _request();
    }
  }

  void approveSyncRelay(int token) {
    if (_stopping || !canSend) throw StateError('同步已停止');
    store.approveSyncRelay(token);
    _request();
  }

  void authorizationChanged() {
    if (_stopping || !canSend) return;
    _nearby.clear();
    store.signalDispatch(NativeDispatchSignal.authorizationChanged);
    _request();
  }

  void _request({bool scan = false}) => _loop.request(scan: scan);

  Future<({bool rescan, bool deferred})> _stage() async {
    _checking = true;
    final List<NativeFolderDispatchResult> results;
    try {
      results = await _stageFolder(_work, _syncDeletes);
      _checkedAt = DateTime.now().millisecondsSinceEpoch;
      if (_failedStep == 'stage') _failedStep = null;
    } finally {
      _checking = false;
    }
    return (
      rescan: results.any((result) => result.sourceChanged),
      deferred: results.any((result) => result.deferred > 0),
    );
  }

  Future<bool> _history() async {
    final outcome = await _retainFolderHistory(_work);
    if (_failedStep == 'history') _failedStep = null;
    if (outcome == NativeFolderHistoryWork.atCapacity ||
        outcome == NativeFolderHistoryWork.idle) {
      final atCapacity = outcome == NativeFolderHistoryWork.atCapacity;
      if (atCapacity != _historyAtCapacity) {
        _historyAtCapacity = atCapacity;
        onHistoryCapacityChanged(atCapacity);
      }
    }
    return outcome == NativeFolderHistoryWork.retained;
  }

  Future<NativeDispatchReport> _dispatchOnce() async {
    while (_nearby.isNotEmpty) {
      final hint = _nearby.first;
      store.signalNearby(hint);
      _nearby.remove(hint);
    }
    final timer = diagnostics ? (Stopwatch()..start()) : null;
    final NativeDispatchReport state;
    _pumping = true;
    try {
      state = await _pumpFolder(_work);
    } finally {
      _pumping = false;
    }
    if (diagnostics && state.attempted) {
      // Aggregate only result codes and time. The isolated test host needs to
      // tell retries from slow successful sends without recording content.
      final key = '${state.transportStatus}:${state.peerStatus}';
      final (count, ms) = _debugAttempts[key] ?? (0, 0);
      _debugAttempts[key] = (count + 1, ms + timer!.elapsedMilliseconds);
    }
    latestPoll = state;
    if (state.attempted &&
        state.transportStatus == NativeCallStatus.ok.index &&
        state.peerStatus == NativeBatchNetworkStatus.applied.index + 1) {
      onConfirmed();
    }
    if (diagnostics) _debugDispatch = state;
    if (state.attempted || lastDispatch == null) lastDispatch = state;
    if (_failedStep == 'dispatch') _failedStep = null;
    return state;
  }

  Future<void> _wait({required bool watching}) async {
    final responses = ReceivePort();
    final messages = StreamIterator<Object?>(responses);
    SendPort? commands;
    try {
      await Isolate.spawn(
        _folderWaitWorker,
        (watching: watching, work: _work, reply: responses.sendPort),
        onError: responses.sendPort,
        onExit: responses.sendPort,
      );
      if (!await messages.moveNext() || messages.current is! SendPort) {
        throw StateError('同步文件夹发件工作未启动');
      }
      commands = messages.current as SendPort;
      if (watching) {
        _watchAlive = true;
      } else {
        _sourceAlive = true;
      }
      while (!_stopping) {
        commands.send(true);
        if (!await messages.moveNext() ||
            messages.current is! _FolderWaitResult) {
          throw StateError('同步文件夹发件工作已退出');
        }
        if (_stopping) break;
        final result = messages.current as _FolderWaitResult;
        if (result.failure case final error?) throw StateError(error);
        if (result.status case final number?) {
          final error = GlobalSendNativeException(number);
          switch (error.callStatus) {
            case NativeCallStatus.tlsError:
            case NativeCallStatus.networkError:
            case NativeCallStatus.protocolError:
            case NativeCallStatus.authenticationFailed:
              if (watching) throw error;
            case NativeCallStatus.busy:
              await Future<void>.delayed(const Duration(milliseconds: 150));
            default:
              throw error;
          }
        }
        if (watching) {
          // Ordinary saves must neither wait for, nor postpone, the audit.
          if (_lastAudit.elapsed.inMinutes >= auditMinutes) {
            audit();
          } else if (result.dirty) {
            _request(scan: true);
          }
        }
      }
    } catch (error, stack) {
      if (!_stopping) {
        final activity = watching ? '监听目录' : '提供附件';
        _recordDebugFailure(error, watching ? 'watch' : 'attachments');
        report(StateError('$activity：$error'), stack);
      }
    } finally {
      if (watching) {
        _watchAlive = false;
      } else {
        _sourceAlive = false;
      }
      if (commands != null && messages.current != null) {
        commands.send(false);
        while (await messages.moveNext() && messages.current != null) {}
      }
      await messages.cancel();
      responses.close();
    }
  }

  void stopAccepting() {
    _stopping = true;
    unawaited(_loop.close());
  }

  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    stopAccepting();
    await Future.wait([_loop.close(), _watching, ?_serving]);
    _listener?.close();
  }
}

bool _approved(_FolderSenderWork work, NativeLinkEndpoint peer) =>
    work.targets.any(
      (target) =>
          target.deviceId == peer.deviceId &&
          target.applicationId == peer.applicationId &&
          target.installationId == peer.installationId,
    );

bool _denies(
  GlobalSendNative sdk,
  _FolderSenderWork work,
  NativeLinkEndpoint peer,
) {
  final local =
      peer.applicationId == work.scope.applicationId &&
      peer.installationId == work.scope.installationId;
  return (!local && !_approved(work, peer)) ||
      sdk.peerDeniedForCenterWork(
        centerId: work.dispatch!.centerId,
        groupId: work.scope.groupId,
        peer: peer,
      );
}

Future<List<NativeFolderDispatchResult>> _stageFolder(
  _FolderSenderWork work,
  bool syncDeletes,
) => Isolate.run(() {
  final sdk = GlobalSendNative.open(work.library);
  final dispatch = work.dispatch;
  if (dispatch == null) {
    // A sender with no address must leave its observations for staging on
    // reconnection. Pure receive folders have no outbound deletion permission.
    if (work.targets.isEmpty) sdk.reconcileWatchedWindowsFolder(work.watch);
    return const <NativeFolderDispatchResult>[];
  }
  List<NativeFolderDispatchResult> stage() => [
    for (final target in work.targets)
      sdk.stageWindowsFolderDispatchWork(dispatch, work.watch, target),
  ];
  final results = stage();
  if (!syncDeletes ||
      sdk.supportsWindowsFolderRules &&
          (jsonDecode(
                    sdk.readWindowsFolderReview(work.watch, scan: false),
                  )['token'] ??
                  0) >
              0) {
    return results;
  }
  // Only an explicit folder policy authorizes propagation of real local
  // deletions. The successful stage above observed the bound root first.
  // Keep this opt-in in the host; a generic SDK scan remains read-only policy.
  final filesRemoved = sdk.confirmWatchedWindowsFolderRemovals(work.watch);
  final directoriesRemoved = sdk.confirmWatchedWindowsDirectoryRemovals(
    work.watch,
  );
  if (filesRemoved + directoriesRemoved > 0) {
    results.addAll(stage());
  }
  return results;
});

Future<NativeFolderHistoryWork> _retainFolderHistory(_FolderSenderWork work) =>
    Isolate.run(() {
      final random = Random.secure();
      final token = List.generate(
        16,
        (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
      ).join();
      return GlobalSendNative.open(work.library)
          .retainObservedWindowsFolderHistory(
            work.watch,
            budgetBytes: work.budgetBytes,
            stageToken: token,
          );
    });

Future<NativeDispatchReport> _pumpFolder(_FolderSenderWork work) =>
    Isolate.run(() {
      final sdk = GlobalSendNative.open(work.library);
      return sdk.pumpDispatchWindowsWork(
        work.dispatch!,
        restrictedRelay: true,
        reuseSyncConnection: true,
        options: NativeDispatchOptions(
          connectTimeoutMs: 3500,
          ioTimeoutMs: 5000,
          attachmentPort: work.attachmentPort,
        ),
        knownRevoked: (peer) => _denies(sdk, work, peer),
      );
    });

Future<void> _folderWaitWorker(_FolderWaitCommand start) async {
  final sdk = GlobalSendNative.open(start.work.library);
  final commands = ReceivePort();
  start.reply.send(commands.sendPort);
  try {
    await for (final again in commands) {
      if (again != true) return;
      var dirty = false;
      int? status;
      String? failure;
      try {
        final work = start.work;
        if (start.watching) {
          dirty =
              sdk.waitWindowsFolderWatch(work.watch, timeoutMs: 1000) != null;
        } else {
          sdk.serveWindowsBatchAttachmentWorkOnce(
            work.attachment!,
            acceptTimeoutMs: 1000,
            ioTimeoutMs: 5000,
            knownRevoked: (peer) => _denies(sdk, work, peer),
            authorize: (source, target, dest, _) =>
                source.spaceId == work.spaceId &&
                source.applicationId == work.scope.applicationId &&
                source.replicaId == work.scope.replicaId &&
                dest.spaceId == work.spaceId &&
                dest.applicationId == target.applicationId &&
                work.targets.any(
                  (peer) =>
                      peer.deviceId == target.deviceId &&
                      peer.applicationId == target.applicationId &&
                      peer.installationId == target.installationId &&
                      peer.replicaId == dest.replicaId,
                ),
          );
        }
      } on GlobalSendNativeException catch (error) {
        status = error.status;
      } catch (error) {
        failure = error.toString();
      }
      start.reply.send((dirty: dirty, status: status, failure: failure));
    }
  } finally {
    commands.close();
  }
}
