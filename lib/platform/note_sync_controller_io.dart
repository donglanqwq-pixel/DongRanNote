import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/services.dart';

import '../data/library_repository.dart';
import '../data/note_sync_profile.dart';
import '../data/note_sync_projection.dart';
import '../data/note_sync_editor_guard.dart';
import 'native_sync_sdk.dart';
import 'note_sync_business.dart';
import 'note_sync_auto_merge.dart';
import 'note_sync_auto_merge_retry.dart';
import 'note_sync_business_port.dart';
import 'note_sync_controller.dart';
import 'note_sync_controller_stub.dart' show UnavailableNoteSyncController;
import 'note_sync_keystore_identity.dart' show NoteSyncIdentityError;
import 'note_sync_profile_store.dart';
import 'note_sync_runtime_windows.dart';
import 'note_sync_android_local_relay.dart';
import 'note_sync_apple_engine_bridge.dart';
import 'note_sync_apple_transfer_bridge.dart';

NoteSyncController createPlatformNoteSyncController(
  LibraryRepository repository,
) {
  if ((!Platform.isWindows && !Platform.isAndroid && !Platform.isIOS) ||
      repository.store is! StorePrivateDirectory ||
      (repository.store as StorePrivateDirectory).privateDirectoryPath ==
          null) {
    return UnavailableNoteSyncController();
  }
  return WindowsNoteSyncController(repository);
}

class _SyncBusy extends StateError {
  _SyncBusy(super.message);
}

class _CenterUnavailable extends StateError {
  _CenterUnavailable(super.message);
}

class _RuntimeClient {
  _RuntimeClient(this.onStatus, this.onExited, this.onExecutionPaused) {
    _subscription = _responses.listen(_receive);
    _exitSubscription = _exit.listen((_) {
      if (_exited.isCompleted) return;
      _exited.complete();
      final failure = StateError('同步执行者已退出，请重新打开应用后重试');
      if (!_ready.isCompleted) _ready.completeError(failure);
      for (final pending in _pending.values) {
        pending.completeError(failure);
      }
      _pending.clear();
      onExited();
    });
  }
  final void Function(Map<String, dynamic>) onStatus;
  final void Function() onExited;
  final void Function(bool) onExecutionPaused;
  final _responses = ReceivePort(), _exit = ReceivePort();
  final _ready = Completer<Map<String, dynamic>>(), _exited = Completer<void>();
  final _nativeDrained = Completer<void>();
  final _pending = <int, Completer<dynamic>>{};
  late final StreamSubscription<dynamic> _subscription, _exitSubscription;
  SendPort? _requests, _drain;
  bool _drainRequested = false;

  void beginDrain() {
    _drainRequested = true;
    _appleTransfers?.beginDrain();
    _drain?.send(null);
  }

  int _next = 0;
  bool _portsClosed = false;
  NoteSyncAppleEngineBridge? _appleEngine;
  NoteSyncAppleTransferBridge? _appleTransfers;
  bool get hasExited => _exited.isCompleted;

  void _receive(dynamic raw) {
    if (raw is! Map) return;
    if (raw['event'] == 'appleTransfer') {
      final transfers = _appleTransfers;
      if (transfers == null) {
        (raw['reply'] as SendPort).send(false);
      } else {
        unawaited(transfers.forward(raw));
      }
    } else if (raw['event'] == 'status') {
      onStatus(Map<String, dynamic>.from(raw['value'] as Map));
    } else if (raw['event'] == 'nativeDrained') {
      if (!_nativeDrained.isCompleted) _nativeDrained.complete();
    } else if (raw['ready'] is Map) {
      final value = Map<String, dynamic>.from(raw['ready'] as Map);
      _requests = value.remove('requests') as SendPort;
      _drain = value.remove('drain') as SendPort;
      if (_drainRequested) beginDrain();
      if (!_ready.isCompleted) _ready.complete(value);
    } else if (raw['startupError'] != null) {
      if (!_ready.isCompleted) {
        final message = '${raw['startupError']}';
        _ready.completeError(
          raw['busy'] == true ? _SyncBusy(message) : StateError(message),
        );
      }
    } else if (raw['id'] is int) {
      final pending = _pending.remove(raw['id']);
      if (raw['ok'] == true) {
        pending?.complete(raw['value']);
      } else {
        final message = '${raw['error']}';
        pending?.completeError(
          raw['identityFailure'] == true
              ? NoteSyncIdentityError(message)
              : raw['busy'] == true
              ? _SyncBusy(message)
              : raw['centerUnavailable'] == true
              ? _CenterUnavailable(message)
              : StateError(message),
        );
      }
    }
  }

  Future<Map<String, dynamic>> start(
    String root,
    Map<String, Object?> config,
  ) async {
    try {
      if (Platform.isIOS) {
        final engine = NoteSyncAppleEngineBridge();
        await engine.acquire();
        _appleEngine = engine;
        _appleTransfers = NoteSyncAppleTransferBridge(
          checkpoint: _checkpointExecution,
          resume: _resumeExecution,
          isBusy: (error) => error is _SyncBusy,
        );
      }
      await Isolate.spawn(
        noteSyncWindowsRuntime,
        (
          _responses.sendPort,
          <String, dynamic>{
            'sdkRoot': root,
            ...config,
            if (_appleEngine != null)
              'appleEngineOwnerScope': _appleEngine!.scope,
            if (Platform.isAndroid) 'rootToken': RootIsolateToken.instance!,
          },
        ),
        onExit: _exit.sendPort,
        onError: _responses.sendPort,
      );
    } catch (_) {
      // No isolate exists in this path, so there is no exit event to await.
      if (!_exited.isCompleted) _exited.complete();
      if (!_nativeDrained.isCompleted) _nativeDrained.complete();
      rethrow;
    }
    final ready = await _ready.future;
    await _appleTransfers?.attach();
    return ready;
  }

  Future<dynamic> call(String op, [Object? args]) {
    if (hasExited || _requests == null) {
      throw StateError('同步执行者不可用，请重新打开应用后重试');
    }
    final id = ++_next, done = Completer<dynamic>();
    _pending[id] = done;
    _requests!.send({'id': id, 'op': op, 'args': args});
    return done.future;
  }

  bool _executionCheckpointed = false;
  bool get checkpointRequestedRebind =>
      _appleTransfers?.checkpointRequestedRebind ?? false;

  Future<void> checkpointExecution() =>
      _appleTransfers?.checkpointExecution() ?? _checkpointExecution();

  Future<void> _checkpointExecution() async {
    _executionCheckpointed = true;
    onExecutionPaused(true);
    if (!hasExited) await call('execution-checkpoint');
  }

