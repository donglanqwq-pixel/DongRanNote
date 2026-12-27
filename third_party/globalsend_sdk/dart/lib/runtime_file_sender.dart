part of 'globalsend_runtime.dart';

/// Local admission succeeded. Restore attachment access on the same ID with
/// [RuntimeFileTask.resume] rather than generating another request.
final class RuntimeFileDeferred implements Exception {
  RuntimeFileDeferred(this.task, this.error);
  final RuntimeFileTask task;
  final Object error;
  @override
  String toString() => 'File admitted; dispatch opportunity deferred';
}

/// Explicit-installation file delivery on an existing SDK business worker.
/// The original store and dispatcher remain owned by the caller.
final class RuntimeFileSender {
  RuntimeFileSender({
    required this.dispatcher,
    required this.instanceId,
    required this.groupId,
    required this.requireCurrent,
    required this.publishAttachments,
  }) {
    if (instanceId.isEmpty || groupId.isEmpty) {
      throw ArgumentError('A bound center instance and group are required');
    }
  }

  final RuntimeDispatcher dispatcher;
  final String instanceId, groupId;

  /// Check the same live owner and account before a write or publication.
  final void Function() requireCurrent;

  /// Refresh the listener's existing authenticated attachment scope. This
  /// must be idempotent, and cannot itself grant access to a new target.
  final Future<void> Function(NativeDispatchEvidence) publishAttachments;
  NativeBatchStore get _store => dispatcher.store;
  final _publishing = <(String, String), Future<void>>{};

  void _requireLive() {
    if (dispatcher._closed) throw StateError('Dispatcher closed');
    requireCurrent();
  }

  /// Stop new sends and await this before closing the dispatcher and store.
  /// A publication failure still goes to its original caller.
  Future<void> get idle async {
    while (_publishing.isNotEmpty) {
      await Future.wait(
        _publishing.values.map(
          (p) => p.then<void>((_) {}, onError: (Object _, StackTrace _) {}),
        ),
      );
    }
  }

  /// Stage stable source files on the store's business worker. The caller
  /// supplies its original operation ID. Never automatically issue a new ID.
  Future<RuntimeFileTask> send({
    required String requestId,
    required NativeLinkEndpoint to,
    required List<NativeFileSource> files,
  }) async {
    _requireLive();
    // Require evidence support before admission. A legacy store remains
    // usable through the ordinary file API, without this observer.
    _store.dispatchEvidence(requestId, to.deviceId);
    final task = RuntimeFileTask._(this, requestId, to);
    final plan = NativeDispatchPlan(
      instanceId: instanceId,
      groupId: groupId,
      service: nativeFileTransferService,
      targets: [
        NativeDispatchTarget(
          deviceId: to.deviceId,
          applicationId: to.applicationId,
          installationId: to.installationId,
          spaceId: nativeFileInboxSpace,
        ),
      ],
    );
    void submit() => _store.submitFiles(
      requestId: requestId,
      files: files,
      plan: plan,
      expectedSequence: _store.fileSequence,
    );
    try {
      submit();
    } on GlobalSendNativeException catch (error) {
      if (error.callStatus != NativeCallStatus.recoveryRequired ||
          !_store.reconcile(requestId))
        rethrow;
      // Recheck the full manifest (not just presence of the ID) after an
      // uncertain admission. The core rejects changed bytes or routing.
      submit();
    }
    try {
      await task.resume();
    } catch (error, stack) {
      Error.throwWithStackTrace(RuntimeFileDeferred(task, error), stack);
    }
    return task;
  }

  /// Reopen without the original source file or another journal write.
  RuntimeFileTask restore(String requestId, NativeLinkEndpoint to) {
    final task = RuntimeFileTask._(this, requestId, to);
    task.current;
    return task;
  }

  /// Read the old journal directly. Do not infer a new recipient or assume
  /// that a device-default request was selected by this application.
  Stream<RuntimeFileTask> pending({int pageSize = 64}) async* {
    await for (final row in _pendingDispatchEvidence(
      store: _store,
      scope: (instanceId: instanceId, groupId: groupId),
      service: nativeFileTransferService,
      pageSize: pageSize,
      requireLive: _requireLive,
      singleTarget: true,
    )) {
      if (row.deviceDefault ||
          row.target.spaceId != nativeFileInboxSpace ||
          row.handoffBlocksSource)
        continue;
      yield RuntimeFileTask._(
        this,
        row.batchId,
        NativeLinkEndpoint(
          deviceId: row.target.deviceId,
          applicationId: row.target.applicationId,
          installationId: row.target.installationId,
        ),
      );
    }
  }

  /// Call on the original worker after restoring the attachment listener.
  /// Continue past a failed publication; the original admission remains.
  Future<({int resumed, int deferred})> recoverPending({
    required void Function(RuntimeFileTask, Object, StackTrace) onDeferred,
    int pageSize = 64,
  }) async {
    var resumed = 0, deferred = 0;
    await for (final task in pending(pageSize: pageSize)) {
      try {
        await task.resume();
        resumed++;
      } catch (error, stack) {
        _requireLive();
        deferred++;
        onDeferred(task, error, stack);
      }
    }
    return (resumed: resumed, deferred: deferred);
  }
}

final class RuntimeFileTask {
  RuntimeFileTask._(this._sender, this.requestId, this.to);
  final RuntimeFileSender _sender;
  final String requestId;
  final NativeLinkEndpoint to;
  RuntimeDispatcher get _dispatcher => _sender.dispatcher;

