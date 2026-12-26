import 'dart:async';

import '../core/models.dart';

/// Retains the latest immutable editor state. Idle editors have no timer.
class NotebookAutosave {
  NotebookAutosave({required this.save, required this.onErrorChanged});

  static const maxDirtyAge = Duration(minutes: 2);
  static const operationLimit = 64;
  final Future<void> Function(Notebook) save;
  final void Function(Object?) onErrorChanged;
  Notebook? _pending;
  Future<void>? _running;
  Timer? _timer;
  Timer? _syncTimer;
  bool _syncPending = false;
  bool _touching = false;
  int _operations = 0;
  bool _due = false;
  Object? _error;
  StackTrace? _errorStack;

  bool get hasPendingChanges =>
      _running != null || _pending != null || _error != null;

  void schedule(Notebook note, {bool syncing = false}) {
    _pending = note;
    _syncPending = syncing;
    _scheduleSync();
    _operations++;
    if (_operations == operationLimit) {
      _timer?.cancel();
      // Never start storage encoding inside the stroke commit callback.
      _timer = Timer(Duration.zero, _checkpoint);
    } else {
      _timer ??= Timer(maxDirtyAge, _checkpoint);
    }
  }

  // Preserve the ordinary operation and age limits. A connected editor can
  // publish sooner, but shouldn't start encoding in the middle of the next pen
  // gesture just because the previous one ended 800 ms ago.
  void setTouching(bool value) {
    if (_touching == value) return;
    _touching = value;
    if (_syncPending) _scheduleSync();
  }

  void _scheduleSync() {
    _syncTimer?.cancel();
    if (_syncPending && !_touching) {
      _syncTimer = Timer(const Duration(milliseconds: 800), _checkpoint);
    }
  }

  void _checkpoint() {
    _syncPending = false;
    _syncTimer?.cancel();
    _syncTimer = null;
    _timer?.cancel();
    _timer = null;
    if (_running != null) {
      _due = true;
      return;
    }
    final note = _pending;
    if (note == null) return;
    _operations = 0;
    _pending = null;
    _due = false;
    final completed = Completer<void>();
    _running = completed.future;
    unawaited(() async {
      try {
        await save(note);
        _error = null;
        _errorStack = null;
        // Re-admitting the exact immutable snapshot during its write does not
        // create another revision. Coalesce only after success so a failed
        // attempt still leaves that pending snapshot available for retry.
        if (identical(_pending, note)) {
          _pending = null;
          _operations = 0;
          _due = false;
          _syncPending = false;
          _syncTimer?.cancel();
          _syncTimer = null;
          _timer?.cancel();
          _timer = null;
        }
        onErrorChanged(null);
      } catch (error, stack) {
        _error = error;
        _errorStack = stack;
        onErrorChanged(error);
      } finally {
        _running = null;
        if (_due && _pending != null) _checkpoint();
        completed.complete();
      }
    }());
  }

  /// Force every admitted edit to storage; errors are reported to the editor.
  /// Failed writes are retried only with a new edit or an explicit retry.
  Future<void> settle() async {
    while (_pending != null || _running != null) {
      if (_pending != null) _checkpoint();
      await _running;
    }
  }

  Future<void> flush() async {
    await settle();
    if (_error case final error?) {
      Error.throwWithStackTrace(error, _errorStack!);
    }
  }
}