  Future<void> resumeExecution() =>
      _appleTransfers?.resumeExecution() ?? _resumeExecution();

  Future<void> _resumeExecution() async {
    if (!_executionCheckpointed || _drainRequested || hasExited) return;
    await call('execution-resume');
    _executionCheckpointed = false;
    onExecutionPaused(false);
  }

  Future<void> close({bool exitSync = false}) async {
    if (_portsClosed) return;
    _appleTransfers?.beginDrain();
    if (!hasExited && _requests != null) {
      await call('close', exitSync ? 'exit-sync' : null);
    }
    await _exited.future;
    if (_appleEngine != null) {
      // Exit alone is not proof that borrowed listeners/jobs and keys drained.
      // A crash retains the host scope rather than letting a successor steal it.
      await _nativeDrained.future.timeout(
        const Duration(seconds: 5),
        onTimeout: () => throw StateError('同步执行者未完成资源排空，请重新启动应用'),
      );
    }
    await _appleEngine?.releaseAfterRuntimeExit();
    await _appleTransfers?.detachAfterRuntimeExit();
    await _subscription.cancel();
    await _exitSubscription.cancel();
    _responses.close();
    _exit.close();
    _portsClosed = true;
  }
}

class WindowsNoteSyncController extends NoteSyncController {
  WindowsNoteSyncController(this.repository)
    : _runtimeConfig = const {},
      _onCheckpointReady = null,
      onRuntimeStatus = null;

  /// Uses a dedicated CA for the isolated acceptance center. Production entry
  /// points never supply this configuration; TLS verification remains enabled.
  WindowsNoteSyncController.forIsolatedTest(
    this.repository, {
    required String dllPath,
    required Uint8List centerCaPem,
    String? loginTestOrigin,
    String? bindIp,
    String? publishedIp,
    int controlPort = 0,
    int attachmentPort = 0,
    this.onRuntimeStatus,
    this._onCheckpointReady,
  }) : _runtimeConfig = {
         'dllPath': dllPath,
         'testCenterCaPem': centerCaPem,
         'loginTestOrigin': loginTestOrigin,
         'bindIp': bindIp,
         'testPublishedIp': publishedIp,
         'testControlPort': controlPort,
         'testAttachmentPort': attachmentPort,
       };
  final LibraryRepository repository;
  final Map<String, Object?> _runtimeConfig;
  final void Function(Map<String, dynamic>)? onRuntimeStatus;
  final void Function(Future<void> Function())? _onCheckpointReady;
  _RuntimeClient? _client;
  NoteSyncAndroidLocalRelay? _localRelay;

  @override
  bool get supportsLocalEnrollment =>
      noteSyncLocalEnrollmentEnabled && Platform.isAndroid;
  @override
  bool get supportsFileDelivery => _status['supportsFileTransfer'] == true;
  NoteSyncBusiness? _business;
  NoteSyncBusinessPort? _bridge;
  Future<void>? _initializing, _publishing, _closing;
  Future<void> _operations = Future<void>.value();
  Timer? _sourceTimer;
  bool _autoMerging = false;
  int _editorAvailabilityGeneration = 0;
  late final _autoMergeRetry = NoteSyncAutoMergeRetry(
    canRun: () =>
        !_closed &&
        _closing == null &&
        !_exiting &&
        _attached &&
        !_executionPaused &&
        registered &&
        conflictCount != 0 &&
        _busy == 0 &&
        !_autoMerging,
    stamp: () => (
      _status['conflictSequence'] as int? ?? 0,
      repository.committedCatalogRevision,
    ),
    run: _autoMergeConflicts,
  );
  int _localBusyRetries = 0;
  int? _retryRevision;
  bool _ownerBusy = false, _exiting = false;
  NoteSyncProfileStore? _profiles;
  Object _storeSession = Object();
  // A removed installation can disappear from both the current catalog and
  // the selection before the user confirms cancellation of its old tasks.
  final _formerTargets = <String, NoteSyncDevice>{};
  final Map<String, dynamic> _status = {};
  List<NoteSyncDevice> _devices = [];
  List<NoteFileRecipient> _fileRecipients = const [];
  @override
  List<NoteFileRecipient> get cachedFileRecipients =>
      registered && !_exiting ? _fileRecipients : const [];
  String? _failure, _sourceFailure;
  bool _loading = true, _closed = false, _disposed = false, _attached = false;
  bool _executionPaused = false;
  int _busy = 0, _handledRevision = -1;
  int _targetGeneration = 0;
  @override
  bool get supported => true;
  @override
  bool get loading => _loading;
  @override
  bool get busy => _busy != 0 || _loading || _closing != null;
  @override
  bool get registered => _status['registered'] == true;
  @override
  String? get origin => _status['origin'] as String?;
  @override
  String? get deviceId => _status['deviceId'] as String?;
  @override
  String? get installationId => _status['installationId'] as String?;
  @override
  String? get failure => _sourceFailure ?? _failure;
  @override
  List<NoteSyncDevice> get devices => List.unmodifiable(
    _devices.where((device) => !_removed.containsKey(device.route)),
  );
  Iterable<Map> _evidenceFor(String field, NoteSyncDevice device) sync* {
    if (!registered || _executionPaused || _closed || _exiting) return;
    for (final row in _status[field] as List? ?? const []) {
      if (row['deviceId'] == device.deviceId &&
          row['applicationId'] == device.applicationId &&
          row['installationId'] == device.installationId &&
          row['spaceId'] == device.spaceId) {
        yield row as Map;
      }
    }
  }

  @override
  NoteSyncRouteObservation? recentRouteFor(NoteSyncDevice device) {
    final row = _evidenceFor('routeObservations', device).firstOrNull;
    if (row == null) return null;
    return (
      kind: NoteSyncRouteKind.values.byName(row['kind'] as String),
      observedAt: DateTime.fromMillisecondsSinceEpoch(
        row['observedAtMs'] as int,
      ),
    );
  }

  @override
  NoteSyncQueueCondition? pendingConditionFor(NoteSyncDevice device) {
    final now = DateTime.now().millisecondsSinceEpoch;
    NoteSyncQueueCondition? current;
    for (final row in _evidenceFor('queueConditions', device)) {
      if ((row['untilMs'] as int) <= now) continue;
      current = NoteSyncQueueCondition.values.byName(row['kind'] as String);
      if (current == NoteSyncQueueCondition.servicePaused) return current;
    }
    return current;
  }

