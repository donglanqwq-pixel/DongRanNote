import 'dart:async';

import 'native_sync_sdk.dart';

/// Host execution opportunities only. The native dispatcher chooses targets,
/// stages and retry delays. If the bridge throws before returning a report,
/// give the same dispatcher another turn without resubmitting any batch.
class NoteSyncDispatchWakeup {
  NoteSyncDispatchWakeup({
    required this.pump,
    required this.signalNative,
    required this.onReport,
    required this.onError,
  });

  /// Settle the same-process native Work before returning. Keep its borrowed
  /// center/store and any attachment source alive until [close] finishes.
  final Future<NativeDispatchReport> Function() pump;
  final void Function(NativeDispatchSignal) signalNative;
  final void Function(NativeDispatchReport) onReport;
  final void Function(Object, StackTrace) onError;
  Timer? _timer;
  Completer<void>? _settled;
  bool _running = false, _wakeAgain = false, _closed = false, _paused = false;

  void start() => _wake();

  void signal(NativeDispatchSignal signal) {
    if (_closed) throw StateError('同步执行者已关闭');
    signalNative(signal);
    _wake();
  }

  void _wake() {
    if (_closed || _paused) return;
    _timer?.cancel();
    _timer = null;
    if (_running) {
      _wakeAgain = true;
      return;
    }
    _running = true;
    _settled = Completer<void>();
    unawaited(_run());
  }

  Future<void> _run() async {
    int? delay;
    try {
      late final NativeDispatchReport report;
      try {
        report = await pump();
      } on GlobalSendNativeException catch (error) {
        // BUSY means this call couldn't borrow the worker. A platform socket
        // exception can also escape JNI after the SDK settled the attempt,
        // leaving us without its next wake time. Re-enter the original pump;
        // the native queue still decides which target (if any) is due.
        switch (error.callStatus) {
          case NativeCallStatus.busy:
            delay = 250;
            return;
          case NativeCallStatus.networkError:
          case NativeCallStatus.deadlineExceeded:
            delay = 1000;
          default:
            break;
        }
        rethrow;
      }
      if (report.retryAfterMs < -1) throw StateError('同步SDK返回无效唤醒间隔');
      delay = report.retryAfterMs;
      onReport(report);
    } catch (error, stack) {
      // In particular, identity and storage failures need a real change.
      onError(error, stack);
    } finally {
      _running = false;
      final immediate = _wakeAgain;
      _wakeAgain = false;
      _settled!.complete();
      if (!_closed &&
          !_paused &&
          (immediate || (delay != null && delay >= 0))) {
        _timer = Timer(Duration(milliseconds: immediate ? 0 : delay!), _wake);
      }
    }
  }

  /// Temporarily lend the center to a serialized management operation. Native
  /// progress and deadlines stay in the SDK; no task is cancelled or replaced.
  Future<void> pause() async {
    _paused = true;
    _timer?.cancel();
    _timer = null;
    await _settled?.future;
  }

  void resume() {
    if (_closed) return;
    _paused = false;
    _wake();
  }

  Future<void> close() async {
    _closed = true;
    _timer?.cancel();
    _timer = null;
    await _settled?.future;
  }
}
