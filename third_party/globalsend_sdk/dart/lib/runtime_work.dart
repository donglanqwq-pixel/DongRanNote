part of 'globalsend_runtime.dart';

/// FIFO execution on a borrowed handle. A failed call belongs to its caller;
/// close rejects queued borrowers and drains the one already using the handle.
/// File and sync transport lanes that can run concurrently must stay separate.
final class RuntimeOwnerLane {
  Future<void>? _tail;
  bool _closed = false;
  bool get busy => _tail != null;
  Future<void> get idle => _tail ?? Future.value();

  Future<T> run<T>(Future<T> Function() action) {
    if (_closed) return Future.error(StateError('Owner closed'));
    final work = idle.then((_) {
      if (_closed) throw StateError('Owner closed');
      return action();
    });
    late final Future<void> done;
    done = work
        .then<void>((_) {}, onError: (Object _, StackTrace _) {})
        .whenComplete(() {
          if (identical(_tail, done)) _tail = null;
        });
    _tail = done;
    return work;
  }

  Future<void> ifIdle(Future<void> Function() action) async {
    if (!_closed && !busy) await run(action);
  }

  Future<void> close() {
    _closed = true;
    return idle;
  }
}

/// Scheduling state for one running relay consumer. The host supplies the
/// poll operation and its permitted execution window. A delegation-only turn
/// never advances or resets the inbox cursor. The durable inbox is authoritative.
final class RuntimeRelaySchedule {
  final _clock = Stopwatch()..start();
  int _idle = 0, _nextInbox = 0;
  bool _requested = false, _forceInbox = false, _closed = false;
  String _after = '';
  String get after => _after;
  Completer<void>? _waiting;
  Timer? _timer;

  bool beginTurn() {
    if (_closed || _waiting != null) throw StateError('No relay opportunity');
    final poll = _forceInbox || _clock.elapsedMilliseconds >= _nextInbox;
    _requested = _forceInbox = false;
    return poll;
  }

  void wake({bool inbox = true}) {
    if (_closed) return;
    _forceInbox |= inbox;
    _requested = true;
    _release();
  }

  void _release() {
    _timer?.cancel();
    _timer = null;
    final pending = _waiting;
    _waiting = null;
    pending?.complete();
  }

  /// Advance only after the host has consumed all results of this page.
  /// Pass no cursor on failure. Quiet mobile polls use a 1–30 s foreground
  /// or 30–120 s background budget. Desktop honors the original native delay.
  void observed({
    required bool attempted,
    required int retryAfterMs,
    String? nextAfter,
    bool? mobileForeground,
  }) {
    if (_closed) return;
    if (nextAfter != null) _after = nextAfter;
    final mobile = mobileForeground != null;
    final due = mobile ? retryAfterMs.clamp(0, 30000) : retryAfterMs;
    if (attempted) {
      _idle = 0;
    } else if (mobile) {
      final minimum = mobileForeground ? 1000 : 30000;
      final maximum = mobileForeground ? 30000 : 120000;
      _idle = (_idle * 2).clamp(due > minimum ? due : minimum, maximum);
    } else {
      _idle = (_idle == 0 ? due : _idle * 2).clamp(0, 30000);
    }
    _nextInbox = _clock.elapsedMilliseconds + (attempted ? due : _idle);
  }

  int nextDelayMs({int? delegationRetryAfterMs}) {
    if (_requested || _closed) return 0;
    final left = _nextInbox - _clock.elapsedMilliseconds;
    if (left <= 0) return 0;
    if (delegationRetryAfterMs == null || delegationRetryAfterMs < 0)
      return left;
    final delegation = delegationRetryAfterMs.clamp(0, 60000);
    return delegation < left ? delegation : left;
  }

  Future<void> wait({int? delegationRetryAfterMs}) {
    if (_waiting != null) throw StateError('Concurrent relay wait');
    final ms = nextDelayMs(delegationRetryAfterMs: delegationRetryAfterMs);
    if (ms <= 0) return Future.value();
    final signal = _waiting = Completer<void>();
    _timer = Timer(Duration(milliseconds: ms), _release);
    return signal.future;
  }

  void close() {
    _closed = true;
    _release();
  }
}