  final _removed = <(String, String, String, String), NoteSyncDevice>{};
  final _remembered = <NoteSyncDevice>[];
  final _aliases = <(String, String, String, String), String>{};
  @override
  List<NoteSyncDevice> get removedDevices => List.unmodifiable(_removed.values);
  @override
  List<NoteSyncDevice> get savedPeers {
    final writable = writableInstallations;
    return [
      ..._remembered,
      for (final row in _status['grantPeers'] as List? ?? const [])
        if (writable.contains(row['installationId']))
          NoteSyncDevice.fromJson(Map<String, dynamic>.from(row as Map)),
    ];
  }

  @override
  String? aliasFor(NoteSyncDevice device) => _aliases[device.route];
  @override
  List<NoteSyncDevice> get targets => List.unmodifiable([
    for (final row in _status['targets'] as List? ?? const [])
      NoteSyncDevice.fromJson(Map<String, dynamic>.from(row as Map)),
  ]);
  @override
  List<NoteSyncPendingTarget> get pendingTargets => noteSyncPendingTargets(
    _status['outgoing'] as List? ?? const [],
    // A saved route can predate a device rename. Prefer the current catalog
    // label for the exact same device, application, installation and space.
    knownDevices: [
      ..._formerTargets.values,
      ..._remembered,
      ..._removed.values,
      ...targets,
      ..._devices,
    ],
    session: _storeSession,
  );
  @override
  Set<String> get writableInstallations => {
    for (final row in _status['grants'] as List? ?? const [])
      if ((row as Map)['expiresAtMs'] is int &&
          (row['expiresAtMs'] as int) > DateTime.now().millisecondsSinceEpoch)
        row['installationId'] as String,
  };
  int _count(String key) => _status[key] as int? ?? 0;
  @override
  int get pendingCount => _count('pendingCount');
  @override
  int get incomingCount => _count('incomingCount');
  @override
  bool get receivingAttachments => _status['receivingAttachments'] == true;
  @override
  bool get preparingChanges =>
      registered &&
      _attached &&
      targets.isNotEmpty &&
      repository.syncSourceRevision != _handledRevision;
  @override
  int get sentCount => _count('sentCount');
  @override
  int get receivedCount => _count('receivedCount');
  @override
  int get waitingAuthorization => _count('waitingAuthorization');
  @override
  int get waitingRecovery => _count('waitingRecovery');
  @override
  bool get waitingMobile => _status['waitingMobile'] == true;
  @override
  bool get waitingNetwork => _status['waitingNetwork'] == true;
  @override
  int get conflictCount => _count('conflictCount');
  @override
  int get conflictSequence => _count('conflictSequence');

  void _emit() {
    if (!_disposed) notifyListeners();
  }

  // Compare the small, wire-format status rows, not notebook payloads.
  // Discovery counters and dispatch timers only feed runtime diagnostics.
  static bool _sameStatus(Object? a, Object? b) {
    if (a == b) return true;
    if (a is List && b is List && a.length == b.length) {
      for (var i = 0; i < a.length; i++) {
        if (!_sameStatus(a[i], b[i])) return false;
      }
      return true;
    }
    if (a is Map && b is Map && a.length == b.length) {
      return a.keys.every(
        (key) => b.containsKey(key) && _sameStatus(a[key], b[key]),
      );
    }
    return false;
  }

  void _receiveStatus(Map<String, dynamic> value) {
    final previousFailure = _failure;
    final changed = value.entries.any(
      (entry) =>
          entry.key != 'dispatchReport' &&
          entry.key != 'localDiscovery' &&
          !_sameStatus(_status[entry.key], entry.value),
    );
    final updatePeers =
        value.containsKey('managedPeers') &&
        !_sameStatus(_status['managedPeers'], value['managedPeers']);
    _status.addAll(value);
    if (value['managedPeers'] case final List rows when updatePeers) {
      _removed.clear();
      _remembered.clear();
      _aliases.clear();
      for (final item in rows) {
        final row = Map<String, dynamic>.from(item as Map);
        final device = NoteSyncDevice.fromJson(row);
        if (row['removed'] == true) {
          _removed[device.route] = device;
        } else {
          _remembered.add(device);
        }
        if (row['alias'] case final String alias when alias.isNotEmpty) {
          _aliases[device.route] = alias;
        }
      }
    }
    _scheduleAutoMerge();
    onRuntimeStatus?.call(Map.unmodifiable(_status));
    if (value.containsKey('lastError')) {
      _failure = value['lastError'] as String?;
    }
    if (changed || previousFailure != _failure) _emit();
  }

  Future<T> _operation<T>(
    Future<T> Function() action, {
    bool reportSyncFailure = true,
    bool waitForPublication = true,
  }) async {
    if (_closed || _closing != null || _exiting) throw StateError('同步执行者正在关闭');
    final previous = _operations;
    final done = Completer<void>();
    _operations = done.future;
    _busy++;
    _emit();
    try {
      await previous;
      if (waitForPublication) await _publishing;
      final result = await action();
      _failure = _status['lastError'] as String?;
      return result;
    } catch (error) {
      // A user-initiated directory refresh reports its error in the calling
      // panel. It does not turn a working local transfer into a sync failure.
      if (!reportSyncFailure || error is _CenterUnavailable) rethrow;
      if (error is NoteSyncIdentityError && !registered) {
        // Login lazily initializes a new installation. Offer the same retry
        // and confirmed local reset as a cold-start identity failure.
        _startupFailed = true;
        _initializing = null;
      }
      _failure = error is StateError
          ? error.message
          : error is UnsupportedError
          ? error.message
          : error is FormatException
          ? error.message
          : '$error';
      rethrow;
    } finally {
      _busy--;
      done.complete();
      _emit();
      _scheduleSource();
      _scheduleAutoMerge();
    }
  }

  @override
  bool get initializationFailed => _startupFailed;
  bool _startupFailed = false;

  @override
  Future<void> initialize() {
    if (_closed || _closing != null) {
      return Future.error(StateError('同步执行者正在关闭'));
    }
    // Publish the in-flight future before notifying listeners. Only a live
    // owner may be reused; a failed start can be retried after full drain.
    return _initializing ??= Future.microtask(_initialize);
  }

