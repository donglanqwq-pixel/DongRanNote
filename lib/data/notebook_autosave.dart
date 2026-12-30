import 'dart:async';

import '../core/models.dart';

/// Retains the latest immutable editor state. Idle editors have no timer.
class NotebookAutosave {
  NotebookAutosave({required this.save, required this.onErrorChanged});

  static const maxDirtyAge = Duration(minutes: 2);
  static const operationLimit = 64;
  final Future<void> Function(Notebook) save;
  final void Function(Object?) onErrorChanged;
  ({Notebook note, Future<Notebook> Function()? prepare})? _pending;
  Future<void>? _running;
  Timer? _timer;
  int _operations = 0;
  (Object, StackTrace)? _failure;

  Object? get error => _failure?.$1;

  bool get hasPendingChanges =>
      _running != null || _pending != null || _failure != null;

  void schedule(Notebook note, {Future<Notebook> Function()? prepare}) {
    _pending = (note: note, prepare: prepare);
    _operations++;
    if (_operations == 1) {
      _timer = Timer(maxDirtyAge, _checkpoint);
    } else if (_operations == operationLimit) {
      // Never start storage encoding inside the stroke commit callback.
      _timer?.cancel();
      _timer = Timer(Duration.zero, _checkpoint);
    }
  }

  void _checkpoint() {
    _timer?.cancel();
    _timer = null;
    _running ??= _write().whenComplete(() {
      _running = null;
      // Only a checkpoint which fell due during the write may run now.
      // A fresh edit with its own deadline stays pending.
      if (_pending != null && _timer == null) _checkpoint();
    });
  }

  void _clearPending() {
    _pending = null;
    _operations = 0;
    _timer?.cancel();
    _timer = null;
  }

  Future<void> _write() async {
    final (:note, :prepare) = _pending!;
    _clearPending();
    try {
      await save(prepare == null ? note : await prepare());
      _failure = null;
      // Only a successful write can subsume the identical immutable state.
      if (identical(_pending?.note, note)) _clearPending();
    } catch (error, stack) {
      _failure = (error, stack);
    }
    onErrorChanged(error);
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
    if (_failure case final failure?) {
      Error.throwWithStackTrace(failure.$1, failure.$2);
    }
  }
}
