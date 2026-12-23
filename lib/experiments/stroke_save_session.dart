import 'dart:async';

import '../core/models.dart';
import '../data/library_repository.dart';

class InkReservation {
  InkReservation._(this.sequence, this.pageId);
  final int sequence;
  final String pageId;
}

class _Slot {
  _Slot(this.token);
  final InkReservation token;
  bool complete = false;
}

/// Disabled experiment: must be the SOLE write path for this notebook/session.
/// It is not installed by the editor and does not govern other repositories or
/// processes. The limit covers accepted ink strokes, not arbitrary edits/batches.
class StrokeSaveSession {
  StrokeSaveSession._(this.repository, this.noteId, this._working)
    : _durable = _working,
      _epoch = repository.restoreEpoch;
  static final Expando<bool> _owners = Expando();
  static StrokeSaveSession open(
    LibraryRepository repository,
    String noteId, {
    required bool enableExperimentalSession,
  }) {
    if (!enableExperimentalSession) {
      throw ArgumentError('Explicit opt-in required');
    }
    final note = repository.notebook(noteId);
    if (note == null) throw StateError('Missing notebook');
    if (_owners[repository] == true) {
      throw StateError('Repository already has a stroke-save session');
    }
    _owners[repository] = true;
    return StrokeSaveSession._(repository, noteId, note);
  }

  final LibraryRepository repository;
  final String noteId;
  final int _epoch;
  Notebook _working, _durable;
  final Map<int, _Slot> _slots = {};
  int _sequence = 0;
  bool _closed = false, _closing = false, _detachedForRecovery = false;
  Future<bool>? _saving;
  Future<bool>? _closeFuture;
  Object? lastError;
  Notebook get workingNotebook => _working;
  int get unacknowledgedStrokes => _slots.length;
  int get activeStrokes => _slots.values.where((s) => !s.complete).length;
  int get completedUnacknowledged =>
      _slots.values.where((s) => s.complete).length;
  bool get isSaving => _saving != null;
  Future<bool>? get currentSave => _saving;
  void _open() {
    if (_closed || _closing) throw StateError('Session closing or closed');
  }

  /// Call BEFORE accepting/rendering a new ink stroke. Null is explicit
  /// backpressure, not permission to display and silently discard extra input.
  InkReservation? beginInkStroke(String pageId) {
    _open();
    if (!_working.pages.any((p) => p.id == pageId)) {
      throw ArgumentError('Unknown page');
    }
    if (_slots.length >= 20) return null;
    final token = InkReservation._(++_sequence, pageId);
    _slots[token.sequence] = _Slot(token);
    return token;
  }

  _Slot _active(InkReservation token) {
    final slot = _slots[token.sequence];
    if (slot == null || !identical(slot.token, token) || slot.complete) {
      throw StateError('No active reservation');
    }
    return slot;
  }

  void cancelInkStroke(InkReservation token) {
    _open();
    _active(token);
    _slots.remove(token.sequence);
  }

  void finishInkStroke(InkReservation token, NoteObject ink) {
    _open();
    final slot = _active(token);
    if (ink.type != ObjectType.ink ||
        ink.points.isEmpty ||
        ink.points.length > 100000 ||
        ink.crossPageId != null ||
        _working.pages.any((p) => p.objects.any((o) => o.id == ink.id))) {
      throw ArgumentError(
        'Only one new independent ink stroke is accepted; bulk/linked edits need another path',
      );
    }
    // Validate constant-size metadata and scan points without allocating a second
    // point/JSON graph. This is O(points), not a hard event-loop time guarantee.
    NoteObject.fromJson(ink.copyWith(points: const []).toJson());
    for (final point in ink.points) {
      if (!point.x.isFinite ||
          !point.y.isFinite ||
          point.x.abs() > 1e9 ||
          point.y.abs() > 1e9 ||
          !point.time.isFinite ||
          point.time.abs() > 1e15 ||
          !point.pressure.isFinite ||
          point.pressure.abs() > 1e15 ||
          !point.tilt.isFinite ||
          point.tilt.abs() > 1e15 ||
          !point.orientation.isFinite ||
          point.orientation.abs() > 1e15) {
        throw const FormatException(
          'Ink point exceeds readable numeric limits',
        );
      }
    }
    final pages = _working.pages
        .map(
          (p) => p.id == token.pageId
              ? p.copyWith(objects: [...p.objects, ink])
              : p,
        )
        .toList();
    _working = _working.copyWith(pages: pages);
    slot.complete = true;
    if (completedUnacknowledged >= 10 && _saving == null && lastError == null) {
      unawaited(flush());
    }
  }

  /// Starts one asynchronous repository save. Input can continue within the same
  /// twenty slots. Failure keeps every slot and immutable working model intact.
  Future<bool> flush() {
    if (_closed) return Future.value(false);
    if (_saving != null) return _saving!;
    final captured = _slots.values
        .where((s) => s.complete)
        .map((s) => s.token.sequence)
        .toSet();
    if (captured.isEmpty) {
      if (repository.restoreEpoch != _epoch ||
          !identical(repository.notebook(noteId), _durable)) {
        lastError = StateError(
          'Notebook changed outside the exclusive session',
        );
        return Future.value(false);
      }
      return Future.value(true);
    }
    final snapshot = _working;
    final completion = Completer<bool>();
    _saving = completion.future;
    lastError = null;
    () async {
      var success = false;
      try {
        if (repository.restoreEpoch != _epoch ||
            !identical(repository.notebook(noteId), _durable)) {
          throw StateError(
            'Notebook changed outside the exclusive session; export working snapshot before reopening',
          );
        }
        await repository.saveNotebook(
          snapshot,
          expectedRestoreEpoch: _epoch,
          expectedPrevious: _durable,
        );
        _durable = snapshot;
        for (final sequence in captured) {
          _slots.remove(sequence);
        }
        success = true;
      } catch (error) {
        lastError = error;
      } finally {
        _saving = null;
        completion.complete(success);
        if (success && !_closing && completedUnacknowledged >= 10) {
          unawaited(flush());
        }
      }
    }();
    return completion.future;
  }

  /// Explicitly transfers the complete immutable working model for rescue.
  /// This is NOT a save or acknowledgement; unacknowledged counters remain.
  /// The caller must export/retain the returned snapshot before discarding it.
  Notebook detachForRecovery() {
    _open();
    if (_saving != null || _closeFuture != null || activeStrokes != 0) {
      throw StateError(
        'Finish/cancel active strokes and await saving before recovery transfer',
      );
    }
    _closed = true;
    _detachedForRecovery = true;
    _owners[repository] = false;
    return _working;
  }

  /// Lifecycle callbacks are best effort; process termination can interrupt this.
  Future<bool> flushForBackground() => flush();
  Future<bool> close() {
    if (_closed) return Future.value(!_detachedForRecovery);
    if (_closeFuture != null) return _closeFuture!;
    if (activeStrokes > 0) {
      return Future.error(
        StateError('Finish or cancel active strokes before closing'),
      );
    }
    _closing = true;
    final completion = Completer<bool>();
    _closeFuture = completion.future;
    () async {
      var success = false;
      try {
        do {
          if (!await flush()) return;
        } while (completedUnacknowledged > 0);
        _closed = true;
        _owners[repository] = false;
        success = true;
      } finally {
        if (!success) _closing = false;
        _closeFuture = null;
        completion.complete(success);
      }
    }();
    return completion.future;
  }
}