  Future<void> _initialize() async {
    if (_closing != null) return;
    _loading = true;
    _failure = null;
    _emit();
    try {
      if (_client != null) await _releaseRuntime();
      if (_closing != null) return;
      _profiles = null;
      _ownerBusy = false;
      final profiles = NoteSyncProfileStore.forProvider(repository.store);
      _profiles = profiles;
      final root = profiles.directory.path;
      final client = _RuntimeClient(
        _receiveStatus,
        () {
          final relay = _localRelay;
          _localRelay = null;
          if (relay != null) unawaited(relay.close());
          if (!_loading && !_closed && !_exiting && _closing == null) {
            _failure = '同步执行者已退出，请重新打开应用后重试';
            _emit();
          }
        },
        (paused) {
          _executionPaused = paused;
          if (paused) {
            _sourceTimer?.cancel();
            _sourceTimer = null;
            _autoMergeRetry.cancel();
          } else {
            _scheduleSource();
            _autoMergeRetry.wake();
          }
        },
      );
      _storeSession = Object();
      _fileRecipients = const [];
      _formerTargets.clear();
      _client = client;
      _receiveStatus(await client.start(root, _runtimeConfig));
      if (_closing != null) return;
      _onCheckpointReady?.call(client.checkpointExecution);
      if (supportsLocalEnrollment) {
        _localRelay = NoteSyncAndroidLocalRelay((requestId) async {
          if (_closing != null || _closed) throw StateError('同步执行者正在关闭');
          await client.call('localWitness', requestId);
        });
      }
      if (registered) await _attachBusiness();
      if (_closing != null) return;
      repository.addListener(_libraryChanged);
      // The actor publishes the attached snapshot on the same port before
      // replying to attach. Don't rescan the queue just to read it again.
      if (registered) _scheduleSource(force: true);
      _startupFailed = false;
      if (registered && _closing == null) {
        // Listing peers is not a prerequisite for local work or dispatch.
        unawaited(_refreshView().catchError((Object _) {}));
      }
    } catch (error) {
      _startupFailed = true;
      _ownerBusy = error is _SyncBusy;
      try {
        await _releaseRuntime();
      } catch (_) {
        _failure = '同步资源仍在使用，请稍后重试';
        throw StateError(_failure!);
      } finally {
        _initializing = null;
      }
      _failure = error is StateError ? error.message : '同步启动失败，请重试';
      throw StateError(_failure!);
    } finally {
      _loading = false;
      _emit();
    }
  }

  Future<void> _attachBusiness() async {
    if (_attached) return;
    if (_bridge != null) throw StateError('业务执行者连接未完成，请重新打开应用后重试');
    final business = NoteSyncBusiness(
      repository: repository,
      sdk: loadNoteSyncSdk(
        packagedLibraryPath: _runtimeConfig['dllPath'] as String?,
      ),
      replicaId: _status['replicaId'] as String,
      applicationId: NoteSyncProfile.applicationId,
      spaceId: NoteSyncProfile.spaceId,
    );
    final bridge = NoteSyncBusinessPort(business);
    _business = business;
    _bridge = bridge;
    try {
      _mobileAuto = repository.preferences.value['mobileDataAutoSync'] == true;
      final attached = await _client!.call('attach', {
        'business': bridge.sendPort,
        'mobileAuto': _mobileAuto,
      }) as Map;
      business.pendingSnapshotHolds =
          attached['pendingSnapshots'] as List<Set<String>>? ?? const [];
    } catch (error) {
      // This can fail after enrollment as well as at cold start. Retrying
      // initialize() drains the old owner before attaching to the same profile.
      _startupFailed = true;
      if (!_loading) _initializing = null;
      _sourceFailure = error is StateError ? error.message : '同步启动失败，请重试';
      _emit();
      rethrow;
    }
    _attached = true;
    NoteSyncEditorGuard.forRepository(repository)
        .addAvailabilityListener(_editorAvailabilityChanged);
    _scheduleAutoMerge();
    if (Platform.isAndroid) {
      repository.preferences.addListener(_mobileSettingsChanged);
      _mobileSettingsChanged();
    }
  }

  bool _mobileAuto = false;
  void _mobileSettingsChanged() {
    final client = _client;
    final enabled = repository.preferences.value['mobileDataAutoSync'] == true;
    if (!_attached || _closed || client == null || enabled == _mobileAuto) {
      return;
    }
    _mobileAuto = enabled;
    unawaited(
      client
          .call('mobile-policy', enabled)
          .then<void>(
            (status) {
              if (client == _client) {
                _receiveStatus(Map<String, dynamic>.from(status as Map));
              }
            },
            onError: (Object error, StackTrace stack) {
              if (client != _client || _closed) return;
              _failure = '移动数据同步设置未生效';
              _emit();
            },
          ),
    );
  }

  @override
  bool get supportsIndependentLogin =>
      Platform.isWindows || Platform.isAndroid || Platform.isIOS;

  @override
  bool get supportsLocalAssociation => Platform.isWindows || Platform.isAndroid;

  Future<void> _finishLogin(Map result) async {
    _receiveStatus(Map<String, dynamic>.from(result));
    if (!registered) return;
    await _attachBusiness();
    await _refreshView();
  }

  @override
  Future<NoteLoginRequest?> beginLogin() => _operation(() async {
    await initialize();
    final result = await _client!.call('login-begin') as Map;
    if (result['registered'] == true) {
      await _finishLogin(result);
      return null;
    }
    return NoteLoginRequest(result['id'] as String, result['center'] as String);
  });

  String? _cancelledLogin;
  @override
  Future<bool> pollLogin(String id) async {
    if (_cancelledLogin == id || _closing != null || _closed) return false;
    // Polls are serialized by the actor. Do not toggle the whole editor's
    // busy indicator on every pending response.
    if (await _client!.call('login-poll', id) != true ||
        _cancelledLogin == id ||
        _closing != null) {
      return false;
    }
    return _operation(() async {
      if (_cancelledLogin == id) return false;
      await _finishLogin(await _client!.call('login-complete', id) as Map);
      return registered;
    });
  }

  @override
  Future<void> cancelLogin(String id) async {
    _cancelledLogin = id;
    if (_closed || _closing != null) return;
    await _operation(() async {
      await _client!.call('login-cancel', id);
    });
  }

  @override
  Future<bool> associateWithLocalGlobalSend() => _operation(() async {
    await initialize();
    if (registered) return true;
    final Map result;
    if (Platform.isAndroid) {
      const channel = MethodChannel('com.donglan.dongrannote/gsJoin');
      try {
        final approval = await channel.invokeMapMethod<String, dynamic>(
          'approve',
          const String.fromEnvironment('NOTE_GS_ANDROID_SIGNER'),
        );
        if (approval == null) return false;
        result = await _client!.call('associate-android', approval) as Map;
      } on PlatformException catch (error) {
        throw StateError(switch (error.code) {
          'installation_exists' => '此设备已有冬冉Note 安装',
          'center_unavailable' => '请先在 GlobalSend 登录',
          'untrusted' => '无法核验本机 GlobalSend 签名，请使用扫码或账号登录',
          _ => '请安装支持冬冉Note 授权的 GlobalSend',
        });
      }
    } else {
      result = await _client!.call('associate-local') as Map;
    }
    await _finishLogin(result);
    return registered;
  });

