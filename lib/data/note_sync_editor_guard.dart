import 'dart:async';

typedef NoteSyncEditorBarrier = Future<void> Function(
  Future<void> Function() apply,
);

class NoteSyncEditorBusyException implements Exception {
  const NoteSyncEditorBusyException();
  @override
  String toString() => '编辑器正在处理其他操作，暂缓同步应用';
}

/// Uses the foreground's existing writer; it never opens another repository.
class NoteSyncEditorGuard {
  NoteSyncEditorGuard._();
  static final _instances = Expando<NoteSyncEditorGuard>('note-sync-editors');
  factory NoteSyncEditorGuard.forRepository(Object repository) =>
      _instances[repository] ??= NoteSyncEditorGuard._();

  final _editors = <String, Map<Object, NoteSyncEditorBarrier>>{};
  final _opening = <String, Set<Object>>{};
  final _publicationWatchers = <String, Map<Object, void Function()>>{};
  final _availabilityListeners = <void Function()>{};
  Future<void>? _tail;
  // A null note set covers the whole repository, including unmounted notes.
  ({Set<String>? noteIds, Future<void> released})? _admitted;

  bool isOpenOrOpening(String noteId) =>
      (_opening[noteId]?.isNotEmpty ?? false) ||
      (_editors[noteId]?.isNotEmpty ?? false);

  void addAvailabilityListener(void Function() listener) =>
      _availabilityListeners.add(listener);

  void removeAvailabilityListener(void Function() listener) =>
      _availabilityListeners.remove(listener);

  void _notifyAvailability() {
    for (final listener in _availabilityListeners.toList()) {
      listener();
    }
  }

  /// Reserves the handoff from a catalog read to a mounted editor. An already
  /// admitted application covering this note finishes first; later applications
  /// defer until the caller has mounted the editor or abandoned opening it.
  ({Future<void> ready, void Function() close}) beginOpening(String noteId) {
    final token = Object();
    (_opening[noteId] ??= {}).add(token);
    final admitted = _admitted;
    final ready =
        admitted != null &&
            (admitted.noteIds == null || admitted.noteIds!.contains(noteId))
        ? admitted.released
        : Future<void>.value();
    _notifyAvailability();
    return (
      ready: ready,
      close: () {
        final entries = _opening[noteId];
        final changed = entries?.remove(token) ?? false;
        if (entries?.isEmpty ?? false) _opening.remove(noteId);
        if (changed) _notifyAvailability();
      },
    );
  }

  void Function() register(String noteId, NoteSyncEditorBarrier barrier) {
    final token = Object();
    (_editors[noteId] ??= {})[token] = barrier;
    _notifyAvailability();
    return () {
      final entries = _editors[noteId];
      final changed = entries?.remove(token) != null;
      if (entries?.isEmpty ?? false) _editors.remove(noteId);
      if (changed) _notifyAvailability();
    };
  }

  /// Installed only inside an admitted editor barrier. The editor owns both
  /// its final write protection and its release when that barrier completes.
  void Function() watchPublication(
    String noteId,
    void Function() beforePublish,
  ) {
    final token = Object();
    (_publicationWatchers[noteId] ??= {})[token] = beforePublish;
    return () {
      final entries = _publicationWatchers[noteId];
      entries?.remove(token);
      if (entries?.isEmpty ?? false) _publicationWatchers.remove(noteId);
    };
  }

  /// Synchronous admission immediately before the durable content write. Any
  /// rejection unwinds the existing save barriers, including earlier owners.
  void beforePublish(Iterable<String> noteIds) {
    for (final id in noteIds.toSet().toList()..sort()) {
      for (final callback in _publicationWatchers[id]?.values.toList() ?? []) {
        callback();
      }
    }
  }

  Future<T> withSavedEditor<T>(String noteId, Future<T> Function() apply) =>
      withSavedEditors([noteId], apply);

  /// Background merging never admits an editor barrier. Check after acquiring
  /// the same owner queue, so an editor opening during preparation also defers.
  Future<T> withUnopenedNote<T>(String noteId, Future<T> Function() apply) =>
      _withSavedEditors(() => [noteId], apply, deferOpenEditors: true);

  /// Acquire the owner queue once for a related multi-notebook transaction.
  /// Nesting withSavedEditor calls would wait on this same queue indefinitely.
  Future<T> withSavedEditors<T>(
    Iterable<String> noteIds,
    Future<T> Function() apply,
  ) => _withSavedEditors(() => noteIds, apply);

  /// Source preparation covers whichever editors are mounted when its turn is
  /// admitted, including an editor opened while a previous apply was draining.
  Future<T> withAllSavedEditors<T>(Future<T> Function() apply) =>
      _withSavedEditors(
        () => {..._editors.keys, ..._opening.keys},
        apply,
        allEditors: true,
      );

  Future<T> _withSavedEditors<T>(
    Iterable<String> Function() noteIds,
    Future<T> Function() apply, {
    bool deferOpenEditors = false,
    bool allEditors = false,
  }) async {
    final previous = _tail;
    final released = Completer<void>();
    _tail = released.future;
    try {
      if (previous != null) await previous;
      final ids = noteIds().toSet().toList()..sort();
      final barriers = <NoteSyncEditorBarrier>[];
      for (final id in ids) {
        if (_opening[id]?.isNotEmpty ?? false) {
          throw const NoteSyncEditorBusyException();
        }
        final entries = _editors[id]?.values.toList() ?? [];
        if (deferOpenEditors && entries.isNotEmpty) {
          throw const NoteSyncEditorBusyException();
        }
        if (entries.length > 1) throw const NoteSyncEditorBusyException();
        barriers.addAll(entries);
      }
      _admitted = (
        noteIds: allEditors ? null : ids.toSet(),
        released: released.future,
      );
      Future<T> enter(int index) async {
        if (index == barriers.length) return apply();
        var invoked = false;
        late T result;
        await barriers[index](() async {
          if (invoked) throw StateError('同步应用屏障重复执行');
          invoked = true;
          result = await enter(index + 1);
        });
        if (!invoked) throw StateError('编辑器未完成同步应用屏障');
        return result;
      }

      return await enter(0);
    } finally {
      if (identical(_admitted?.released, released.future)) _admitted = null;
      if (identical(_tail, released.future)) _tail = null;
      released.complete();
    }
  }
}
