import 'dart:async';

/// Coalesces automatic merge opportunities without treating failed work as done.
/// Exhausted retries wait for a real foreground/editor/resume opportunity.
class NoteSyncAutoMergeRetry {
  NoteSyncAutoMergeRetry({
    required this.canRun,
    required this.stamp,
    required this.run,
  });

  final bool Function() canRun;
  final (int, int) Function() stamp;
  final Future<bool> Function() run;
  Timer? _timer;
  bool _running = false;
  int _generation = 0, _failures = 0;
  (int, int)? _completed, _attempted;

  void schedule() {
    if (_running || _timer != null || !canRun()) return;
    final current = stamp();
    if (_completed == current) return;
    if (_attempted != current) _failures = 0;
    if (_failures > 3) return;
    _timer = Timer(Duration(milliseconds: 400 << _failures), () {
      _timer = null;
      unawaited(_run());
    });
  }

  /// Availability changes invalidate even a normal deferred-editor result.
  void wake({bool availabilityChanged = false}) {
    _failures = 0;
    if (availabilityChanged) {
      _generation++;
      _completed = null;
    }
    schedule();
  }

  void cancel() {
    _timer?.cancel();
    _timer = null;
    _generation++;
    _completed = null;
    _attempted = null;
    _failures = 0;
  }

  Future<void> _run() async {
    if (!canRun() || _completed == stamp()) return;
    _running = true;
    final startingStamp = stamp();
    final generation = _generation;
    _attempted = startingStamp;
    var completed = false;
    try {
      completed = await run();
    } catch (_) {
      // A bounded retry uses the same scheduler; no permanent polling timer.
    } finally {
      _running = false;
      if (generation == _generation && startingStamp == stamp()) {
        if (completed && canRun()) {
          _completed = startingStamp;
          _failures = 0;
        } else {
          _failures++;
        }
      }
      schedule();
    }
  }
}