  @override
  Future<void> configure({
    required String origin,
    required String prefix,
    required NoteSyncEnrollment mode,
    required String name,
    required String secret,
  }) => _operation(() async {
    await initialize();
    final value = await _client!.call('configure', {
      'origin': origin,
      'prefix': prefix,
      'mode': switch (mode) {
        NoteSyncEnrollment.newDevice => 'new',
        NoteSyncEnrollment.existingDevice => 'join',
        NoteSyncEnrollment.sameDevice => 'local',
      },
      'name': name,
      'secret': secret,
    });
    _receiveStatus(Map<String, dynamic>.from(value as Map));
    await _attachBusiness();
    await _refreshView();
  });

  Future<void> _refreshView() async {
    final owner = _client!;
    _acceptCatalog(owner, await owner.call('catalog') as Map);
  }

  void _acceptCatalog(_RuntimeClient owner, Map? page) {
    if (page == null || _exiting || owner != _client || _closing != null) {
      return;
    }
    _devices = [
      for (final row in page['installations'] as List)
        NoteSyncDevice.fromJson(Map<String, dynamic>.from(row as Map)),
    ];
    _fileRecipients = _recipientList(page['fileRecipients'] as List);
    _emit();
  }

  List<NoteFileRecipient> _recipientList(List rows) => List.unmodifiable([
    for (final row in rows)
      NoteFileRecipient.fromJson(Map<String, dynamic>.from(row as Map)),
  ]);

  @override
  Future<List<NoteFileRecipient>> fileRecipients() async {
    await initialize();
    final owner = _client;
    if (owner == null || _closing != null || !registered || _exiting) {
      throw StateError('请先登录同步账号');
    }
    final rows = await owner.call('file-recipients') as List;
    if (owner != _client || _exiting || _closing != null) {
      throw StateError('账号已切换，请刷新');
    }
    return _fileRecipients = _recipientList(rows);
  }

  Future<dynamic> _fileQuery(String operation, [Object? args]) async {
    await initialize();
    if (_closed || _closing != null) throw StateError('同步执行者正在关闭');
    return _client!.call(operation, args);
  }

  @override
  Future<List<NoteFileTransfer>> fileTransfers() async => [
    for (final row in await _fileQuery('file-transfers') as List)
      NoteFileTransfer.fromJson(Map<String, dynamic>.from(row as Map)),
  ];
  @override
  Future<NoteFileTransfer?> fileTransfer(String requestId) async {
    final row = await _fileQuery('file-transfer', requestId);
    return row == null
        ? null
        : NoteFileTransfer.fromJson(Map<String, dynamic>.from(row as Map));
  }

  @override
  Future<NoteFileTransfer> sendFile({
    required String requestId,
    required NoteFileRecipient recipient,
    required Uint8List bytes,
    required String filename,
    required String mimeType,
  }) => _operation(() async {
    await initialize();
    final row = await _client!.call('file-submit', {
      'requestId': requestId,
      'recipient': recipient.toJson(),
      'bytes': bytes,
      'filename': filename,
      'mimeType': mimeType,
    });
    return NoteFileTransfer.fromJson(Map<String, dynamic>.from(row as Map));
  }, waitForPublication: false);
  @override
  Future<void> cancelFileTransfer(String requestId) => _operation(() async {
    await initialize();
    await _client!.call('file-cancel', requestId);
  });

  @override
  Future<List<NoteSyncLocalApp>> localTrustedApps() => _operation(() async {
    if (!supportsLocalEnrollment) throw UnsupportedError('同机自动关联暂不可用，请使用应用加入码');
    await initialize();
    return [
      for (final row in await _client!.call('localTrustedApps') as List)
        NoteSyncLocalApp.fromJson(Map<String, dynamic>.from(row as Map)),
    ];
  });
  @override
  Future<NoteSyncLocalScope> localEnrollmentScope() => _operation(() async {
    if (!supportsLocalEnrollment) throw UnsupportedError('同机自动关联暂不可用，请使用应用加入码');
    await initialize();
    return NoteSyncLocalScope.decode(
      await _client!.call('localScope') as Uint8List,
    );
  });
  @override
  Future<void> setLocalEnrollmentScope(
    NoteSyncLocalScope scope,
    List<NoteSyncLocalApp> approved,
  ) => _operation(() async {
    if (!supportsLocalEnrollment) throw UnsupportedError('同机自动关联暂不可用，请使用应用加入码');
    await _client!.call('localSetScope', scope.approvedChange(approved));
  });

  @override
  Future<void> refresh() => _operation(() async {
    await initialize();
    if (!registered) return;
    final owner = _client!;
    final result = await owner.call('refresh') as Map;
    _acceptCatalog(owner, result['catalog'] as Map?);
    _scheduleSource();
  });
  @override
  Future<void> foregroundExecutionOpportunity({
    bool afterSuspension = false,
  }) async {
    if (afterSuspension) _foregroundRebindPending = true;
    if (_startupFailed && !busy && !_closed) {
      await initialize();
    } else if ((Platform.isIOS || _executionPaused) &&
        !_closed &&
        _closing == null) {
      await _client?.resumeExecution();
    }
    if (!registered || _closed || _exiting || _closing != null) return;
    final client = _client;
    if (client == null) return;
    // The OS can suspend an outstanding refresh. Its pre-lock announcement
    // isn't a substitute for a new one after unlocking. Coalesce successive
    // resumes, but don't lose the last one behind a management request.
    if (_refreshingInBackground) {
      _foregroundPending = true;
      return;
    }
    _autoMergeRetry.wake();
    _scheduleSource();
    _refreshingInBackground = true;
    try {
      if (_loading) await _initializing;
      if (_busy != 0) await _operations;
      if (client != _client ||
          !registered ||
          _closed ||
          _exiting ||
          _closing != null ||
          _executionPaused) {
        return;
      }
      _foregroundPending = false;
      // A native checkpoint may have resumed and replaced the old port while
      // this refresh was queued. Keep that listener, even on the same IP.
      final rebind =
          _foregroundRebindPending && !client.checkpointRequestedRebind;
      _foregroundRebindPending = false;
      final Future<dynamic> refreshed;
      try {
        refreshed = client.call('refresh', {'rebindAfterSuspension': rebind});
      } catch (_) {
        // A synchronous failure means the runtime never received this request.
        // Once sent, the runtime owns rebind recovery even if center refresh
        // later fails. Never retire its newly rebuilt listeners a second time.
        _foregroundRebindPending |= rebind;
        rethrow;
      }
      final result = await refreshed as Map;
      if (!busy && !_closed) {
        _acceptCatalog(client, result['catalog'] as Map?);
      }
    } on _CenterUnavailable {
      // The runtime confirmed a working local listener. Keep the previous
      // directory and its authorized targets until the next refresh. Explicit
      // refresh still reports the center error to the user.
    } finally {
      _refreshingInBackground = false;
      if (_foregroundPending) {
        _foregroundPending = false;
        if (client == _client && !_executionPaused && _closing == null) {
          unawaited(foregroundExecutionOpportunity().catchError((Object _) {}));
        }
      }
    }
  }

