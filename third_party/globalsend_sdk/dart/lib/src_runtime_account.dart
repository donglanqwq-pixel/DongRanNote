import 'dart:async';

import 'globalsend_native.dart';

enum RuntimeCapability { sendText, sendFiles, receiveFiles, openWeb }

enum RuntimeAccountPhase {
  unregistered,
  waiting,
  registered,
  ready,
  offline,
  transferRequired,
  retired,
  closed,
}

enum RuntimeLoginResult { ready, cancelled, expired, interrupted }

/// Public prompt only. The PKCE material and enrollment code stay in the
/// original owner and are not included in state events or diagnostics.
final class RuntimeLogin {
  RuntimeLogin._(this.qrPayload, this.browserUri, this.result);
  final String qrPayload;
  final Uri? browserUri;
  final Future<RuntimeLoginResult> result;
}

typedef RuntimeAccountState = ({
  RuntimeAccountPhase phase,
  bool executionGranted,
  bool running,
  NativeCenterState? identity,
});

/// Return only after listeners and owner borrows are drained. Activation
/// must use the original identity and honor the supplied connectivity scope.
abstract interface class RuntimeExecution {
  Future<void> activate({required bool offline});
  Future<void> stop();
}

/// Keeps exactly one application worker alive for the granted window.
/// The holder is cleared only after a successful drain.
final class RuntimeWorker<T extends Object> implements RuntimeExecution {
  RuntimeWorker({required this.open, required this.drain});
  final FutureOr<T> Function({required bool offline}) open;
  final FutureOr<void> Function(T) drain;
  T? _active;
  T? get active => _active;
  @override
  Future<void> activate({required bool offline}) async {
    if (_active != null) throw StateError('Worker already running');
    _active = await open(offline: offline);
  }

  @override
  Future<void> stop() async {
    final worker = _active;
    if (worker == null) return;
    await drain(worker);
    _active = null;
  }
}

abstract interface class AuthorizationStep {
  String get qrPayload;
  Uri? get browserUri;
  Future<bool> pollAndEnroll();
  void discard({required bool cancel});
}

/// Internal transport adapter. Public sessions always bind a native center.
abstract interface class AccountPort {
  NativeCenterState state();
  AuthorizationStep begin(String name, String platform);
  Future<void> join(String credential);
  Future<void> refresh({required bool onlyIfDue});
  void declare();
  NativeAccountAuthorizations inventory(bool includeActivity);
  void rename(String name);
  void revoke(NativeAppAuthorization row);
  void signOut();
  void close();
}

void validateRevocation(
  NativeAccountAuthorizations displayed,
  NativeAppAuthorization row,
  NativeAccountAuthorizations now,
) {
  if (!displayed.installations.contains(row) ||
      row.current ||
      !row.canRevoke ||
      displayed.accountId != now.accountId ||
      displayed.applicationId != now.applicationId ||
      displayed.deviceId != now.deviceId ||
      displayed.installationId != now.installationId ||
      row.installationId == now.installationId ||
      !now.installations.any(
        (entry) =>
            !entry.current &&
            entry.canRevoke &&
            entry.deviceId == row.deviceId &&
            entry.installationId == row.installationId,
      )) {
    throw const GlobalSendNativeException(14);
  }
}

Uri authorizationUri(String base, String id) {
  final root = Uri.parse(base);
  if (root.scheme != 'https' ||
      root.host.isEmpty ||
      root.userInfo.isNotEmpty ||
      root.hasQuery ||
      root.hasFragment ||
      id.isEmpty) {
    throw ArgumentError('Expected the original HTTPS authorization endpoint');
  }
  return root.replace(
    pathSegments: [
      ...root.pathSegments.where((segment) => segment.isNotEmpty),
      'app',
      '',
    ],
    fragment: 'authorize=${Uri.encodeComponent(id)}',
  );
}

