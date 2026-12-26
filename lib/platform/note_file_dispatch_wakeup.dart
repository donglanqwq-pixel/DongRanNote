import 'dart:async';

import 'native_sync_sdk.dart';

/// One file exchange may run alongside the regular sync exchange. Only the
/// SDK owns durable work: these are short-lived turns for newly admitted IDs.
class NoteFileDispatchWakeup {
  NoteFileDispatchWakeup({
    required this.pump,
    required this.pending,
    required this.release,
  });

  final Future<NativeDispatchReport> Function(String) pump;
  final bool Function(String) pending;
  final void Function() release;
  // Yield persistent failures and longer waits back to the ordinary pump.
  static const _maxTurns = 12;
  final _turns = <String, int>{};
  final _ready = <String>{};
  final _delayed = <String, Timer>{};
  Completer<void>? _active;
  bool _paused = false, _closed = false;

  void admit(String requestId) {
    if (_closed || _turns.containsKey(requestId)) return;
    _turns[requestId] = 0;
    _ready.add(requestId);
    _schedule();
  }

  void _schedule() {
    if (_closed || _paused || _active != null || _ready.isEmpty) return;
    final id = _ready.first;
    _ready.remove(id);
    _active = Completer<void>();
    unawaited(_turn(id));
  }

  Future<void> _turn(String id) async {
    var delay = -1;
    final turns = _turns.update(id, (count) => count + 1);
    try {
      if (pending(id)) {
        final report = await pump(id);
        if (!_closed && pending(id)) {
          delay = report.retryAfterMs;
          if (!report.attempted && !report.moreToScan && delay == 0) delay = 80;
        }
      }
    } on GlobalSendNativeException catch (error) {
      if (error.callStatus == NativeCallStatus.busy) delay = 80;
    } catch (_) {
      // A lost platform response does not roll back an accepted file.
      // Leave recovery and error reporting to the regular dispatcher.
    } finally {
      // The ordinary dispatcher retains offline retries, recovery and any
      // relay decision. Never create a replacement request or change CURRENT.
      if (!_closed && turns < _maxTurns && delay >= 0 && delay <= 1000) {
        _delayed[id] = Timer(Duration(milliseconds: delay), () {
          _delayed.remove(id);
          _ready.add(id);
          _schedule();
        });
      } else {
        _turns.remove(id);
      }
      _active!.complete();
      _active = null;
      if (!_closed && !_turns.containsKey(id)) release();
      _schedule();
    }
  }

  Future<void> pause() async {
    _paused = true;
    await _active?.future;
  }

  void resume() {
    _paused = false;
    _schedule();
  }

  Future<void> close() {
    _closed = true;
    for (final timer in _delayed.values) {
      timer.cancel();
    }
    _delayed.clear();
    _ready.clear();
    _turns.clear();
    return pause();
  }
}