  bool _refreshingInBackground = false;
  bool _foregroundPending = false;
  bool _foregroundRebindPending = false;

  @override
  Future<void> setTargets(Set<String> installationIds) => _operation(() async {
    final previous = targets;
    await _client!.call('targets', installationIds.toList()..sort());
    for (final device in previous) {
      if (!installationIds.contains(device.installationId)) {
        _formerTargets[device.installationId] = device;
      }
    }
    _receiveStatus(
      Map<String, dynamic>.from(await _client!.call('status') as Map),
    );
    // Removing a destination must not enqueue another copy for its peers.
    final retained = previous.map((device) => device.installationId).toSet();
    if (!retained.containsAll(installationIds)) _scheduleSource(force: true);
  });

  @override
  bool get supportsAccountManagement => true;

  @override
  Future<NoteSyncAccount> accountAuthorizations() async {
    await initialize();
    final client = _client;
    final session = _storeSession;
    if (!registered || client == null || _exiting) {
      throw StateError('请先登录同步账号');
    }
    // Reading account metadata must not disable the rest of the panel.
    final data = await client.call('account-authorizations') as Map;
    if (_exiting || _client != client || session != _storeSession) {
      throw StateError('账号已切换，请刷新');
    }
    return NoteSyncAccount(
      username: data['username'] as String,
      session: session,
      installations: [
        for (final row in data['installations'] as List)
          NoteAppAuthorization(
            device: NoteSyncDevice.fromJson(
              Map<String, dynamic>.from(row as Map),
            ),
            createdAt: DateTime.parse(row['createdAt'] as String).toLocal(),
            lastActiveAt: row['lastActiveAt'] == null
                ? null
                : DateTime.tryParse(row['lastActiveAt'] as String)?.toLocal(),
            current: row['current'] as bool,
            canRevoke: row['canRevoke'] as bool,
          ),
      ],
    );
  }

  @override
  Future<void> revokeAppAuthorization(
    NoteSyncAccount account,
    NoteAppAuthorization authorization, {
    NoteSyncPendingTarget? pending,
  }) => _operation(() async {
    final device = authorization.device;
    if (!registered ||
        !identical(account.session, _storeSession) ||
        !account.installations.contains(authorization) ||
        authorization.current ||
        !authorization.canRevoke ||
        device.installationId == installationId ||
        (pending != null &&
            (!identical(pending.session, _storeSession) ||
                pending.target.route != device.route))) {
      throw StateError('授权已变化，请刷新后重新选择');
    }
    final result = await _client!.call('revoke-app-authorization', {
      'peer': device.toJson(),
      'batchIds': pending?.queuedBatchIds ?? const <String>[],
    });
    _devices.removeWhere((peer) => peer.route == device.route);
    _receiveStatus(Map<String, dynamic>.from(result as Map));
  }, reportSyncFailure: false);

  @override
  Future<void> managePeer(
    NoteSyncDevice device,
    NotePeerAction action, {
    NoteSyncPendingTarget? pending,
    String alias = '',
  }) {
    final session = _storeSession;
    return _operation(() async {
      if (!registered ||
          !identical(session, _storeSession) ||
          (pending != null &&
              (!identical(pending.session, session) ||
                  pending.target.route != device.route))) {
        throw StateError('同步设备已变化，请重新确认');
      }
      final result = await _client!.call('manage-peer', {
        'action': action.name,
        'peer': device.toJson(),
        'batchIds': pending?.queuedBatchIds ?? const <String>[],
        'alias': alias.trim(),
      });
      _receiveStatus(Map<String, dynamic>.from(result as Map));
    });
  }

  @override
  Future<void> cancelPending(NoteSyncPendingTarget pending) =>
      _operation(() async {
        if (!registered || !identical(pending.session, _storeSession)) {
          throw StateError('同步账号已变化，请重新查看待发任务');
        }
        final target = pending.target;
        final result = await _client!.call('cancel-pending', {
          'deviceId': target.deviceId,
          'applicationId': target.applicationId,
          'installationId': target.installationId,
          'spaceId': target.spaceId,
          'batchIds': pending.queuedBatchIds,
        });
        _receiveStatus(Map<String, dynamic>.from(result as Map));
      });

  @override
  Future<void> approve(String installationId) => _operation(() async {
    // Granting inbound access does not read the outgoing library snapshot.
    // The runtime still serializes SDK access with actual batch submission.
    final grants = await _client!.call('approve', installationId) as Map;
    _receiveStatus(Map<String, dynamic>.from(grants));
  }, waitForPublication: false);

  void _editorAvailabilityChanged() {
    _editorAvailabilityGeneration++;
    _autoMergeRetry.wake(availabilityChanged: true);
  }

  void _scheduleAutoMerge() => _autoMergeRetry.schedule();

  Future<bool> _autoMergeConflicts() async {
    if (_closed ||
        _closing != null ||
        _exiting ||
        _busy != 0 ||
        !_attached ||
        _executionPaused ||
        _autoMerging) {
      return false;
    }
    _autoMerging = true;
    final previous = _operations;
    final done = Completer<void>();
    _operations = done.future;
    var completed = true;
    try {
      await previous;
      await _publishing;
      if (_closed || _closing != null || _exiting || _executionPaused) {
        return false;
      }
      final conflicts = [
        for (final row in await _client!.call('conflicts') as List)
          NoteSyncConflict.fromJson(Map<String, dynamic>.from(row as Map)),
      ];
      for (final conflict in conflicts) {
        if (_closed || _closing != null || _exiting || _executionPaused) {
          return false;
        }
        try {
          final revision = repository.committedCatalogRevision;
          final sequence = _status['conflictSequence'];
          final availability = _editorAvailabilityGeneration;
          final prepared = await prepareAutomaticNoteMerge(
            repository: repository,
            business: _business!,
            conflict: conflict,
          );
          if (_closed || _closing != null || _exiting || _executionPaused) {
            return false;
          }
          if (revision != repository.committedCatalogRevision ||
              sequence != _status['conflictSequence'] ||
              availability != _editorAvailabilityGeneration) {
            completed = false;
            continue;
          }
          if (prepared == null) continue;
          await _client!.call('merge-commit', {
            'conflictId': conflict.id,
            'objectId': conflict.objectId,
            'localRevision': conflict.localRevision,
            'remoteRevision': conflict.remoteRevision,
            'expectedLocal': prepared.local,
            'merged': prepared.merged,
            'automatic': true,
          });
        } catch (_) {
          // Preserve this conflict for retry without blocking other notebooks.
          completed = false;
        }
      }
      if (_closed || _closing != null || _exiting || _executionPaused) {
        return false;
      }
      _receiveStatus(
        Map<String, dynamic>.from(await _client!.call('status') as Map),
      );
      return completed && !_executionPaused;
    } finally {
      _autoMerging = false;
      done.complete();
      _scheduleSource();
    }
  }