/// One operation at a time on the original owner. The network state and
/// permission to run are independent; merely constructing this object does
/// not start a browser, authenticate or start any listeners.
abstract base class AccountLifecycle {
  AccountLifecycle(
    this._port,
    this._execution,
    this._onError, {
    int Function()? clock,
  }) : _now = clock ?? _utcNow {
    _identity = _port.state();
    _phase = _registration;
  }
  final AccountPort _port;
  final RuntimeExecution _execution;
  final void Function(Object, StackTrace) _onError;
  final _changes = StreamController<RuntimeAccountState>.broadcast();
  static int _utcNow() => DateTime.now().millisecondsSinceEpoch;
  final int Function() _now;
  late RuntimeAccountPhase _phase;
  NativeCenterState? _identity;
  bool _allowed = false, _running = false, _offline = false, _declared = false;
  bool _closing = false;
  bool _requiresOnline = false;
  int _busyRetries = 0;
  int _window = 0;
  Timer? _timer;
  AuthorizationStep? _challenge;
  Completer<RuntimeLoginResult>? _result;
  int _expires = 0;
  Future<void> _tail = Future.value();
  Future<void>? _closeFuture;
  RuntimeAccountPhase get _registration => _identity?.hasRegistration == true
      ? RuntimeAccountPhase.registered
      : RuntimeAccountPhase.unregistered;
  RuntimeAccountState get current => (
    phase: _phase,
    executionGranted: _allowed,
    running: _running,
    identity: _identity,
  );
  Stream<RuntimeAccountState> watch() => Stream.multi((out) {
    final sub = _changes.stream.listen(out.add, onDone: out.close);
    out.onCancel = sub.cancel;
    out.add(current);
  });
  bool get _retired => _phase == RuntimeAccountPhase.retired;
  void _notify() => _changes.add(current);
  void _live() {
    if (_closing || _retired) throw StateError('Account owner ended');
  }

  Future<T> _serial<T>(FutureOr<T> Function() work) {
    final op = _tail.then<T>((_) async {
      try {
        return await work();
      } on NativeCenterException catch (error) {
        if (error.httpStatus == 401 && !_retired && !_closing) {
          _requiresOnline = true;
          _timer?.cancel();
          await _stop();
          _identity = _port.state();
          _phase = _registration;
          _notify();
        }
        rethrow;
      }
    });
    _tail = op.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return op;
  }

  void _requireNew() {
    _live();
    if (!_allowed || _challenge != null || _port.state().hasRegistration) {
      throw StateError('Login requires an active unregistered installation');
    }
  }

  Future<RuntimeLogin> login({
    required String name,
    required String platform,
  }) => _serial(() {
    _requireNew();
    final flow = _port.begin(name, platform);
    final result = _result = Completer<RuntimeLoginResult>();
    _challenge = flow;
    _expires = _now() + 120000;
    _phase = RuntimeAccountPhase.waiting;
    _notify();
    _schedulePoll();
    return RuntimeLogin._(flow.qrPayload, flow.browserUri, result.future);
  });

  Future<void> joinApproved(String credential) => _serial(() async {
    _requireNew();
    if (credential.isEmpty) throw ArgumentError('Approved join required');
    try {
      await _port.join(credential);
    } finally {
      _identity = _port.state();
      _phase = _registration;
      _notify();
    }
    if (_allowed) await _refresh();
  });

  void _schedulePoll() {
    _timer?.cancel();
    if (!_allowed || _challenge == null) return;
    final remaining = _expires - _now();
    _timer = Timer(Duration(milliseconds: remaining.clamp(0, 2000)), () {
      unawaited(_serial(_poll).catchError(_onError));
    });
  }

  Future<void> _poll() async {
    final flow = _challenge;
    if (!_allowed || flow == null) return;
    if (_now() >= _expires) {
      _finishLogin(RuntimeLoginResult.expired);
      return;
    }
    try {
      if (!await flow.pollAndEnroll()) {
        _schedulePoll();
        return;
      }
      _identity = _port.state();
      _phase = _registration;
      if (_allowed) await _refresh();
      _finishLogin(
        _phase == RuntimeAccountPhase.ready
            ? RuntimeLoginResult.ready
            : RuntimeLoginResult.interrupted,
      );
    } catch (error, stack) {
      _finishLogin(RuntimeLoginResult.interrupted);
      _onError(error, stack);
    }
  }

  void _finishLogin(RuntimeLoginResult result, {bool cancel = false}) {
    final flow = _challenge;
    if (flow == null) return;
    _challenge = null;
    final done = _result!;
    _result = null;
    try {
      flow.discard(cancel: cancel);
    } finally {
      done.complete(result);
      if (_phase == RuntimeAccountPhase.waiting) {
        _identity = _port.state();
        _phase = _registration;
      }
      _notify();
    }
  }

  Future<void> cancelLogin() => _serial(() {
    if (_challenge == null) return;
    _timer?.cancel();
    _finishLogin(RuntimeLoginResult.cancelled, cancel: _allowed);
  });

  Future<void> resume() {
    final requestedWindow = _window;
    return _serial(() async {
      _live();
      if (_window != requestedWindow) return;
      _allowed = true;
      _notify();
      if (_challenge != null) {
        _schedulePoll();
      } else {
        await _refresh();
      }
    });
  }

  Future<void> _activate(bool offline) async {
    if (!_allowed) return;
    if (_running && _offline != offline) await _stop();
    if (!_running && _allowed) {
      try {
        await _execution.activate(offline: offline);
        _running = true;
        _offline = offline;
      } catch (_) {
        await _execution.stop();
        rethrow;
      }
    }
    _notify();
  }

  Future<void> _stop() async {
    if (!_running) return;
    await _execution.stop();
    _running = false;
    _notify();
  }

  Future<void> _refresh() async {
    _timer?.cancel();
    try {
      await _refreshNow();
      _busyRetries = 0;
    } catch (error) {
      if (_busy(error) && _allowed && _busyRetries < 4) {
        _timer = Timer(Duration(milliseconds: 200 << _busyRetries++), () {
          unawaited(
            _serial(() async {
              if (_allowed && _challenge == null) await _refresh();
            }).catchError(_onError),
          );
        });
        return;
      }
      _busyRetries = 0;
      rethrow;
    }
  }

  bool _busy(Object e) => switch (e) {
    NativeCenterException e => e.callStatus == NativeCallStatus.busy,
    GlobalSendNativeException e => e.callStatus == NativeCallStatus.busy,
    _ => false,
  };

  Future<void> _refreshNow() async {
    final state = _identity = _port.state();
    if (!state.hasRegistration) {
      await _stop();
      _phase = _registration;
      _notify();
      return;
    }
    var declaring = false;
    try {
      await _port.refresh(onlyIfDue: !_requiresOnline && state.hasSession);
      final refreshed = _identity = _port.state();
      if (!_allowed) {
        _phase = _registration;
        return;
      }
      if (!refreshed.hasSession || !refreshed.hasCredential) {
        throw const GlobalSendNativeException(6);
      }
      _requiresOnline = false;
      if (!_declared) {
        declaring = true;
        _port.declare();
        _declared = true;
      }
    } catch (error) {
      if (_busy(error)) rethrow;
      _identity = _port.state();
      if (error is NativeCenterException &&
          (error.httpStatus == 401 ||
              error.httpStatus == 403 ||
              error.callStatus == NativeCallStatus.tlsError ||
              error.callStatus == NativeCallStatus.authenticationFailed)) {
        _requiresOnline = true;
      }
      final offline =
          !_requiresOnline &&
          !declaring &&
          state.hasCredential &&
          error is NativeCenterException &&
          error.httpStatus <= 0 &&
          (error.callStatus == NativeCallStatus.networkError ||
              error.callStatus == NativeCallStatus.deadlineExceeded) &&
          _identity!.hasCredential;
      if (offline) {
        _phase = RuntimeAccountPhase.offline;
        await _activate(true);
        _scheduleRenewal(offline: true);
      } else {
        await _stop();
        _phase = _registration;
        _notify();
      }
      rethrow;
    }
    _phase = RuntimeAccountPhase.ready;
    await _activate(false);
    _scheduleRenewal(offline: false);
  }

  void _scheduleRenewal({required bool offline}) {
    if (!_allowed) return;
    final identity = _identity!;
    final now = _now();
    final credentialLeft = identity.credentialExpiresAtMs - now;
    final renewal = credentialLeft - 86400000;
    // A short online session is re-established on demand, never as a
    // heartbeat. Only the original signed membership drives this timer.
    final delay = offline
        ? credentialLeft
        : renewal > 0
        ? renewal
        : credentialLeft.clamp(0, 3600000);
    _timer = Timer(Duration(milliseconds: delay < 1000 ? 1000 : delay), () {
      unawaited(
        _serial(() async {
          if (_allowed && _challenge == null) await _refresh();
        }).catchError(_onError),
      );
    });
  }

  /// Called when the platform withdraws the execution window, not merely
  /// when a view disappears. Authorization can resume until its original TTL.
  Future<void> suspend() {
    _window++;
    _allowed = false;
    _timer?.cancel();
    return _serial(() async {
      _allowed = false;
      _timer?.cancel();
      if (!_closing && !_retired) {
        await _stop();
        _notify();
      }
    });
  }

  Future<void> _ensureOnline() async {
    _live();
    if (!_allowed || _challenge != null || !_port.state().hasRegistration) {
      throw StateError('An active registered identity is required');
    }
    if (_requiresOnline || !_port.state().hasSession) {
      await _port.refresh(onlyIfDue: false);
      _identity = _port.state();
      _requiresOnline = false;
    }
    if (!_allowed || !_port.state().hasSession) {
      throw StateError('Online session unavailable');
    }
  }

  Future<NativeAccountAuthorizations> account({bool includeActivity = true}) =>
      _serial(() async {
        await _ensureOnline();
        return _port.inventory(includeActivity);
      });

  Future<void> renameDevice(String name) => _serial(() async {
    await _ensureOnline();
    _port.rename(name);
  });

  /// Validate the exact confirmed row again before revoking. Never retry
  /// a destructive operation, even after an uncertain transport result.
  Future<void> revoke(
    NativeAccountAuthorizations displayed,
    NativeAppAuthorization row,
  ) => _serial(() async {
    await _ensureOnline();
    validateRevocation(displayed, row, _port.inventory(false));
    _port.revoke(row);
  });

  /// The caller first confirms the affected work. The callback must settle
  /// just this old identity's tasks, without changing the business library.
  Future<void> signOut({
    required Future<void> Function() settleConfirmedWork,
  }) => _serial(() async {
    await _ensureOnline();
    _timer?.cancel();
    _phase = _registration;
    _notify();
    await _stop();
    try {
      await settleConfirmedWork();
      if (!_allowed) throw StateError('Execution window ended');
      _port.signOut();
    } catch (error) {
      _phase =
          error is NativeCenterException &&
              error.callStatus == NativeCallStatus.conflict &&
              error.httpStatus == 409
          ? RuntimeAccountPhase.transferRequired
          : _registration;
      _notify();
      rethrow;
    }
    _identity = null;
    _allowed = false;
    _phase = RuntimeAccountPhase.retired;
    _notify();
  });

  Future<void> close() {
    _window++;
    _closing = true;
    _allowed = false;
    _timer?.cancel();
    return _closeFuture ??= _serial(() async {
      try {
        _finishLogin(RuntimeLoginResult.cancelled);
        await _stop();
        if (!_retired) _port.close();
        _phase = RuntimeAccountPhase.closed;
        _identity = null;
        _notify();
        unawaited(_changes.close());
      } catch (_) {
        _closeFuture = null;
        rethrow;
      }
    });
  }
}
