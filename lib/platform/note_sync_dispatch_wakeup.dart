import 'dart:async';

import 'native_sync_sdk.dart';

/// Host execution opportunities only. The native dispatcher chooses targets,
/// stages and retry delays. If the bridge throws before returning a report,
/// give the same dispatcher another turn without resubmitting any batch.
class NoteSyncDispatchWakeup {
  NoteSyncDispatchWakeup({
    required this.pump,
    this.firstFilePump,
    this.fileMode,
    required this.signalNative,
    required this.onReport,
    required this.onError,
  });

  /// Settle the same-process native Work before returning. Keep its borrowed
  /// center/store and any attachment source alive until [close] finishes.
  final Future<NativeDispatchReport> Function() pump;

  /// Only for the first files-only turn after a new admission. Subsequent
  /// retries and all notebook work use the normal connection budget.
  final Future<NativeDispatchReport> Function()? firstFilePump;

  /// Only supplied when the normal mode is AUTO. Never replace a mobile
  /// CURRENT cutoff: reapplying it would include later, unapproved edits.
  final void Function(NativeSyncMode)? fileMode;
  final void Function(NativeDispatchSignal) signalNative;
  final void Function(NativeDispatchReport) onReport;
  final void Function(Object, StackTrace) onError;
  Timer? _timer;
  Timer? _selection;
  Completer<void>? _settled;
  bool _running = false, _wakeAgain = false, _closed = false, _paused = false;
  static const _offerTurns = 3;
  int _fileTurns = 0;

  // Leave the next idle slot free while the user picks a destination. Do
  // not cancel an active transfer or pause the store's native sync policy.
  void selectingFileTarget(bool selecting) {
    if (_closed || fileMode == null) return;
    final wasSelecting = _selection != null;
    _selection?.cancel();
    _selection = null;
    if (selecting) {
      _selection = Timer(const Duration(seconds: 10), () {
        selectingFileTarget(false);
      });
    } else if (wasSelecting) {
      _wake();
    }
  }

  /// An explicit export gets the next few SDK turns for the initial offer,
  /// attachment fetch and receipt. Let the SDK choose the file and deadline.
  /// Never interrupt a borrowed worker or hold sync paused between turns.
  void fileAdmitted() {
    _selection?.cancel();
    _selection = null;
    if (fileMode != null) _fileTurns = _offerTurns;
    signal(NativeDispatchSignal.reconciled);
  }

  void start() => _wake();

  void signal(NativeDispatchSignal signal) {
    if (_closed) throw StateError('同步执行者已关闭');
    signalNative(signal);
    _wake();
  }

  void _wake() {
    if (_closed || _paused) return;
    if (_selection != null && _fileTurns == 0) return;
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
      final filesOnly = _fileTurns > 0;
      try {
        if (filesOnly) fileMode!(NativeSyncMode.paused);
        try {
          final run = _fileTurns == _offerTurns ? firstFilePump ?? pump : pump;
          report = await run();
        } finally {
          if (filesOnly) fileMode!(NativeSyncMode.auto);
        }
      } on GlobalSendNativeException catch (error) {
        _fileTurns = 0;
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
      if (filesOnly) {
        // This report excludes notebooks. Don't overwrite their status or
        // use a file's offline backoff as the whole store's next deadline.
        // A management wake before the SDK deadline is not a send attempt.
        if (report.attempted) _fileTurns--;
        if (_fileTurns == 0 || delay < 0 || delay > 1000 ||
            (!report.attempted && delay == 0 && !report.moreToScan)) {
          _fileTurns = 0;
          delay = 0;
        }
        return;
      }
      onReport(report);
    } catch (error, stack) {
      _fileTurns = 0;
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
    if (_closed || !_paused) return;
    _paused = false;
    // Let already queued management requests borrow the idle store first.
    // Starting a pump inline makes each one wait for another network transfer.
    _timer = Timer(Duration.zero, _wake);
  }

  Future<void> close() async {
    _closed = true;
    _selection?.cancel();
    _selection = null;
    _timer?.cancel();
    _timer = null;
    await _settled?.future;
  }
}
