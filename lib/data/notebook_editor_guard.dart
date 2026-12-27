import 'dart:async';

typedef NotebookEditorBarrier = Future<void> Function(
  Future<void> Function() apply,
);

class NotebookEditorBusyException implements Exception {
  const NotebookEditorBusyException();
  @override
  String toString() => '编辑器正在处理其他操作，请稍后重试';
}

/// Uses the foreground's existing writer; it never opens another repository.
class NotebookEditorGuard {
  NotebookEditorGuard._();
  static final _instances = Expando<NotebookEditorGuard>('notebook-editors');
  factory NotebookEditorGuard.forRepository(Object repository) =>
      _instances[repository] ??= NotebookEditorGuard._();

  final _editors = <String, Map<Object, NotebookEditorBarrier>>{};
  final _opening = <String, Set<Object>>{};
  final _publicationWatchers = <String, Map<Object, void Function()>>{};
  Future<void>? _tail;
  ({Set<String> noteIds, Future<void> released})? _admitted;

  /// Reserves the handoff from a catalog read to a mounted editor. An already
  /// admitted application covering this note finishes first; later applications
  /// defer until the caller has mounted the editor or abandoned opening it.
  ({Future<void> ready, void Function() close}) beginOpening(String noteId) {
    final token = Object();
    (_opening[noteId] ??= {}).add(token);
    final admitted = _admitted;
    final ready = admitted != null && admitted.noteIds.contains(noteId)
        ? admitted.released
        : Future<void>.value();
    return (
      ready: ready,
      close: () {
        final entries = _opening[noteId];
        entries?.remove(token);
        if (entries?.isEmpty ?? false) _opening.remove(noteId);
      },
    );
  }

  void Function() register(String noteId, NotebookEditorBarrier barrier) {
    final token = Object();
    (_editors[noteId] ??= {})[token] = barrier;
    return () {
      final entries = _editors[noteId];
      entries?.remove(token);
      if (entries?.isEmpty ?? false) _editors.remove(noteId);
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

  /// Acquire one save barrier for related local-window changes.
  Future<T> withSavedEditors<T>(
    Iterable<String> noteIds,
    Future<T> Function() apply,
  ) async {
    final previous = _tail;
    final released = Completer<void>();
    _tail = released.future;
    try {
      if (previous != null) await previous;
      final ids = noteIds.toSet().toList()..sort();
      final barriers = <NotebookEditorBarrier>[];
      for (final id in ids) {
        if (_opening[id]?.isNotEmpty ?? false) {
          throw const NotebookEditorBusyException();
        }
        final entries = _editors[id]?.values.toList() ?? [];
        if (entries.length > 1) throw const NotebookEditorBusyException();
        barriers.addAll(entries);
      }
      _admitted = (noteIds: ids.toSet(), released: released.future);
      Future<T> enter(int index) async {
        if (index == barriers.length) return apply();
        var invoked = false;
        late T result;
        await barriers[index](() async {
          if (invoked) throw StateError('笔记写入屏障重复执行');
          invoked = true;
          result = await enter(index + 1);
        });
        if (!invoked) throw StateError('编辑器未完成笔记写入屏障');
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
