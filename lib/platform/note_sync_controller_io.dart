import 'dart:async';

import 'dart:io';
import 'dart:isolate';

import 'package:flutter/services.dart';

import '../data/library_repository.dart';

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
      final failure = StateError('文件发送服务已退出，请重新打开应用后重试');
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
      throw StateError('文件发送服务不可用，请重新打开应用后重试');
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
        onTimeout: () => throw StateError('文件发送服务未完成资源排空，请重新启动应用'),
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
  Future<void>? _initializing, _closing;
  Future<void> _operations = Future<void>.value();
  bool _ownerBusy = false, _exiting = false;
  NoteSyncProfileStore? _profiles;
  Object _storeSession = Object();
  final Map<String, dynamic> _status = {};
  List<NoteSyncDevice> _devices = [];
  List<NoteFileRecipient> _fileRecipients = const [];
  @override
  List<NoteFileRecipient> get cachedFileRecipients =>
      registered && !_exiting ? _fileRecipients : const [];
  String? _failure;
  bool _loading = true, _closed = false, _disposed = false, _attached = false;
  int _busy = 0;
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
  String? get failure => _failure;
  @override
  List<NoteSyncDevice> get devices => List.unmodifiable(_devices);
  void _emit() {
    if (!_disposed) notifyListeners();
  }

  void _receiveStatus(Map<String, dynamic> value) {
    _status.addAll(value);
    onRuntimeStatus?.call(Map.unmodifiable(_status));
    _emit();
  }

  Future<T> _operation<T>(
    Future<T> Function() action, {
    bool reportSyncFailure = true,
  }) async {
    if (_closed || _closing != null || _exiting) throw StateError('文件发送服务正在关闭');
    final previous = _operations;
    final done = Completer<void>();
    _operations = done.future;
    _busy++;
    _emit();
    try {
      await previous;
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
    }
  }

  @override
  bool get initializationFailed => _startupFailed;
  bool _startupFailed = false;

  @override
  Future<void> initialize() {
    if (_closed || _closing != null) {
      return Future.error(StateError('文件发送服务正在关闭'));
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
      final client = _RuntimeClient(_receiveStatus, () {
        final relay = _localRelay;
        _localRelay = null;
        if (relay != null) unawaited(relay.close());
        if (!_loading && !_closed && !_exiting && _closing == null) {
          _failure = '文件发送服务已退出，请重新打开应用后重试';
          _emit();
        }
      }, (_) {});
      _storeSession = Object();
      _fileRecipients = const [];
      _client = client;
      _receiveStatus(await client.start(root, _runtimeConfig));
      if (_closing != null) return;
      _onCheckpointReady?.call(client.checkpointExecution);
      if (supportsLocalEnrollment) {
        _localRelay = NoteSyncAndroidLocalRelay((requestId) async {
          if (_closing != null || _closed) throw StateError('文件发送服务正在关闭');
          await client.call('localWitness', requestId);
        });
      }
      if (registered) await _attachFiles();
      if (_closing != null) return;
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
        _failure = '发送服务仍在使用，请稍后重试';
        throw StateError(_failure!);
      } finally {
        _initializing = null;
      }
      _failure = error is StateError ? error.message : '文件发送服务启动失败，请重试';
      throw StateError(_failure!);
    } finally {
      _loading = false;
      _emit();
    }
  }

  Future<void> _attachFiles() async {
    if (_attached) return;
    try {
      await _client!.call('attach');
      _attached = true;
    } catch (e) {
      _startupFailed = true;
      if (!_loading) _initializing = null;
      _failure = '文件发送服务启动失败，请重试';
      rethrow;
    }
  }

  @override
  bool get supportsIndependentLogin =>
      Platform.isWindows || Platform.isAndroid || Platform.isIOS;

  @override
  bool get supportsLocalAssociation => Platform.isWindows || Platform.isAndroid;

  Future<void> _finishLogin(Map result) async {
    _receiveStatus(Map<String, dynamic>.from(result));
    if (!registered) return;
    await _attachFiles();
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
    await _attachFiles();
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
      throw StateError('请先登录账号');
    }
    final rows = await owner.call('file-recipients') as List;
    if (owner != _client || _exiting || _closing != null) {
      throw StateError('账号已切换，请刷新');
    }
    return _fileRecipients = _recipientList(rows);
  }

  Future<dynamic> _fileQuery(String operation, [Object? args]) async {
    await initialize();
    if (_closed || _closing != null) throw StateError('文件发送服务正在关闭');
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
  }, reportSyncFailure: false);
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
  });
  @override
  Future<void> foregroundExecutionOpportunity({
    bool afterSuspension = false,
  }) async {
    if (_closed || _closing != null || _exiting) return;
    if (_startupFailed && !busy) {
      await initialize();
      return;
    }
    final client = _client;
    if (client == null || !registered) return;
    await client.resumeExecution();
    if (_client == client && !_exiting && _closing == null) {
      await client.call('foreground', afterSuspension);
    }
  }

  @override
  bool get supportsAccountManagement => true;

  @override
  Future<NoteSyncAccount> accountAuthorizations() async {
    await initialize();
    final client = _client;
    final session = _storeSession;
    if (!registered || client == null || _exiting) {
      throw StateError('请先登录账号');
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
    NoteAppAuthorization authorization,
  ) => _operation(() async {
    final device = authorization.device;
    if (!registered ||
        !identical(account.session, _storeSession) ||
        !account.installations.contains(authorization) ||
        authorization.current ||
        !authorization.canRevoke ||
        device.installationId == installationId) {
      throw StateError('授权已变化，请刷新后重新选择');
    }
    final result = await _client!.call('revoke-app-authorization', {
      'peer': device.toJson(),
    });
    _devices.removeWhere((peer) => peer.route == device.route);
    _receiveStatus(Map<String, dynamic>.from(result as Map));
  }, reportSyncFailure: false);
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
    if (!canExitSync) throw StateError('当前账号无法安全退出');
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
      throw StateError('退出账号未完成，请重试');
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
    try {
      await _initializing;
    } catch (_) {
      /* Startup failure is already visible. */
    }
    await _operations;
    await _releaseRuntime();
    _closed = true;
  }

  // Never remove profile, key, journal, or pending deliveries on retry.
  Future<void> _releaseRuntime({bool exitSync = false}) async {
    await _localRelay?.close();
    _localRelay = null;
    await _client?.close(exitSync: exitSync);
    _attached = false;
    _client = null;
    _status.clear();
    _devices = [];
    _fileRecipients = const [];
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