  NativeDispatchEvidence get current {
    _sender._requireLive();
    final e = _sender._store.dispatchEvidence(requestId, to.deviceId);
    if (e == null) throw const GlobalSendNativeException(13);
    if (e.instanceId != _sender.instanceId ||
        e.groupId != _sender.groupId ||
        e.deviceDefault ||
        e.service != nativeFileTransferService ||
        e.target.spaceId != nativeFileInboxSpace ||
        e.target.deviceId != to.deviceId ||
        e.target.applicationId != to.applicationId ||
        e.target.installationId != to.installationId) {
      throw const GlobalSendNativeException(14);
    }
    return e;
  }

  bool _finished(NativeDispatchEvidence row) =>
      row.stage == NativeBatchStage.applied ||
      (row.cancelled && !row.cancellationPending);

  /// An initial snapshot plus readbacks on real dispatcher changes.
  /// Only NativeDispatchProof.savedV1 proves a standard saved file.
  Stream<NativeDispatchEvidence> watch() => Stream.multi((out) {
    late final StreamSubscription<void> subscription;
    void read() {
      if (out.isClosed) return;
      try {
        final row = current;
        out.add(row);
        if (_finished(row)) out.close();
      } catch (error, stack) {
        out.addError(error, stack);
        out.close();
      }
    }

    subscription = _dispatcher.changes.listen((_) => read(), onDone: out.close);
    out.onCancel = subscription.cancel;
    read();
  });

  Future<void> resume() {
    final key = (requestId, to.deviceId);
    return _sender._publishing.putIfAbsent(
      key,
      () => Future.microtask(_resume).whenComplete(() {
        _sender._publishing.remove(key);
      }),
    );
  }

  Future<void> _resume() async {
    final row = current;
    if (_finished(row) || row.handoffBlocksSource) return;
    if (!row.cancelled && row.stage == NativeBatchStage.queued) {
      await _sender.publishAttachments(row);
      final latest = current;
      if (_finished(latest) || latest.handoffBlocksSource) return;
    }
    _dispatcher.fileReady(requestId);
  }

  /// The original scheduler owns any outstanding cancellation exchange.
  void cancel() {
    final row = current;
    if (_finished(row) || row.cancelled) return;
    _sender._store.cancel(requestId, targets: [to.deviceId]);
    _dispatcher._activity.add(null);
    if (current.cancellationPending) {
      _dispatcher.signal(NativeDispatchSignal.reconciled);
    }
  }
}

/// Borrow the original store only for the time needed to stage local files.
/// Closing drains admission even if the dispatcher has never been started.
/// A device-default request and an explicit plan retain different semantics.
final class RuntimeFileAdmission {
  RuntimeFileAdmission({
    required this.store,
    required this.library,
    required this.group,
    required this.instanceId,
    required this.wake,
  });
  final NativeBatchStore store;
  final String library, group, instanceId;
  final void Function() wake;
  Future<void>? _running;
  bool _closed = false;
  Future<void> get idle =>
      _running?.catchError((Object _, StackTrace _) {}) ?? Future.value();

  Future<void> submit({
    required String id,
    required List<NativeFileSource> files,
    required NativeDispatchPlan plan,
  }) async {
    if (plan.instanceId != instanceId || plan.groupId != group) {
      throw const GlobalSendNativeException(14);
    }
    await _admit(id, (work) => _submitFileWork(library, work, id, files, plan));
  }

  Future<void> submitToDevice({
    required String id,
    required List<NativeFileSource> files,
    required String deviceId,
  }) => _admit(
    id,
    (work) => _submitDeviceFileWork(
      library,
      work,
      id,
      files,
      instanceId,
      group,
      deviceId,
    ),
  );

  Future<void> _admit(
    String id,
    Future<void> Function(NativeFileSubmitWork) start,
  ) async {
    if (_closed) throw StateError('File admission closed');
    if (_running != null) throw const GlobalSendNativeException(8);
    final work = store.createFileSubmitWork();
    Future<void> submit() async {
      try {
        await start(work);
      } on GlobalSendNativeException catch (e) {
        if (e.callStatus != NativeCallStatus.recoveryRequired ||
            !store.reconcile(id))
          rethrow;
        await start(work);
      }
    }

    final admission = _running = submit();
    try {
      await admission;
    } finally {
      _running = null;
    }
    if (!_closed) wake();
  }

  Future<void> close() {
    _closed = true;
    return idle;
  }
}

Future<void> _submitFileWork(
  String library,
  NativeFileSubmitWork work,
  String id,
  List<NativeFileSource> files,
  NativeDispatchPlan plan,
) => Isolate.run(() {
  final core = GlobalSendNative.open(library);
  core.submitFilesWork(
    work,
    requestId: id,
    files: files,
    plan: plan,
    expectedSequence: core.fileSequenceForWork(work),
  );
});

Future<void> _submitDeviceFileWork(
  String library,
  NativeFileSubmitWork work,
  String id,
  List<NativeFileSource> files,
  String instanceId,
  String group,
  String deviceId,
) => Isolate.run(() {
  final core = GlobalSendNative.open(library);
  core.submitFilesToDeviceWork(
    work,
    requestId: id,
    files: files,
    instanceId: instanceId,
    groupId: group,
    deviceId: deviceId,
    expectedSequence: core.fileSequenceForWork(work),
  );
});