  void _libraryChanged() {
    _scheduleAutoMerge();
    _scheduleSource();
    if (preparingChanges) _emit();
  }

  void _scheduleSource({bool force = false}) {
    if (_closed ||
        _closing != null ||
        _executionPaused ||
        !registered ||
        !_attached ||
        targets.isEmpty) {
      return;
    }
    if (force) {
      _targetGeneration++;
      _handledRevision = -1;
      _localBusyRetries = 0;
      _sourceTimer?.cancel();
      _sourceTimer = null;
    }
    if (_busy != 0 || _autoMerging) return;
    if (repository.syncSourceRevision == _handledRevision ||
        _publishing != null) {
      return;
    }
    if (_localBusyRetries > 0 &&
        _retryRevision != repository.syncSourceRevision) {
      // A fresh edit must not wait behind an older admission's backoff.
      _sourceTimer?.cancel();
      _sourceTimer = null;
      _localBusyRetries = 0;
    }
    if (_sourceTimer != null) return;
    // Start once on the first committed edit. Idle notifications and the
    // saves of subsequent strokes cannot postpone a pending submission.
    final delay = _localBusyRetries == 0 ? 100 : (100 << _localBusyRetries);
    _sourceTimer = Timer(Duration(milliseconds: delay), () {
      _sourceTimer = null;
      if (_busy != 0 || _closing != null || _exiting) return;
      unawaited(_publish(saveEditors: false).catchError((Object _) => _emit()));
    });
  }

  Future<void> _publish({required bool saveEditors}) async {
    while (_publishing != null) {
      await _publishing;
    }
    if (_executionPaused) {
      if (saveEditors) throw StateError('同步等待前台执行机会');
      return;
    }
    if (_closed || !registered || !_attached || targets.isEmpty) {
      if (saveEditors) throw StateError('请先选择同步设备');
      return;
    }
    if (!saveEditors && repository.syncSourceRevision == _handledRevision) {
      return;
    }
    final completed = Completer<void>();
    _publishing = completed.future;
    final revision = repository.syncSourceRevision;
    var phase = 'prepare';
    var result = 'accepted';
    final elapsed = Stopwatch()..start();
    int? preparedMs;
    try {
      await _business!.withPreparedLibrary(
        (prepared) {
          preparedMs = elapsed.elapsedMilliseconds;
          if (!saveEditors && prepared.headContentIds.isEmpty) {
            return Future<dynamic>.value();
          }
          phase = 'submit';
          return _client!.call('submit', {
            'prepared': prepared,
            'userInitiated': saveEditors,
            'reconcile': _handledRevision == -1,
          });
        },
        saveEditors: saveEditors,
        automaticRoutes: saveEditors
            ? null
            : [_targetGeneration, for (final target in targets) target.route],
        // Only pre-admission work may be interrupted. Already accepted
        // batches retain their original SDK journal and target on reopen.
        shouldContinue: saveEditors
            ? null
            : () => _closing == null && !_exiting,
      );
      // A preparation alone may be abandoned. Only drop the cold hints
      // after the live SDK index has had a chance to match the original IDs.
      _business!.pendingSnapshotHolds = const [];
      _handledRevision = revision;
      _localBusyRetries = 0;
      _sourceFailure = null;
      _emit();
    } catch (error) {
      result = '$phase:${error.runtimeType}';
      if (!saveEditors && (_closing != null || _exiting)) return;
      // Retry local admission only. Once admitted, the SDK exclusively owns
      // transport retries and the original batch/target pair.
      if (error is StoreConflictException ||
          error is NoteSyncEditorBusyException ||
          error is _SyncBusy) {
        _retryRevision = revision;
        _localBusyRetries = (_localBusyRetries + 1).clamp(1, 8);
      } else {
        _localBusyRetries = 0;
      }
      if (_localBusyRetries == 0 || _localBusyRetries >= 3) {
        _sourceFailure = error is StateError ? error.message : '未能提交笔记修改，请重试';
      }
      _status['lastSourceFailure'] = {
        'phase': phase,
        'type': '${error.runtimeType}',
        'message': '$error',
        'startRevision': revision,
        'endRevision': repository.syncSourceRevision,
      };
      onRuntimeStatus?.call(Map.unmodifiable(_status));
      rethrow;
    } finally {
      if (elapsed.elapsedMilliseconds >= 1000) {
        debugPrint(
          'NoteRX publish prepare=${preparedMs ?? elapsed.elapsedMilliseconds}ms '
          'total=${elapsed.elapsedMilliseconds}ms result=$result '
          'changed=${repository.syncSourceRevision != revision}',
        );
      }
      _publishing = null;
      completed.complete();
      // A saved change may arrive while preparation is still in flight. Its
      // notification was coalesced, so preserve that wakeup even after failure.
      if (repository.syncSourceRevision != revision || _localBusyRetries > 0) {
        _scheduleSource();
      }
    }
  }

  @override
  NoteSyncRelayRequest? get waitingSyncRelay {
    final token = _status['waitingSyncRelay'] as int?;
    final owner = _client;
    return registered && owner != null && token != null
        ? (session: _storeSession, token: token)
        : null;
  }

  @override
  NoteRelayDestination? get relayDestination {
    if (waitingSyncRelay == null) return null;
    final details = _status['relayDestination'] as Map?;
    if (details == null) return null;
    return noteRelayDestination(
      pending: pendingTargets,
      batchId: details['batchId'] as String,
      deviceId: details['deviceId'] as String,
      sequence: details['sequence'] as int,
    );
  }

  @override
  Future<void> approveSyncRelay(NoteSyncRelayRequest request) async {
    // Capture exactly what the user saw before waiting for a local save.
    // A direct retry can temporarily hide the prompt without changing its ID.
    final shown = _status['relayDestination'] as Map?;
    if (shown == null || request != waitingSyncRelay) {
      throw StateError('同步任务已变化，请重新查看');
    }
    final selection = (
      token: request.token,
      batchId: shown['batchId'] as String,
      deviceId: shown['deviceId'] as String,
    );
    await _operation(() async {
      if (!identical(_storeSession, request.session) || !registered) {
        throw StateError('同步任务已变化，请重新查看');
      }
      final result = await _client!.call('approve-sync-relay', selection);
      _receiveStatus(Map<String, dynamic>.from(result as Map));
    });
  }

  @override
  Future<void> synchronize() => _operation(() async {
    _sourceTimer?.cancel();
    _sourceTimer = null;
    if (Platform.isAndroid && targets.isEmpty && _attached) {
      await _client!.call('receive-now');
    } else {
      await _publish(saveEditors: true);
    }
    _receiveStatus(
      Map<String, dynamic>.from(await _client!.call('status') as Map),
    );
  });

  @override
  Future<List<NoteSyncConflict>> listConflicts() => _operation(
    () async => [
      for (final row in await _client!.call('conflicts') as List)
        NoteSyncConflict.fromJson(Map<String, dynamic>.from(row as Map)),
    ],
  );
  @override
  Future<NoteSyncProjection> readMergeLocal(NoteSyncConflict conflict) =>
      _operation(() async {
        if (conflict.type != 'note-structured' ||
            !conflict.objectId.startsWith('notebook/')) {
          throw UnsupportedError('此冲突暂不支持内容合并，请保留双方版本');
        }
        return _business!.readMergeLocal(conflict.id, conflict.objectId);
      });

  @override
  Future<void> commitMerge(
    NoteSyncConflict conflict, {
    required NoteSyncProjection expectedLocal,
    required NoteSyncProjection merged,
  }) => _operation(() async {
    await _client!.call('merge-commit', {
      'conflictId': conflict.id,
      'objectId': conflict.objectId,
      'localRevision': conflict.localRevision,
      'remoteRevision': conflict.remoteRevision,
      'expectedLocal': expectedLocal,
      'merged': merged,
    });
    _receiveStatus(
      Map<String, dynamic>.from(await _client!.call('status') as Map),
    );
    _scheduleSource(force: true);
  });

  @override
  Future<NoteSyncVersionFile> exportVersion(String contentId) =>
      _operation(() async {
        final note = await repository.readSyncRevision(contentId);
        if (note != null) {
          final projection = note.projection;
          if (projection == null) throw StateError('该修订记录删除操作，没有可导出的正文');
          final snapshot = projection.toSnapshot();
          final name = snapshot.notebooks.single.title.replaceAll(
            RegExp(r'[\\/:*?"<>|]'),
            '_',
          );
          return NoteSyncVersionFile(
            await encodeArchiveAsync(snapshot, backup: false),
            '$name-版本.dlnote',
            'application/octet-stream',
          );
        }
        final folder = await repository.readSyncFolderRevision(contentId);
        if (folder == null) throw StateError('该版本正文缺失，保留冲突并等待恢复');
        final json = jsonEncode({
          'contentId': contentId,
          'folder': folder.message.folder?.toJson(),
          'revisionId': folder.message.revisionId,
        });
        return NoteSyncVersionFile(
          Uint8List.fromList(utf8.encode(json)),
          '文件夹版本.json',
          'application/json',
        );
      });

  @override
  String? get deviceName => NoteSyncDevice.displayName(
    _status['deviceName'] as String?,
    Platform.operatingSystem,
  );

  @override
  Future<void> renameDevice(String name) => _operation(() async {
    _status['deviceName'] = await _client!.call('rename-device', name);
  });

  @override
  bool get canExitSync =>
      !_ownerBusy && _profiles != null && (registered || initializationFailed);

  @override
  Future<void> exitSync() => _operation(() async {
    if (!canExitSync) throw StateError('当前同步安装无法安全退出');
    final profiles = _profiles!;
    _exiting = true;
    try {
      await _releaseRuntime(exitSync: true);
      _initializing = null;
      await profiles.retire(repository.store);
      _profiles = null;
      _startupFailed = false;
    } catch (error) {
      // A refused sign-out still owns the original profile. Reopen only it
      // after draining the old runtime, never create a second identity.
      _initializing = null;
      _startupFailed = true;
      if (_closing == null) await initialize();
      if (error is StateError) rethrow;
      throw StateError('退出同步未完成，请重试');
    } finally {
      _exiting = false;
    }
    if (_closing == null) await initialize();
  });

  @override
  Future<void> close() {
    if (_closed) return Future<void>.value();
    if (_closing != null) return _closing!;
    _closing = _close()
        .catchError((Object error) {
          _failure = error is StateError
              ? error.message
              : error is UnsupportedError
              ? error.message
              : error is FormatException
              ? error.message
              : '$error';
          throw error;
        })
        .whenComplete(() {
          _closing = null;
          _emit();
        });
    _emit();
    return _closing!;
  }

  Future<void> _close() async {
    // The window save barrier has passed. Stop new background work now,
    // before waiting for a foreground request queued behind a network call.
    _client?.beginDrain();
    _autoMergeRetry.cancel();
    _sourceTimer?.cancel();
    try {
      await _initializing;
    } catch (_) {
      /* Startup failure is already visible. */
    }
    await _operations;
    await _publishing;
    await _releaseRuntime();
    _closed = true;
  }

  // Never remove profile, key, journal, or pending deliveries on retry.
  Future<void> _releaseRuntime({bool exitSync = false}) async {
    _autoMergeRetry.cancel();
    _sourceTimer?.cancel();
    _sourceTimer = null;
    NoteSyncEditorGuard.forRepository(repository)
        .removeAvailabilityListener(_editorAvailabilityChanged);
    repository.removeListener(_libraryChanged);
    repository.preferences.removeListener(_mobileSettingsChanged);
    await _localRelay?.close();
    _localRelay = null;
    await _client?.close(exitSync: exitSync);
    await _bridge?.closeAfterWorkersExited();
    _attached = false;
    _bridge = null;
    _business = null;
    _client = null;
    _status.clear();
    _removed.clear();
    _remembered.clear();
    _aliases.clear();
    _devices = [];
    _fileRecipients = const [];
    _executionPaused = false;
    _foregroundRebindPending = false;
    _sourceFailure = null;
    _localBusyRetries = 0;
    _retryRevision = null;
    _handledRevision = -1;
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
