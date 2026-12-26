import 'dart:collection';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/foundation.dart';

import 'continuous_layout.dart';
import 'geometry.dart';
import 'ink.dart';
import 'ink_compaction.dart';
import 'models.dart';
import 'paper_appearance.dart';
import 'scribble_eraser.dart';
import 'scribble_contact.dart';

class _EditorSnapshot {
  _EditorSnapshot(
    this.notebook,
    this.pageId,
    Map<String, Set<String>> selection,
  ) : selection = {
        for (final entry in selection.entries) entry.key: Set.of(entry.value),
      };
  final Notebook notebook;
  final String pageId;
  final Map<String, Set<String>> selection;
}

class _EditCommand {
  _EditCommand(this.label, this.before, this.after);
  final String label;
  final _EditorSnapshot before, after;
}

/// Clipboard objects are immutable and retain original asset identifiers.
/// Pasting creates new object/group IDs while sharing immutable resources.
class EditorClipboard {
  List<NoteObject> _objects = const [];
  bool _acrossPages = false;
  int _revision = 0;
  int get revision => _revision;
  List<NoteObject> get objects => _objects;
  bool get isEmpty => _objects.isEmpty;
  void set(Iterable<NoteObject> objects) {
    _objects = List.unmodifiable(objects);
    _acrossPages = false;
    _revision++;
  }

  void clear() {
    _objects = const [];
    _acrossPages = false;
    _revision++;
  }
}

enum PaperStyleScope { currentPage, allPages, newPages }

class EditorController extends ChangeNotifier {
  EditorController(
    Notebook notebook, {
    this.onChanged,
    this.historyLimit = 128,
    this.automaticBlankPages = 0,
    bool notebookComplete = true,
    EditorClipboard? clipboard,
  }) : _notebook = notebook,
       _notebookComplete = notebookComplete,
       _openingPageId = notebookComplete ? null : notebook.pages.single.id,
       clipboard = clipboard ?? sharedClipboard {
    if (notebook.pages.isEmpty) throw ArgumentError('笔记至少需要一页');
    if (automaticBlankPages < 0 || automaticBlankPages > 10) {
      throw ArgumentError.value(automaticBlankPages, 'automaticBlankPages');
    }
    if (!notebookComplete) {
      final first = notebook.pages.single;
      for (final object in first.objects) {
        if (object.crossPageId != null) {
          _openingProtectedObjects[object.id] = object;
        }
      }
      notebook = notebook.copyWith(
        pages: [
          first.copyWith(
            objects: [
              for (final object in first.objects)
                _openingProtectedObjects.containsKey(object.id)
                    ? object.copyWith(locked: true)
                    : object,
            ],
          ),
        ],
      );
    }
    _notebook = _extendPages(notebook);
    _index.rebuild(page.objects);
  }
  static final EditorClipboard sharedClipboard = EditorClipboard();
  final void Function(Notebook)? onChanged;
  final int historyLimit;
  final int automaticBlankPages;
  final EditorClipboard clipboard;
  Notebook _notebook;
  bool _notebookComplete;
  final String? _openingPageId;
  final _openingProtectedObjects = <String, NoteObject>{};
  final _openingOriginalObjects = <String, NoteObject>{};
  Notebook? _completedOpeningBaseline;
  bool get notebookComplete => _notebookComplete;
  bool get hasOpeningProtectedSelection =>
      !_notebookComplete && selection.any(_openingProtectedObjects.containsKey);
  static NotePage _restoreOpeningPage(
    NotePage page,
    Map<String, NoteObject> originals,
  ) => originals.isEmpty
      ? page
      : page.copyWith(
          objects: [
            for (final object in page.objects) originals[object.id] ?? object,
          ],
        );

  Notebook get recoverableNotebook => _notebookComplete
      ? _notebook
      : _notebook.copyWith(
          pages: [
            for (final page in _notebook.pages)
              _restoreOpeningPage(page, _openingProtectedObjects),
          ],
        );

  /// Materialize an admitted early autosave, not the potentially newer live
  /// editor state. Callers must distinguish early snapshots from later edits
  /// that intentionally delete pages back to a single paper.
  Notebook materializeOpeningSnapshot(Notebook partial) {
    final full = _completedOpeningBaseline;
    if (!_notebookComplete ||
        full == null ||
        partial.id != full.id ||
        partial.pages.length != 1 ||
        partial.pages.single.id != _openingPageId) {
      throw StateError('笔记尚未完整读取，不能保存局部快照');
    }
    final index = full.pages.indexWhere((page) => page.id == _openingPageId);
    return _extendPages(
      partial.copyWith(
        pages: [
          ...full.pages.take(index),
          _restoreOpeningPage(partial.pages.single, _openingOriginalObjects),
          ...full.pages.skip(index + 1),
        ],
      ),
    );
  }

  int _pageIndex = 0;
  final Map<String, Set<String>> _selectionByPage = {};
  Set<String> get _selection => _selectionByPage.putIfAbsent(page.id, () => {});
  final SpatialIndex _index = SpatialIndex();
  final List<_EditCommand> _undo = [], _redo = [];
  _EditorSnapshot? _transaction;
  String _transactionLabel = '';
  int revision = 0;
  int committedRevision = 0;
  Notebook get notebook => _notebook;
  int get pageIndex => _pageIndex;
  NotePage get page => _notebook.pages[_pageIndex];
  Set<String> get selection => UnmodifiableSetView(_selection);
  bool get hasSelection => _selectionByPage.values.any((ids) => ids.isNotEmpty);
  Map<String, Set<String>> get selectionByPage => Map.unmodifiable({
    for (final entry in _selectionByPage.entries)
      if (entry.value.isNotEmpty)
        entry.key: Set<String>.unmodifiable(entry.value),
  });
  Set<String> selectionForPage(String pageId) =>
      Set.unmodifiable(_selectionByPage[pageId] ?? const <String>{});

  final Map<String, ({String pageId, String objectId, Offset origin})>
  _viewSources = {};

  /// Resolves a selection view to its current, page-local stored object.
  ({String pageId, String objectId, NoteObject object})? resolveSelectionObject(
    String viewId,
  ) {
    final local = page.objects.where((o) => o.id == viewId).firstOrNull;
    if (local != null) {
      return (pageId: page.id, objectId: local.id, object: local);
    }
    final source = _viewSources[viewId];
    if (source == null) return null;
    final sourcePage = _notebook.pages
        .where((p) => p.id == source.pageId)
        .firstOrNull;
    final object = sourcePage?.objects
        .where((o) => o.id == source.objectId)
        .firstOrNull;
    if (object == null) return null;
    return (pageId: source.pageId, objectId: object.id, object: object);
  }

  String _viewId(
    Set<String> realIds,
    String pageId,
    String objectId,
    String focusId,
    Offset origin,
  ) {
    var id =
        'selection:${focusId.length}:$focusId:${pageId.length}:$pageId:${objectId.length}:$objectId';
    while (realIds.contains(id)) {
      id = ':$id';
    }
    _viewSources[id] = (pageId: pageId, objectId: objectId, origin: origin);
    return id;
  }

  List<({int pageIndex, NoteObject object, NoteObject view})> _selectedRecords(
    Notebook note,
    Map<String, Set<String>> selection,
    String focusId,
  ) {
    if (!selection.values.any((ids) => ids.isNotEmpty)) return [];
    final focus = note.pages.indexWhere((p) => p.id == focusId);
    // Off-page views need document coordinates and collision-safe synthetic
    // IDs. Local selection (including copy) needs neither full-library scan.
    late final layout = ContinuousPageLayout(note.pages);
    late final origin = layout.offsetOf(focus < 0 ? 0 : focus);
    late final realIds = note.pages
        .expand((p) => p.objects)
        .map((o) => o.id)
        .toSet();
    final seen = <String>{};
    return [
      for (var i = 0; i < note.pages.length; i++)
        if (selection[note.pages[i].id]?.isNotEmpty ?? false)
          for (final object in note.pages[i].objects)
            if ((selection[note.pages[i].id]?.contains(object.id) ?? false) &&
                (object.crossPageId == null || seen.add(object.crossPageId!)))
              (
                pageIndex: i,
                object: object,
                view: i == focus
                    ? object
                    : object.copyWith(
                        id: _viewId(
                          realIds,
                          note.pages[i].id,
                          object.id,
                          focusId,
                          origin,
                        ),
                        position: object.position + layout.offsetOf(i) - origin,
                      ),
              ),
    ];
  }

  Notebook? _selectedNotebook;
  String? _selectedFocus;
  int _selectedRevision = -1, _selectedIdsRevision = -1;
  List<NoteObject> _selectedViews = const [];
  List<NoteObject> get selectedObjects {
    if (!identical(_selectedNotebook, _notebook) ||
        _selectedFocus != page.id ||
        _selectedRevision != revision ||
        _selectedIdsRevision != _selectionRevision) {
      _selectedViews = _selectedRecords(
        _notebook,
        _selectionByPage,
        page.id,
      ).map((record) => record.view).toList();
      _selectedNotebook = _notebook;
      _selectedFocus = page.id;
      _selectedRevision = revision;
      _selectedIdsRevision = _selectionRevision;
    }
    // Preserve the original caller-owned list contract.
    return List.of(_selectedViews);
  }

  Rect? get selectionBounds => selectionBoundsOf(selectedObjects);
  SpatialIndex get spatialIndex => _index;
  bool get canUndo => _undo.isNotEmpty;
  bool get canRedo => _redo.isNotEmpty;
  bool get hasTransaction => _transaction != null;
  String? get undoLabel => _undo.isEmpty ? null : _undo.last.label;
  String? get redoLabel => _redo.isEmpty ? null : _redo.last.label;
  int get undoCount => _undo.length;

  Notebook _extendPages(Notebook value) {
    if (!_notebookComplete) return value;
    if (automaticBlankPages == 0 || value.scratchpadMode) return value;
    final chapterPages = <String>{};
    final pendingChapters = List<NoteChapter>.of(value.chapters);
    while (pendingChapters.isNotEmpty) {
      final chapter = pendingChapters.removeLast();
      chapterPages.add(chapter.pageId);
      pendingChapters.addAll(chapter.children);
    }
    final pages = value.pages.map((page) {
      if (page.automaticBlank &&
          (!page.isBlank ||
              page.bookmarked ||
              page.label.isNotEmpty ||
              chapterPages.contains(page.id))) {
        return page.copyWith(automaticBlank: false);
      }
      return page;
    }).toList();
    var trailing = 0;
    for (final page in pages.reversed) {
      if (!page.automaticBlank || !page.isBlank) break;
      trailing++;
    }
    // Keep an explicitly created page even for an otherwise empty notebook.
    if (trailing == pages.length) {
      pages[0] = pages[0].copyWith(automaticBlank: false);
      trailing--;
    }
    if (trailing > automaticBlankPages) {
      pages.removeRange(
        pages.length - trailing + automaticBlankPages,
        pages.length,
      );
    }
    final template = pages.last;
    while (trailing < automaticBlankPages) {
      pages.add(
        value.newPageStyle?.createPage(automaticBlank: true) ??
            NotePage(
              id: newId('page'),
              width: template.width,
              height: template.height,
              background: template.background.kind.hasSource
                  ? const PageBackground()
                  : template.background,
              automaticBlank: true,
            ),
      );
      trailing++;
    }
    if (listEquals(pages, value.pages)) return value;
    return value.copyWith(pages: pages);
  }

  _EditorSnapshot _snapshot() =>
      _EditorSnapshot(_notebook, page.id, _selectionByPage);
  void _notify() {
    revision++;
    _selectedNotebook = null;
    _selectedViews = const [];
    notifyListeners();
  }

  void _restore(_EditorSnapshot snapshot, {String? preferredPageId}) {
    final previousPage = page;
    _notebook = _extendPages(snapshot.notebook);
    // Content history must not replay the navigation performed before that
    // edit. Keep the viewed page while it exists; a removed page falls back to
    // the command's valid page, allowing the canvas to reposition only then.
    var target = preferredPageId == null
        ? -1
        : _notebook.pages.indexWhere((p) => p.id == preferredPageId);
    if (target < 0) {
      target = _notebook.pages.indexWhere((p) => p.id == snapshot.pageId);
    }
    _pageIndex = target < 0 ? 0 : target;
    _selectionByPage
      ..clear()
      ..addAll({
        for (final entry in snapshot.selection.entries)
          entry.key: Set.of(entry.value),
      });
    _pruneSelection();
    _updatePageIndex(previousPage);
  }

  void _pruneSelection() {
    final pages = {for (final p in _notebook.pages) p.id: p};
    _selectionByPage.removeWhere((id, selected) {
      if (_notebook.scratchpadMode && id != page.id) return true;
      final p = pages[id];
      if (p == null) return true;
      final ids = p.objects.map((o) => o.id).toSet();
      selected.removeWhere((id) => !ids.contains(id));
      return selected.isEmpty;
    });
  }

  void _record(String label, _EditorSnapshot before) {
    _undo.add(_EditCommand(label, before, _snapshot()));
    if (_undo.length > historyLimit) _undo.removeAt(0);
    _redo.clear();
    committedRevision++;
    onChanged?.call(_notebook);
  }

  void _apply(
    String label,
    Notebook next, {
    int? pageIndex,
    Set<String>? selection,
    Map<String, Set<String>>? selectionByPage,
    bool notify = true,
    List<NoteObject>? appendedToCurrentPage,
  }) {
    if (identical(next, _notebook)) return;
    if (!_notebookComplete &&
        (next.pages.length != 1 ||
            next.pages.single.id != _openingPageId ||
            next.pages.single.size != page.size)) {
      throw StateError('页面结构操作需要先读取完整笔记');
    }
    // A page insertion/reorder/resize changes document-space placement. Keep
    // each visible view exactly where it is on its paper, but detach identities
    // whose old shared coordinates no longer describe the new layout.
    if (appendedToCurrentPage == null) {
      final oldLayout = ContinuousPageLayout(_notebook.pages);
      final newLayout = ContinuousPageLayout(next.pages);
      final newBounds = {
        for (var i = 0; i < next.pages.length; i++)
          next.pages[i].id: newLayout.bounds[i],
      };
      final topologyChanged = _notebook.pages.asMap().entries.any(
        (entry) => newBounds[entry.value.id] != oldLayout.bounds[entry.key],
      );
      if (topologyChanged) {
        next = next.copyWith(
          pages: [
            for (final page in next.pages)
              page.objects.any((o) => o.crossPageId != null)
                  ? page.copyWith(
                      objects: page.objects
                          .map(
                            (o) => o.crossPageId == null
                                ? o
                                : o.copyWith(crossPageId: null),
                          )
                          .toList(),
                    )
                  : page,
          ],
        );
      }
    }
    final before = _snapshot(), previousPage = page;
    _notebook = _extendPages(next).copyWith(updatedAt: DateTime.now().toUtc());
    if (pageIndex != null) _pageIndex = pageIndex;
    _pageIndex = _pageIndex.clamp(0, _notebook.pages.length - 1);
    if (selection != null) {
      _selectionByPage
        ..clear()
        ..[page.id] = Set.of(selection);
    }
    if (selectionByPage != null) {
      _selectionByPage
        ..clear()
        ..addAll({
          for (final entry in selectionByPage.entries)
            entry.key: Set.of(entry.value),
        });
    }
    if (appendedToCurrentPage == null) {
      _pruneSelection();
      _updatePageIndex(previousPage);
    } else {
      // Existing page objects, their IDs and their geometry are unchanged.
      for (final object in appendedToCurrentPage) {
        _index.insert(object);
      }
    }
    if (_transaction == null) _record(label, before);
    if (notify) _notify();
  }

  void _updatePageIndex(NotePage previousPage) {
    if (identical(previousPage, page)) return;
    if (previousPage.id != page.id) {
      _index.rebuild(page.objects);
    } else {
      // A local edit preserves the identity and order of both outer runs.
      // Diff only the middle; a split can change its length and a reorder
      // can retain IDs inside it.
      final before = previousPage.objects, after = page.objects;
      var start = 0, oldEnd = before.length, newEnd = after.length;
      while (start < oldEnd &&
          start < newEnd &&
          identical(before[start], after[start])) {
        start++;
      }
      while (oldEnd > start &&
          newEnd > start &&
          identical(before[oldEnd - 1], after[newEnd - 1])) {
        oldEnd--;
        newEnd--;
      }
      final previous = {
        for (var i = start; i < oldEnd; i++) before[i].id: before[i],
      };
      final ids = <String>{};
      for (var i = start; i < newEnd; i++) {
        final object = after[i];
        ids.add(object.id);
        if (!identical(previous[object.id], object)) _index.insert(object);
      }
      for (final id in previous.keys) {
        if (!ids.contains(id)) _index.remove(id);
      }
    }
  }

  Notebook _withPage(NotePage value) {
    final pages = List<NotePage>.of(_notebook.pages);
    pages[_pageIndex] = value;
    return _notebook.copyWith(pages: pages);
  }

  /// Live transforms/erasures stay private until this transaction commits.
  /// Navigation taking over a single-finger edit must call cancelTransaction.
  Object beginTransaction([String label = '编辑对象']) {
    if (_transaction != null) throw StateError('已有未结束的编辑事务');
    _crossPageCarriers = {};
    _crossPageTargets = {};
    _transaction = _snapshot();
    _transactionLabel = label;
    return _transaction!;
  }

  bool ownsTransaction(Object? transaction) =>
      transaction != null && identical(_transaction, transaction);

  void commitTransaction() {
    finishCrossPageMove();
    final before = _transaction;
    if (before == null) return;
    _transaction = null;
    _transactionViewsOwner = null;
    _transactionViews = const [];
    if (!identical(before.notebook, _notebook)) {
      _record(_transactionLabel, before);
    }
    _notify();
  }

  void cancelTransaction() {
    final before = _transaction;
    if (before == null) return;
    _transaction = null;
    _transactionViewsOwner = null;
    _transactionViews = const [];
    _restore(before);
    _notify();
  }

  /// Returns a stable baseline for control-handle previews.
  _EditorSnapshot? _transactionViewsOwner;
  List<NoteObject> _transactionViews = const [];
  List<NoteObject> get transactionObjects {
    final before = _transaction;
    if (before == null) return selectedObjects;
    if (!identical(before, _transactionViewsOwner)) {
      _transactionViewsOwner = before;
      _transactionViews = _selectedRecords(
        before.notebook,
        before.selection,
        before.pageId,
      ).map((record) => record.view).toList();
    }
    return List.of(_transactionViews);
  }

  void undo() {
    cancelTransaction();
    if (_undo.isEmpty) return;
    final command = _undo.removeLast();
    _redo.add(command);
    _restore(command.before, preferredPageId: page.id);
    committedRevision++;
    onChanged?.call(_notebook);
    _notify();
  }

  void redo() {
    cancelTransaction();
    if (_redo.isEmpty) return;
    final command = _redo.removeLast();
    _undo.add(command);
    _restore(command.after, preferredPageId: page.id);
    committedRevision++;
    onChanged?.call(_notebook);
    _notify();
  }

  void _remapHistory(Notebook Function(Notebook) merge) {
    _EditorSnapshot snapshot(_EditorSnapshot value) =>
        _EditorSnapshot(merge(value.notebook), value.pageId, value.selection);
    _EditCommand command(_EditCommand value) => _EditCommand(
      value.label,
      snapshot(value.before),
      snapshot(value.after),
    );
    final undo = _undo.map(command).toList(),
        redo = _redo.map(command).toList();
    _undo
      ..clear()
      ..addAll(undo);
    _redo
      ..clear()
      ..addAll(redo);
  }

  /// A library action in a different window must not erase this editor's undo
  /// stack or let an older ink snapshot move the note back to its old folder.
  void refreshLibraryMetadata(Notebook saved) {
    if (saved.id != _notebook.id) throw ArgumentError('笔记不匹配');
    final renamed = saved.title != _notebook.title;
    final updated = Map<Notebook, Notebook>.identity();
    Notebook refresh(Notebook note) => updated.putIfAbsent(
      note,
      () => note.copyWith(
        folderId: saved.folderId,
        favorite: saved.favorite,
        pinned: saved.pinned,
        title: renamed ? saved.title : null,
        updatedAt: saved.updatedAt,
      ),
    );
    _remapHistory(refresh);
    _notebook = refresh(_notebook);
    _notify();
  }

  void replaceNotebook(Notebook value) {
    cancelTransaction();
    if (value.pages.isEmpty) throw ArgumentError('笔记至少需要一页');
    _notebook = _extendPages(value);
    _viewSources.clear();
    _pageIndex = 0;
    _selectionByPage.clear();
    _undo.clear();
    _redo.clear();
    _index.rebuild(page.objects);
    _notify();
  }

  /// Add persisted off-screen pages without replaying navigation, recording an
  /// edit, replacing local ink, or losing edits in either history direction.
  /// Publish between gestures: canvas transactions retain page-index carriers.
  void completeOpening(Notebook full) {
    if (_notebookComplete) return;
    if (hasTransaction) throw StateError('请在编辑事务结束后补全页面');
    final index = full.pages.indexWhere((page) => page.id == _openingPageId);
    if (full.id != _notebook.id || index < 0) throw StateError('打开的笔记已更改');
    final indexedPage = page;
    // Adjacent undo/redo entries often reference the same immutable notebook;
    // their selections may differ, so share the notebook, not the snapshot.
    final merged = Map<Notebook, Notebook>.identity();
    Notebook merge(Notebook partial) => merged.putIfAbsent(partial, () {
      if (partial.pages.length != 1 ||
          partial.pages.single.id != _openingPageId) {
        throw StateError('未加载完整笔记时不能改变页面结构');
      }
      final restored = _restoreOpeningPage(
        partial.pages.single,
        _openingProtectedObjects,
      );
      return partial.copyWith(
        pages: [
          ...full.pages.take(index),
          restored,
          ...full.pages.skip(index + 1),
        ],
      );
    });

    // Validate all histories before mutating anything, so a failed completion
    // retains the original editable state and both recovery directions.
    final next = merge(_notebook);
    _remapHistory(merge);
    _notebookComplete = true;
    _openingOriginalObjects.addAll(_openingProtectedObjects);
    _openingProtectedObjects.clear();
    _notebook = _extendPages(next);
    _completedOpeningBaseline = _notebook;
    _pageIndex = index;
    _viewSources.clear();
    if (!identical(indexedPage, page)) _index.rebuild(page.objects);
    _notify();
  }

  void setPage(int index, {bool preserveSelection = false}) {
    if (index < 0 || index >= _notebook.pages.length || index == _pageIndex) {
      return;
    }
    cancelTransaction();
    _pageIndex = index;
    if (!preserveSelection || _notebook.scratchpadMode) {
      _selectionByPage.clear();
    }
    _index.rebuild(page.objects);
    _notify();
  }

  void rename(String title) {
    if (title.trim().isEmpty || title.trim() == _notebook.title) return;
    _apply('重命名', _notebook.copyWith(title: title.trim()));
  }

  void setScratchpadMode(bool enabled) {
    if (_notebook.scratchpadMode == enabled) return;
    cancelTransaction();
    _apply('草稿本模式', _notebook.copyWith(scratchpadMode: enabled), selection: {});
  }

  void insertPage(NotePage value, {int? at}) {
    cancelTransaction();
    if (_notebook.pages.any((p) => p.id == value.id)) {
      throw ArgumentError('重复页面 ID');
    }
    final index = (at ?? _pageIndex + 1).clamp(0, _notebook.pages.length);
    final pages = List<NotePage>.of(_notebook.pages)..insert(index, value);
    _apply(
      '插入页面',
      _notebook.copyWith(pages: pages),
      pageIndex: index,
      selection: {},
    );
  }

  List<NoteChapter> _mergedImportChapters(
    List<NotePage> pages,
    List<NoteChapter> chapters,
  ) {
    if (chapters.isEmpty) return _notebook.chapters;
    final merged = [..._notebook.chapters, ...chapters];
    NoteChapter.parseList(
      merged.map((c) => c.toJson()).toList(),
      pages.map((p) => p.id).toSet(),
    );
    return merged;
  }

  void insertPages(
    List<NotePage> values, {
    int? at,
    List<NoteChapter> chapters = const [],
  }) {
    if (values.isEmpty) return;
    cancelTransaction();
    final ids = _notebook.pages.map((p) => p.id).toSet();
    if (values.any((p) => !ids.add(p.id))) throw ArgumentError('重复页面 ID');
    final index = (at ?? _pageIndex + 1).clamp(0, _notebook.pages.length);
    final pages = List<NotePage>.of(_notebook.pages)..insertAll(index, values);
    _apply(
      '插入页面',
      _notebook.copyWith(
        pages: pages,
        chapters: _mergedImportChapters(pages, chapters),
      ),
      pageIndex: index,
      selection: {},
    );
  }

  /// Drops objects onto the target sheet and adds PDF sheets just after it.
  /// A mixed batch is one edit, including when it promotes an automatic page.
  void insertDroppedContent(
    List<NoteObject> objects,
    List<NotePage> pdfPages, {
    List<NoteChapter> chapters = const [],
  }) {
    if (pdfPages.isEmpty) {
      addObjects(objects, select: true, label: '拖入内容');
      return;
    }
    cancelTransaction();
    final index = _pageIndex;
    final pages = List<NotePage>.of(_notebook.pages);
    if (objects.isNotEmpty) {
      pages[index] = page.copyWith(objects: [...page.objects, ...objects]);
    }
    pages.insertAll(index + 1, pdfPages);
    _apply(
      '拖入内容',
      _notebook.copyWith(
        pages: pages,
        chapters: _mergedImportChapters(pages, chapters),
      ),
      pageIndex: objects.isEmpty ? index + 1 : index,
      selectionByPage: objects.isEmpty
          ? {}
          : {page.id: objects.map((object) => object.id).toSet()},
    );
  }

  void addPage({PageBackground? background, double? width, double? height}) =>
      insertPage(
        NotePage(
          id: newId('page'),
          width: width ?? _notebook.newPageStyle?.width ?? page.width,
          height: height ?? _notebook.newPageStyle?.height ?? page.height,
          background:
              background ??
              _notebook.newPageStyle?.background ??
              const PageBackground(),
        ),
      );
  void duplicatePage([int? index]) {
    cancelTransaction();
    final source = index ?? _pageIndex;
    insertPage(_notebook.pages[source].clone(), at: source + 1);
  }

  bool deletePage([int? index]) {
    if (_notebook.pages.length <= 1) return false;
    return deletePages({_notebook.pages[index ?? _pageIndex].id});
  }

  NoteChapter? _findChapter(String id, [List<NoteChapter>? nodes]) {
    for (final node in nodes ?? _notebook.chapters) {
      if (node.id == id) return node;
      final found = _findChapter(id, node.children);
      if (found != null) return found;
    }
    return null;
  }

  List<NoteChapter> _mapChapters(
    List<NoteChapter> nodes,
    List<NoteChapter> Function(NoteChapter) transform,
  ) => [
    for (final node in nodes)
      ...transform(
        node.copyWith(children: _mapChapters(node.children, transform)),
      ),
  ];

  void _setChapters(String label, List<NoteChapter> chapters) {
    if (!_notebookComplete) throw StateError('章节操作需要先读取完整笔记');
    NoteChapter.parseList(
      chapters.map((c) => c.toJson()).toList(),
      _notebook.pages.map((p) => p.id).toSet(),
    );
    cancelTransaction();
    final targets = <String>{};
    void collect(List<NoteChapter> nodes) {
      for (final node in nodes) {
        targets.add(node.pageId);
        collect(node.children);
      }
    }

    collect(chapters);
    _apply(
      label,
      _notebook.copyWith(
        chapters: chapters,
        pages: [
          for (final page in _notebook.pages)
            targets.contains(page.id) && page.automaticBlank
                ? page.copyWith(automaticBlank: false)
                : page,
        ],
      ),
    );
  }

  bool recoverPdfChapters(Notebook source, List<NoteChapter> chapters) {
    if (!identical(source, _notebook) ||
        !_notebookComplete ||
        hasTransaction ||
        source.chapters.isNotEmpty ||
        source.chaptersCleared ||
        chapters.isEmpty) {
      return false;
    }
    _setChapters('识别 PDF 章节', chapters);
    return true;
  }

  String addChapter({
    required String title,
    required String pageId,
    String? parentId,
  }) {
    if (!_notebook.pages.any((p) => p.id == pageId)) {
      throw ArgumentError('页面不存在');
    }
    if (parentId != null && _findChapter(parentId) == null) {
      throw ArgumentError('父章节不存在');
    }
    final node = NoteChapter(
      id: newId('chapter'),
      title: title.trim(),
      pageId: pageId,
      manual: true,
    );
    final chapters = parentId == null
        ? [..._notebook.chapters, node]
        : _mapChapters(
            _notebook.chapters,
            (c) => [
              c.id == parentId
                  ? c.copyWith(children: [...c.children, node])
                  : c,
            ],
          );
    _setChapters('添加章节', chapters);
    return node.id;
  }

  void renameChapter(String id, String title) {
    final node = _findChapter(id);
    if (node == null) throw ArgumentError('章节不存在');
    if (node.title == title.trim()) return;
    _setChapters(
      '重命名章节',
      _mapChapters(
        _notebook.chapters,
        (c) => [c.id == id ? c.copyWith(title: title.trim(), manual: true) : c],
      ),
    );
  }

  void deleteChapter(String id) {
    if (_findChapter(id) == null) return;
    _setChapters(
      '删除章节',
      _mapChapters(_notebook.chapters, (c) => c.id == id ? c.children : [c]),
    );
  }

  /// Index is measured in the destination siblings after removal.
  void moveChapter(String id, {String? parentId, int? index}) {
    final node = _findChapter(id);
    if (node == null) throw ArgumentError('章节不存在');
    if (parentId == id ||
        (parentId != null && _findChapter(parentId, node.children) != null)) {
      throw ArgumentError('不能移动到自身或子章节');
    }
    if (parentId != null && _findChapter(parentId) == null) {
      throw ArgumentError('父章节不存在');
    }
    final removed = _mapChapters(
      _notebook.chapters,
      (c) => c.id == id ? [] : [c],
    );
    List<NoteChapter> insert(List<NoteChapter> siblings) {
      final result = List<NoteChapter>.of(siblings);
      result.insert((index ?? result.length).clamp(0, result.length), node);
      return result;
    }

    _setChapters(
      '移动章节',
      parentId == null
          ? insert(removed)
          : _mapChapters(
              removed,
              (c) => [
                c.id == parentId ? c.copyWith(children: insert(c.children)) : c,
              ],
            ),
    );
  }

  bool deletePages(Set<String> pageIds) {
    if (pageIds.isEmpty) return false;
    cancelTransaction();
    final pages = <NotePage>[];
    var nextIndex = 0;
    for (var index = 0; index < _notebook.pages.length; index++) {
      final candidate = _notebook.pages[index];
      if (pageIds.contains(candidate.id)) continue;
      if (index < _pageIndex) nextIndex++;
      pages.add(candidate);
    }
    final removed = _notebook.pages.length - pages.length;
    if (pages.isEmpty || removed != pageIds.length) return false;
    _apply(
      removed == 1 ? '删除页面' : '删除 $removed 页',
      _notebook.copyWith(
        pages: pages,
        chapters: _mapChapters(
          _notebook.chapters,
          (c) => pageIds.contains(c.pageId) ? c.children : [c],
        ),
      ),
      pageIndex: math.min(nextIndex, pages.length - 1),
      selection: {},
    );
    return true;
  }

  /// [to] is the final index, after removal (unlike ReorderableListView's index).
  void reorderPage(int from, int to) {
    if (from == to ||
        from < 0 ||
        to < 0 ||
        from >= _notebook.pages.length ||
        to >= _notebook.pages.length) {
      return;
    }
    cancelTransaction();
    final current = page.id;
    final pages = List<NotePage>.of(_notebook.pages);
    final moving = pages.removeAt(from);
    pages.insert(to, moving);
    _apply(
      '重排页面',
      _notebook.copyWith(pages: pages),
      pageIndex: pages.indexWhere((p) => p.id == current),
    );
  }

  void updatePage(NotePage value, {String label = '页面设置'}) {
    if (value.id != page.id) throw ArgumentError('页面 ID 不匹配');
    _apply(label, _withPage(value.copyWith(automaticBlank: false)));
  }

  /// Flip to the opposite of the current sheet. A mixed document becomes
  /// uniform; the next flip returns all its sheets to the other state.
  void togglePageTheme({bool wholeDocument = false}) {
    final background = page.background;
    if (background.kind == BackgroundKind.pdf) {
      setPdfBrightnessInverted(
        !background.pdfBrightnessInverted,
        wholePdf: wholeDocument,
      );
      return;
    }
    final theme = paperLightness(paperDisplayColor(background)) < .5
        ? PaperTheme.light
        : PaperTheme.dark;
    _changePaperDisplay(
      wholeDocument: wholeDocument,
      update: (bg) => bg.theme == theme ? bg : bg.copyWith(theme: theme),
    );
  }

  void setPdfBrightnessInverted(bool inverted, {bool wholePdf = false}) {
    if (page.background.kind != BackgroundKind.pdf) return;
    _changePaperDisplay(
      wholeDocument: wholePdf,
      update: (bg) => bg.pdfBrightnessInverted == inverted
          ? bg
          : bg.copyWith(pdfBrightnessInverted: inverted),
    );
  }

  void _changePaperDisplay({
    required bool wholeDocument,
    required PageBackground Function(PageBackground) update,
  }) {
    cancelTransaction();
    final source = page.background;
    final all =
        wholeDocument && source.kind.isDocument && source.assetId != null;
    final pages = List<NotePage>.of(_notebook.pages);
    var changed = false;
    for (var i = 0; i < pages.length; i++) {
      final target = pages[i];
      final bg = target.background;
      if (i != pageIndex &&
          (!all || bg.kind != source.kind || bg.assetId != source.assetId)) {
        continue;
      }
      final next = update(bg);
      if (identical(next, bg)) continue;
      pages[i] = target.copyWith(background: next);
      changed = true;
    }
    if (changed) {
      _apply(all ? '翻转所有页' : '翻转本页', _notebook.copyWith(pages: pages));
    }
  }

  void setPaperImage(NoteObject image, Rect crop, {required bool allPages}) {
    if (image.assetId == null || image.type != ObjectType.image) {
      throw ArgumentError('图片资源无效');
    }
    cancelTransaction();
    final pages = [
      for (final target in _notebook.pages)
        if (target.id == page.id || (allPages && !target.automaticBlank))
          target.copyWith(
            automaticBlank: false,
            background: PageBackground(
              kind: BackgroundKind.image,
              assetId: image.assetId,
              color: target.background.color,
              theme: target.background.theme,
              crop: fitPaperCrop(
                imageAspect: image.width / image.height,
                paperAspect: target.width / target.height,
                selection: crop,
              ),
            ),
          )
        else
          target,
    ];
    _apply('图片背景', _notebook.copyWith(pages: pages));
  }

  NotePage _resizePaper(NotePage target, double width, double height) {
    final bg = target.background;
    if (bg.kind != BackgroundKind.image) {
      return target.copyWith(width: width, height: height);
    }
    // The previous crop already fills the old sheet. Recover the original
    // aspect without loading or decoding the attachment on each resize.
    final sourceAspect =
        target.width / target.height * bg.crop.height / bg.crop.width;
    return target.copyWith(
      width: width,
      height: height,
      background: bg.copyWith(
        crop: fitPaperCrop(
          imageAspect: sourceAspect,
          paperAspect: width / height,
          selection: bg.crop,
        ),
      ),
    );
  }

  void applyPaperStyle(
    PaperStyle style, {
    required PaperStyleScope scope,
    bool resizeOnly = false,
    bool appearanceOnly = false,
    Notebook? reflowed,
  }) {
    cancelTransaction();
    NotePage apply(NotePage target) {
      if (resizeOnly) return _resizePaper(target, style.width, style.height);
      if (!appearanceOnly) return style.applyTo(target);
      final bg = target.background;
      if (bg.kind == BackgroundKind.pdf || bg.kind == BackgroundKind.image) {
        return target;
      }
      return target.copyWith(
        background: bg.copyWith(color: style.color, theme: style.theme),
      );
    }

    if (reflowed != null) {
      // Layout may have added or removed sheets before the active one. Only
      // resize non-Markdown pages separately; source pages are already laid out.
      final next = scope == PaperStyleScope.allPages
          ? reflowed.copyWith(
              pages: [
                for (final p in reflowed.pages)
                  p.background.kind == BackgroundKind.markdown ? p : apply(p),
              ],
            )
          : reflowed;
      var index = next.pages.indexWhere((p) => p.id == page.id);
      if (index < 0) {
        // The last lines now fit on an earlier sheet. Stay in the document
        // rather than jumping to the following PDF or automatic blank.
        final positions = {for (final (i, p) in next.pages.indexed) p.id: i};
        for (var i = pageIndex - 1; i >= 0 && index < 0; --i) {
          index = positions[_notebook.pages[i].id] ?? -1;
        }
      }
      _apply('调整纸张', next, pageIndex: index);
      return;
    }
    switch (scope) {
      case PaperStyleScope.currentPage:
        _apply('当前页纸张', _withPage(apply(page).copyWith(automaticBlank: false)));
      case PaperStyleScope.allPages:
        _apply(
          '全部页面纸张',
          _notebook.copyWith(pages: _notebook.pages.map(apply).toList()),
        );
      case PaperStyleScope.newPages:
        final pages = List<NotePage>.of(_notebook.pages);
        for (var i = pages.length - 1; i >= 0; i--) {
          if (!pages[i].automaticBlank || !pages[i].isBlank) break;
          pages[i] = style.applyTo(pages[i]);
        }
        _apply('新增页面纸张', _notebook.copyWith(newPageStyle: style, pages: pages));
    }
  }

  void updateBackground(PageBackground value) =>
      updatePage(page.copyWith(background: value), label: '更改背景');
  void resizePage(double width, double height) {
    if (!width.isFinite ||
        !height.isFinite ||
        width < 1 ||
        height < 1 ||
        width > 20000 ||
        height > 20000) {
      throw ArgumentError('页面尺寸无效');
    }
    updatePage(_resizePaper(page, width, height), label: '页面尺寸');
  }

  void toggleBookmark() =>
      updatePage(page.copyWith(bookmarked: !page.bookmarked), label: '页面书签');

  void addObject(
    NoteObject object, {
    bool select = false,
    String label = '添加对象',
  }) => addObjects([object], select: select, label: label);
  void addObjects(
    List<NoteObject> objects, {
    bool select = false,
    String label = '添加对象',
  }) => addObjectsToPage(page.id, objects, select: select, label: label);

  /// Adds page-local objects without changing the viewed page or navigation.
  void addObjectsToPage(
    String pageId,
    List<NoteObject> objects, {
    bool select = false,
    String label = '添加对象',
  }) {
    if (objects.isEmpty) return;
    final index = _notebook.pages.indexWhere((p) => p.id == pageId);
    if (index < 0) throw ArgumentError.value(pageId, 'pageId', '页面不存在');
    final target = _notebook.pages[index];
    final current = index == _pageIndex;
    final existing = current
        ? _index.containsId
        : target.objects.map((o) => o.id).toSet().contains;
    final added = <String>{};
    if (objects.any((o) => existing(o.id) || !added.add(o.id))) {
      throw ArgumentError('重复对象 ID');
    }
    final pages = List<NotePage>.of(_notebook.pages);
    pages[index] = target.copyWith(objects: [...target.objects, ...objects]);
    _apply(
      label,
      _notebook.copyWith(pages: pages),
      appendedToCurrentPage: current ? objects : null,
      selectionByPage: select
          ? {pageId: objects.map((o) => o.id).toSet()}
          : null,
    );
  }

  NoteObject addInk(List<InkPoint> points, BrushPreset preset) {
    final ink = InkCompaction.compact(
      createInkStroke(points, preset.copyWith(inkVersion: currentInkVersion)),
    );
    addObject(ink, label: '书写');
    return ink;
  }

  /// A single pen gesture may cross page gaps. All clipped page-local fragments
  /// enter the history together, so one undo restores the complete gesture.
  void addInkAcrossPages(
    Map<int, List<List<InkPoint>>> fragments,
    BrushPreset preset,
  ) {
    if (fragments.isEmpty) return;
    final pages = List<NotePage>.of(_notebook.pages);
    for (final entry in fragments.entries) {
      if (entry.key < 0 || entry.key >= pages.length) {
        throw RangeError.index(entry.key, pages);
      }
      final strokes = entry.value
          .where((points) => points.isNotEmpty)
          .map(
            (points) => InkCompaction.compact(
              createInkStroke(
                points,
                preset.copyWith(inkVersion: currentInkVersion),
              ),
            ),
          )
          .toList();
      if (strokes.isNotEmpty) {
        pages[entry.key] = pages[entry.key].copyWith(
          objects: [...pages[entry.key].objects, ...strokes],
        );
      }
    }
    if (listEquals(pages, _notebook.pages)) return;
    _apply('跨页书写', _notebook.copyWith(pages: pages));
  }

  void updateObject(
    NoteObject object, {
    String label = '编辑对象',
    bool allowLocked = false,
  }) => updateObjects([object], label: label, allowLocked: allowLocked);
  void updateObjects(
    List<NoteObject> replacements, {
    String label = '编辑对象',
    bool allowLocked = false,
  }) {
    final records = _selectedRecords(_notebook, _selectionByPage, page.id);
    final recordsByView =
        <String, ({int pageIndex, NoteObject object, NoteObject view})>{};
    for (final record in records) {
      recordsByView.putIfAbsent(record.view.id, () => record);
    }
    final objectsByPage = <int, Map<String, NoteObject>>{};
    final layout = ContinuousPageLayout(_notebook.pages);
    // Replacements all read the same immutable notebook. Index linked views
    // once on demand, rather than scanning every page for each selected view.
    late final linkedObjects = () {
      final result = <String, List<(int, NoteObject)>>{};
      for (var i = 0; i < _notebook.pages.length; i++) {
        for (final object in _notebook.pages[i].objects) {
          if (object.crossPageId case final link?) {
            (result[link] ??= []).add((i, object));
          }
        }
      }
      return result;
    }();
    final byPage = <int, Map<String, NoteObject>>{};
    var geometryChanged = false;
    for (final replacement in replacements) {
      final record = recordsByView[replacement.id];
      final address = _viewSources[replacement.id];
      final index =
          record?.pageIndex ??
          (address == null
              ? _pageIndex
              : _notebook.pages.indexWhere((p) => p.id == address.pageId));
      if (index < 0) continue;
      final actualId = record?.object.id ?? address?.objectId ?? replacement.id;
      final pageObjects = objectsByPage.putIfAbsent(
        index,
        () => {
          for (final object in _notebook.pages[index].objects)
            object.id: object,
        },
      );
      final old = pageObjects[actualId];
      if (old == null ||
          (!_notebookComplete &&
              _openingProtectedObjects.containsKey(old.id)) ||
          identical(old, replacement) ||
          (old.locked && !allowLocked)) {
        continue;
      }
      final local = replacement.copyWith(
        id: actualId,
        // A single-page edit owns this page's view, not hidden linked views
        // created earlier on the continuous canvas. Undo retains the link.
        crossPageId: _notebook.scratchpadMode ? null : replacement.crossPageId,
        position:
            replacement.position -
            layout.offsetOf(index) +
            (record == null && address != null
                ? address.origin
                : layout.offsetOf(_pageIndex)),
      );
      geometryChanged =
          geometryChanged ||
          old.position != local.position ||
          old.rotation != local.rotation ||
          old.scaleX != local.scaleX ||
          old.scaleY != local.scaleY ||
          old.width != local.width ||
          old.height != local.height;
      (byPage[index] ??= {})[old.id] = local;
      if (old.crossPageId != null && !_notebook.scratchpadMode) {
        for (final (i, linked) in linkedObjects[old.crossPageId]!) {
          if (allowLocked || !linked.locked) {
            (byPage[i] ??= {})[linked.id] = local.copyWith(
              id: linked.id,
              position:
                  local.position +
                  layout.offsetOf(index) -
                  layout.offsetOf(i),
            );
          }
        }
      }
    }
    if (byPage.isEmpty) return;
    if (geometryChanged &&
        (_selectionByPage.values.where((ids) => ids.isNotEmpty).length > 1 ||
            byPage.values.any(
              (updates) => updates.values.any((o) => o.crossPageId != null),
            ))) {
      _projectUpdates(byPage, label);
      return;
    }
    _apply(
      label,
      _notebook.copyWith(
        pages: [
          for (var i = 0; i < _notebook.pages.length; i++)
            byPage.containsKey(i)
                ? _notebook.pages[i].copyWith(
                    objects: [
                      for (final old in _notebook.pages[i].objects)
                        byPage[i]![old.id] ?? old,
                    ],
                  )
                : _notebook.pages[i],
        ],
      ),
    );
  }

  /// Apply individually positioned unified selection units (alignment/spacing)
  /// through the same complete-object page projection used for dragging.
  void _projectUpdates(
    Map<int, Map<String, NoteObject>> updates,
    String label,
  ) {
    final layout = ContinuousPageLayout(_notebook.pages);
    final lists = [
      for (final p in _notebook.pages) List<NoteObject>.of(p.objects),
    ];
    final reservedIds = <Set<String>>[];
    final linkedViews = <Map<String, NoteObject>>[];
    final linkedOriginals = <String, List<(int, NoteObject)>>{};
    for (var i = 0; i < _notebook.pages.length; i++) {
      final ids = <String>{};
      final views = <String, NoteObject>{};
      for (final object in _notebook.pages[i].objects) {
        ids.add(object.id);
        if (object.crossPageId case final link?) {
          views.putIfAbsent(link, () => object);
          (linkedOriginals[link] ??= []).add((i, object));
        }
      }
      reservedIds.add(ids);
      linkedViews.add(views);
    }
    final selection = {
      for (final e in _selectionByPage.entries) e.key: Set<String>.of(e.value),
    };
    final seen = <String>{};
    final changed = <({int index, NoteObject old, NoteObject next})>[];
    for (final entry in updates.entries) {
      for (final old in _notebook.pages[entry.key].objects) {
        final next = entry.value[old.id];
        if (next == null ||
            (old.crossPageId != null && !seen.add(old.crossPageId!))) {
          continue;
        }
        changed.add((index: entry.key, old: old, next: next));
      }
    }
    final removedIds = <int, Set<String>>{};
    final removedLinks = <String>{};
    for (final record in changed) {
      (removedIds[record.index] ??= {}).add(record.old.id);
      if (record.old.crossPageId case final link?) removedLinks.add(link);
    }
    for (var i = 0; i < lists.length; i++) {
      lists[i].removeWhere((object) {
        final remove =
            (removedIds[i]?.contains(object.id) ?? false) ||
            removedLinks.contains(object.crossPageId);
        if (remove) selection[_notebook.pages[i].id]?.remove(object.id);
        return remove;
      });
    }
    final placedIds = [
      for (final objects in lists) objects.map((o) => o.id).toSet(),
    ];
    for (final record in changed) {
      final global = record.next.copyWith(
        position: record.next.position + layout.offsetOf(record.index),
      );
      final targets = layout.visiblePages(objectBounds(global), margin: 0);
      if (targets.isEmpty) {
        final originals = record.old.crossPageId == null
            ? [(record.index, record.old)]
            : linkedOriginals[record.old.crossPageId]!;
        for (final (i, original) in originals) {
          lists[i].add(original);
          placedIds[i].add(original.id);
          (selection[_notebook.pages[i].id] ??= {}).add(original.id);
        }
        continue;
      }
      final link = record.old.crossPageId ?? newId('cross');
      for (final i in targets) {
        final prior = linkedViews[i][link];
        var id = i == record.index ? record.old.id : prior?.id ?? newId('obj');
        final reusableId = i == record.index ? record.old.id : prior?.id;
        while ((reservedIds[i].contains(id) && id != reusableId) ||
            placedIds[i].contains(id)) {
          id = newId('obj');
        }
        reservedIds[i].add(id);
        placedIds[i].add(id);
        lists[i].add(
          global.copyWith(
            id: id,
            crossPageId: targets.length > 1 || record.old.crossPageId != null
                ? link
                : null,
            position: global.position - layout.offsetOf(i),
          ),
        );
        (selection[_notebook.pages[i].id] ??= {}).add(id);
      }
    }
    for (var i = 0; i < lists.length; i++) {
      final byId = {for (final o in lists[i]) o.id: o};
      lists[i] = [
        for (final original in _notebook.pages[i].objects)
          if (byId.containsKey(original.id)) byId.remove(original.id)!,
        ...byId.values,
      ];
    }
    _apply(
      label,
      _notebook.copyWith(
        pages: [
          for (var i = 0; i < lists.length; i++)
            listEquals(lists[i], _notebook.pages[i].objects)
                ? _notebook.pages[i]
                : _notebook.pages[i].copyWith(objects: lists[i]),
        ],
      ),
      selectionByPage: selection,
    );
  }

  NoteObject? objectAt(
    Offset point, {
    double tolerance = 6,
    bool includeLocked = true,
  }) {
    final ids = _index.query(
      Rect.fromCircle(center: point, radius: tolerance + 0.01),
    );
    for (final object in page.objects.reversed) {
      if (ids.contains(object.id) &&
          (includeLocked || !object.locked) &&
          hitTestObject(object, point, tolerance: tolerance)) {
        return object;
      }
    }
    return null;
  }

  void selectAt(Offset point, {bool additive = false, double tolerance = 6}) {
    final object = objectAt(point, tolerance: tolerance);
    _selectPointHit(page.id, object?.id, additive: additive);
  }

  // A point hit selects exactly the top painted object. Polygon and explicit
  // ID selection still expand linked fragments and groups.
  void _selectPointHit(String? pageId, String? id, {required bool additive}) {
    _selectionRevision++;
    if (!additive) _selectionByPage.clear();
    if (pageId != null && id != null) {
      (_selectionByPage[pageId] ??= {}).add(id);
    }
    _notify();
  }

  void selectLasso(List<Offset> polygon, {bool additive = false}) {
    final ids = _index.query(boundsOfPoints(polygon).inflate(0.01));
    _selectLassoByPage({
      page.id: page.objects.where(
        (object) =>
            ids.contains(object.id) && objectIntersectsLasso(object, polygon),
      ),
    }, additive: additive);
  }

  void _selectLassoByPage(
    Map<String, Iterable<NoteObject>> hits, {
    bool additive = false,
    Set<String>? allowedPageIds,
  }) {
    var total = 0, locked = 0;
    final requested = <String, Set<String>>{};
    for (final entry in hits.entries) {
      if ((_notebook.scratchpadMode && entry.key != page.id) ||
          (allowedPageIds != null && !allowedPageIds.contains(entry.key))) {
        continue;
      }
      final ids = requested[entry.key] = <String>{};
      for (final object in entry.value) {
        ids.add(object.id);
        total++;
        if (object.locked) locked++;
      }
    }
    _selectByPage(
      requested,
      additive: additive,
      allowedPageIds: allowedPageIds,
      includeLocked: locked * 2 > total,
    );
  }

  int _selectionRevision = 0;
  int get selectionRevision => _selectionRevision;

  void selectIds(Iterable<String> ids, {bool additive = false}) =>
      _selectByPage({page.id: ids.toSet()}, additive: additive);

  /// Restores a complete transient selection without modifying document data.
  void restoreSelection(Map<String, Set<String>> value) {
    _selectionRevision++;
    final restored = {
      for (final entry in value.entries) entry.key: Set<String>.of(entry.value),
    };
    _selectionByPage
      ..clear()
      ..addAll(restored);
    _pruneSelection();
    _notify();
  }

  void _selectByPage(
    Map<String, Set<String>> requested, {
    bool additive = false,
    Set<String>? allowedPageIds,
    bool includeLocked = true,
  }) {
    if (_notebook.scratchpadMode) {
      allowedPageIds = {page.id};
    }
    _selectionRevision++;
    final groups = <String>{}, links = <String>{};
    for (final p in _notebook.pages) {
      if (allowedPageIds != null && !allowedPageIds.contains(p.id)) continue;
      for (final o in p.objects) {
        if (!includeLocked && o.locked) continue;
        if (requested[p.id]?.contains(o.id) ?? false) {
          if (o.groupId != null) groups.add(o.groupId!);
          if (o.crossPageId != null) links.add(o.crossPageId!);
        }
      }
    }
    if (!additive) _selectionByPage.clear();
    for (final p in _notebook.pages) {
      if (allowedPageIds != null && !allowedPageIds.contains(p.id)) continue;
      for (final o in p.objects) {
        if (!includeLocked && o.locked) continue;
        if ((requested[p.id]?.contains(o.id) ?? false) ||
            (o.groupId != null && groups.contains(o.groupId)) ||
            (o.crossPageId != null && links.contains(o.crossPageId))) {
          (_selectionByPage[p.id] ??= {}).add(o.id);
        }
      }
    }
    _pruneSelection();
    _notify();
  }

  void selectLassoAcrossPages(
    List<Offset> documentPolygon, {
    bool additive = false,
    Set<String>? allowedPageIds,
  }) {
    final layout = ContinuousPageLayout(_notebook.pages);
    Iterable<NoteObject> hitsOnPage(int index) sync* {
      final offset = layout.offsetOf(index);
      final polygon = documentPolygon.map((point) => point - offset).toList();
      yield* _notebook.pages[index].objects.where(
        (object) => objectIntersectsLasso(object, polygon),
      );
    }

    _selectLassoByPage(
      {
        for (var i = 0; i < _notebook.pages.length; i++)
          _notebook.pages[i].id: hitsOnPage(i),
      },
      additive: additive,
      allowedPageIds: allowedPageIds,
    );
  }

  NoteObject? objectAtAcrossPages(
    Offset documentPoint, {
    double tolerance = 6,
    Set<String>? allowedPageIds,
  }) {
    final hit = _objectAtAcrossPages(
      documentPoint,
      tolerance: tolerance,
      allowedPageIds: allowedPageIds,
    );
    return hit?.object;
  }

  ({String pageId, NoteObject object})? _objectAtAcrossPages(
    Offset point, {
    double tolerance = 6,
    Set<String>? allowedPageIds,
  }) {
    final layout = ContinuousPageLayout(_notebook.pages);
    for (var i = _notebook.pages.length - 1; i >= 0; i--) {
      final p = _notebook.pages[i];
      if (allowedPageIds != null && !allowedPageIds.contains(p.id)) continue;
      for (final o in p.objects.reversed) {
        if (hitTestObject(
          o,
          point - layout.offsetOf(i),
          tolerance: tolerance,
        )) {
          return (pageId: p.id, object: o);
        }
      }
    }
    return null;
  }

  void selectAtAcrossPages(
    Offset documentPoint, {
    bool additive = false,
    double tolerance = 6,
    Set<String>? allowedPageIds,
  }) {
    final hit = _objectAtAcrossPages(
      documentPoint,
      tolerance: tolerance,
      allowedPageIds: allowedPageIds,
    );
    _selectPointHit(hit?.pageId, hit?.object.id, additive: additive);
  }

  void selectAll() => selectIds(page.objects.map((o) => o.id));
  void clearSelection() {
    _selectionRevision++;
    if (!hasSelection) return;
    _selectionByPage.clear();
    _notify();
  }

  bool selectedHit(Offset point, {double tolerance = 6}) {
    final objects = selectedObjects.where((object) => !object.locked);
    // The selection rectangle is itself the move target, including whitespace
    // between selected objects. Users should not have to hit thin ink precisely.
    return unionBounds(objects)?.inflate(tolerance).contains(point) ?? false;
  }

  void copySelection() {
    final original = selectedObjects
        .map((object) => _openingProtectedObjects[object.id] ?? object)
        .toList();
    clipboard.set(original);
    clipboard._acrossPages =
        _selectionByPage.values.where((ids) => ids.isNotEmpty).length > 1 ||
        original.any((o) => o.crossPageId != null);
    _notify();
  }

  void cutSelection() {
    copySelection();
    deleteSelection();
  }

  void paste({Offset? at}) {
    if (clipboard.isEmpty) return;
    final original = clipboard.objects;
    final offset = at == null
        ? const Offset(18, 18)
        : at - unionBounds(original)!.topLeft;
    _insertCopies(
      original,
      offset: offset,
      label: '粘贴',
      acrossPages: clipboard._acrossPages,
    );
  }

  /// Reuse paste identity and cross-page handling without replacing the clipboard.
  void insertMaterial(List<NoteObject> objects, {required Offset center}) {
    final bounds = unionBounds(objects);
    if (bounds == null) return;
    _insertCopies(
      objects,
      offset: center - bounds.center,
      label: '插入素材',
      acrossPages: true,
    );
  }

  void _insertCopies(
    List<NoteObject> original, {
    required Offset offset,
    required String label,
    required bool acrossPages,
  }) {
    final groups = <String, String>{};
    _addCopies(
      original
          .map(
            (o) => o.clone(
              offset: offset,
              groupId: o.groupId == null
                  ? null
                  : groups.putIfAbsent(o.groupId!, () => newId('group')),
            ),
          )
          .toList(),
      select: true,
      label: label,
      acrossPages: acrossPages,
    );
  }

  void cloneSelection() {
    if (hasOpeningProtectedSelection) return;
    final original = selectedObjects;
    _insertCopies(
      original,
      offset: const Offset(16, 16),
      label: '克隆',
      acrossPages:
          _selectionByPage.values.where((ids) => ids.isNotEmpty).length > 1 ||
          original.any((o) => o.crossPageId != null),
    );
  }

  void _addCopies(
    List<NoteObject> copies, {
    required bool select,
    required String label,
    required bool acrossPages,
  }) {
    if (!acrossPages || _notebook.scratchpadMode) {
      addObjects(copies, select: select, label: label);
      return;
    }
    final layout = ContinuousPageLayout(_notebook.pages);
    final lists = [
      for (final p in _notebook.pages) List<NoteObject>.of(p.objects),
    ];
    final selected = <String, Set<String>>{};
    for (final copy in copies) {
      final global = copy.copyWith(
        position: copy.position + layout.offsetOf(_pageIndex),
      );
      final targets = layout.visiblePages(objectBounds(global), margin: 0);
      if (targets.isEmpty) targets.add(_pageIndex);
      final link = targets.length > 1 ? newId('cross') : null;
      for (final index in targets) {
        final id = index == targets.first ? copy.id : newId('obj');
        lists[index].add(
          global.copyWith(
            id: id,
            crossPageId: link,
            position: global.position - layout.offsetOf(index),
          ),
        );
        (selected[_notebook.pages[index].id] ??= {}).add(id);
      }
    }
    final pages = [
      for (var i = 0; i < lists.length; i++)
        listEquals(lists[i], _notebook.pages[i].objects)
            ? _notebook.pages[i]
            : _notebook.pages[i].copyWith(objects: lists[i]),
    ];
    _apply(label, _notebook.copyWith(pages: pages), selectionByPage: selected);
  }

  void deleteSelection({bool includeLocked = false}) {
    final removed = selectedObjects
        .where(
          (o) =>
              !_openingProtectedObjects.containsKey(o.id) &&
              (includeLocked || !o.locked),
        )
        .toList();
    if (removed.isEmpty) return;
    final ids = _selectedRecords(_notebook, _selectionByPage, page.id)
        .where(
          (r) =>
              !_openingProtectedObjects.containsKey(r.object.id) &&
              (includeLocked || !r.object.locked),
        )
        .map(
          (r) =>
              (pageId: _notebook.pages[r.pageIndex].id, objectId: r.object.id),
        )
        .toSet();
    final links = _notebook.scratchpadMode
        ? <String>{}
        : removed.map((o) => o.crossPageId).whereType<String>().toSet();
    _apply(
      '删除对象',
      _notebook.copyWith(
        pages: [
          for (var i = 0; i < _notebook.pages.length; i++)
            _notebook.pages[i].copyWith(
              objects: _notebook.pages[i].objects
                  .where(
                    (o) =>
                        (!includeLocked && o.locked) ||
                        !(ids.contains((
                              pageId: _notebook.pages[i].id,
                              objectId: o.id,
                            )) ||
                            links.contains(o.crossPageId)),
                  )
                  .toList(),
            ),
        ],
      ),
    );
  }

  // Source-page carriers keep gesture coordinates/selection stable until release.
  Map<int, Set<String>> _crossPageCarriers = {};
  Map<int, Set<String>> _crossPageTargets = {};

  /// Redistributes complete immutable objects; page clipping hides only the gap.
  /// No point sampling, brush reconstruction or pixel scan is involved.
  void moveSelectionAcrossPages(Offset delta, {double gap = 24}) =>
      transformSelectionAcrossPages(delta: delta, gap: gap);

  /// Absolute transform from the gesture snapshot, including new page coverage.
  void transformSelectionAcrossPages({
    Offset delta = Offset.zero,
    double scale = 1,
    double scaleX = 1,
    double scaleY = 1,
    double axisRotation = 0,
    double rotation = 0,
    Offset? pivot,
    double gap = 24,
  }) {
    final before = _transaction;
    if (before == null ||
        !delta.dx.isFinite ||
        !delta.dy.isFinite ||
        !scale.isFinite ||
        !scaleX.isFinite ||
        scaleX <= 0 ||
        !scaleY.isFinite ||
        scaleY <= 0 ||
        !axisRotation.isFinite ||
        scale <= 0 ||
        !rotation.isFinite) {
      return;
    }
    if (delta == Offset.zero &&
        scale == 1 &&
        scaleX == 1 &&
        scaleY == 1 &&
        rotation == 0) {
      _crossPageCarriers = {};
      _crossPageTargets = {};
      if (!identical(_notebook, before.notebook)) {
        _restore(before);
        _notify();
      }
      return;
    }
    final sourceIndex = before.notebook.pages.indexWhere(
      (p) => p.id == before.pageId,
    );
    final layout = ContinuousPageLayout(before.notebook.pages, gap: gap);
    final records = _selectedRecords(
      before.notebook,
      before.selection,
      before.pageId,
    ).where((r) => !r.object.locked).toList();
    final selected = records.map((r) => r.view).toList();
    if (selected.isEmpty) return;
    final origin = pivot ?? unionBounds(selected)!.center;
    final translationOnly =
        scale == 1 && scaleX == 1 && scaleY == 1 && rotation == 0;
    final links = selected
        .map((o) => o.crossPageId)
        .whereType<String>()
        .toSet();
    // Reserve even temporarily removed source objects: later records may need
    // their original IDs as gesture carriers or when rolling back off paper.
    final reservedIds = [
      for (final p in layout.pages) p.objects.map((o) => o.id).toSet(),
    ];
    final idCounts = <String, int>{};
    final linkedViews = <Map<String, NoteObject>>[];
    final linkedOriginals = <String, List<(int, NoteObject)>>{};
    for (var pageIndex = 0; pageIndex < layout.pages.length; pageIndex++) {
      final page = layout.pages[pageIndex];
      final views = <String, NoteObject>{};
      for (final object in page.objects) {
        idCounts.update(object.id, (count) => count + 1, ifAbsent: () => 1);
        if (object.crossPageId case final link?) {
          views.putIfAbsent(link, () => object);
          linkedOriginals.putIfAbsent(link, () => []).add((pageIndex, object));
        }
      }
      linkedViews.add(views);
    }
    final objects = [
      for (var i = 0; i < layout.pages.length; i++)
        layout.pages[i].objects
            .where(
              (o) =>
                  !(before.selection[layout.pages[i].id]?.contains(o.id) ==
                          true &&
                      !o.locked) &&
                  !(o.crossPageId != null && links.contains(o.crossPageId)),
            )
            .toList(),
    ];
    _crossPageCarriers = {};
    _crossPageTargets = {};
    final placedIds = [
      for (final page in objects) page.map((o) => o.id).toSet(),
    ];
    for (final record in records) {
      final object = record.view;
      final owner = record.pageIndex;
      Offset position;
      if (translationOnly) {
        position = object.position + delta;
      } else {
        final localCenter = rotateOffset(object.center - origin, -axisRotation);
        final center =
            origin +
            rotateOffset(
              Offset(
                localCenter.dx * scale * scaleX,
                localCenter.dy * scale * scaleY,
              ),
              axisRotation + rotation,
            ) +
            delta;
        position = center - Offset(object.width / 2, object.height / 2);
      }
      final global = object.copyWith(
        id: record.object.id,
        position: position + layout.offsetOf(sourceIndex),
        scaleX:
            object.scaleX.sign *
            (object.scaleX.abs() * scale * scaleX).clamp(0.01, 100),
        scaleY:
            object.scaleY.sign *
            (object.scaleY.abs() * scale * scaleY).clamp(0.01, 100),
        rotation: object.rotation + rotation,
      );
      final targets = layout.visiblePages(objectBounds(global), margin: 0);
      // Do not lose content when the whole object is released outside paper.
      if (targets.isEmpty) {
        // The gesture snapshot already identifies the originals. Scanning all
        // page objects for every off-paper stroke makes a large rotation O(n²).
        final originals = object.crossPageId == null
            ? [(owner, record.object)]
            : linkedOriginals[object.crossPageId]!;
        for (final (i, original) in originals) {
          objects[i].add(original);
          placedIds[i].add(original.id);
          _crossPageTargets.putIfAbsent(i, () => {}).add(original.id);
        }
        continue;
      }
      final link =
          object.crossPageId ??
          (idCounts[record.object.id]! > 1 ? newId('cross') : record.object.id);
      for (final i in targets) {
        final previous = linkedViews[i][link];
        var id = i == owner
            ? record.object.id
            : previous != null
            ? previous.id
            : link.contains('@')
            ? newId('obj')
            : '$link@${layout.pages[i].id}';
        final reusableId = i == owner ? record.object.id : previous?.id;
        while ((reservedIds[i].contains(id) && id != reusableId) ||
            placedIds[i].contains(id)) {
          id = newId('object');
        }
        reservedIds[i].add(id);
        placedIds[i].add(id);
        objects[i].add(
          global.copyWith(
            id: id,
            crossPageId: link,
            position: global.position - layout.offsetOf(i),
          ),
        );
        _crossPageTargets.putIfAbsent(i, () => {}).add(id);
      }
      if (!targets.contains(owner)) {
        placedIds[owner].add(record.object.id);
        objects[owner].add(
          global.copyWith(position: global.position - layout.offsetOf(owner)),
        );
        _crossPageCarriers.putIfAbsent(owner, () => {}).add(record.object.id);
      }
    }
    // Existing views stay in their exact paint-order slots. Only genuinely
    // new page views are appended; dragging must never bring content forward.
    for (var i = 0; i < objects.length; i++) {
      final byId = {for (final object in objects[i]) object.id: object};
      final ordered = <NoteObject>[];
      for (final original in layout.pages[i].objects) {
        final replacement = byId.remove(original.id);
        if (replacement != null) ordered.add(replacement);
      }
      ordered.addAll(byId.values);
      objects[i] = ordered;
    }
    _apply(
      '跨页移动',
      before.notebook.copyWith(
        pages: [
          for (var i = 0; i < layout.pages.length; i++)
            listEquals(layout.pages[i].objects, objects[i])
                ? layout.pages[i]
                : layout.pages[i].copyWith(objects: objects[i]),
        ],
      ),
      selectionByPage: before.selection,
    );
  }

  /// Remove off-paper gesture carriers before recording the single undo step.
  void finishCrossPageMove() {
    if (_crossPageTargets.isEmpty || _transaction == null) return;
    final pages = List<NotePage>.of(_notebook.pages);
    for (final entry in _crossPageCarriers.entries) {
      pages[entry.key] = pages[entry.key].copyWith(
        objects: pages[entry.key].objects
            .where((o) => !entry.value.contains(o.id))
            .toList(),
      );
    }
    _apply(
      '跨页移动',
      _notebook.copyWith(pages: pages),
      selectionByPage: {
        for (final p in pages)
          if (p.objects.any(
            (o) =>
                o.locked &&
                (_transaction!.selection[p.id]?.contains(o.id) ?? false),
          ))
            p.id: {
              for (final o in p.objects)
                if (o.locked &&
                    (_transaction!.selection[p.id]?.contains(o.id) ?? false))
                  o.id,
              ...?_crossPageTargets[pages.indexOf(p)],
            },
        for (final entry in _crossPageTargets.entries)
          pages[entry.key].id: {
            ...entry.value,
            for (final o in pages[entry.key].objects)
              if (o.locked &&
                  (_transaction!.selection[pages[entry.key].id]?.contains(
                        o.id,
                      ) ??
                      false))
                o.id,
          },
      },
      notify: false,
    );
    _crossPageCarriers = {};
    _crossPageTargets = {};
  }

  void transformSelection({
    Offset delta = Offset.zero,
    double scale = 1,
    double scaleX = 1,
    double scaleY = 1,
    double axisRotation = 0,
    double rotation = 0,
    Offset? pivot,
    bool fromTransactionStart = false,
  }) {
    if (!scale.isFinite ||
        !scaleX.isFinite ||
        scaleX <= 0 ||
        !scaleY.isFinite ||
        scaleY <= 0 ||
        !axisRotation.isFinite ||
        scale <= 0 ||
        !rotation.isFinite ||
        !delta.dx.isFinite ||
        !delta.dy.isFinite) {
      return;
    }
    final baseline = fromTransactionStart
        ? transactionObjects
        : selectedObjects;
    final moving = baseline.where((o) => !o.locked).toList();
    if (moving.isEmpty) return;
    if (!_notebook.scratchpadMode &&
        (_selectionByPage.values.where((ids) => ids.isNotEmpty).length > 1 ||
            moving.any((o) => o.crossPageId != null))) {
      final ownsTransaction = _transaction == null;
      if (ownsTransaction) beginTransaction('跨页变换');
      transformSelectionAcrossPages(
        delta: delta,
        scale: scale,
        scaleX: scaleX,
        scaleY: scaleY,
        axisRotation: axisRotation,
        rotation: rotation,
        pivot: pivot,
      );
      if (ownsTransaction) commitTransaction();
      return;
    }
    final origin = pivot ?? unionBounds(moving)!.center;
    updateObjects(
      moving.map((o) {
        if (scale == 1 && scaleX == 1 && scaleY == 1 && rotation == 0) {
          return o.copyWith(position: o.position + delta);
        }
        final localCenter = rotateOffset(o.center - origin, -axisRotation);
        final center =
            origin +
            rotateOffset(
              Offset(
                localCenter.dx * scale * scaleX,
                localCenter.dy * scale * scaleY,
              ),
              axisRotation + rotation,
            ) +
            delta;
        return o.copyWith(
          position: center - Offset(o.width / 2, o.height / 2),
          scaleX:
              o.scaleX.sign *
              (o.scaleX.abs() * scale * scaleX).clamp(0.01, 100),
          scaleY:
              o.scaleY.sign *
              (o.scaleY.abs() * scale * scaleY).clamp(0.01, 100),
          rotation: o.rotation + rotation,
        );
      }).toList(),
      label: '变换对象',
    );
  }

  void setSelectionLocked(bool locked) => updateObjects(
    selectedObjects
        .where((o) => o.locked != locked)
        .map((o) => o.copyWith(locked: locked))
        .toList(),
    label: locked ? '锁定对象' : '解锁对象',
    allowLocked: true,
  );

  /// Recolor ink only; selected images/text/shapes and locked ink are untouched.
  /// One update preserves undo atomicity and linked cross-page object handling.
  void recolorSelectedStrokes(int color) => updateObjects(
    selectedObjects
        .where(
          (object) =>
              object.type == ObjectType.ink &&
              !object.locked &&
              object.color != color,
        )
        .map((object) => object.copyWith(color: color))
        .toList(),
    label: '笔画改色',
  );
  void groupSelection() {
    final group = newId('group');
    updateObjects(
      selectedObjects.map((o) => o.copyWith(groupId: group)).toList(),
      label: '对象分组',
    );
  }

  void ungroupSelection() => updateObjects(
    selectedObjects.map((o) => o.copyWith(groupId: null)).toList(),
    label: '取消分组',
  );
  void bringToFront() => _reorderObjects(true);
  void sendToBack() => _reorderObjects(false);
  void _reorderObjects(bool front) {
    if (!selectedObjects.any((o) => !o.locked)) return;
    _apply(
      front ? '移到顶层' : '移到底层',
      _notebook.copyWith(
        pages: [
          for (final p in _notebook.pages)
            (() {
              final selected = selectionForPage(p.id);
              final moving = p.objects
                  .where((o) => selected.contains(o.id) && !o.locked)
                  .toList();
              if (moving.isEmpty) return p;
              final ids = moving.map((o) => o.id).toSet();
              final others = p.objects
                  .where((o) => !ids.contains(o.id))
                  .toList();
              return p.copyWith(
                objects: front
                    ? [...others, ...moving]
                    : [...moving, ...others],
              );
            })(),
        ],
      ),
    );
  }

  List<List<NoteObject>> _selectionUnits() {
    final units = <String, List<NoteObject>>{};
    for (final object in selectedObjects) {
      final key = object.groupId == null
          ? 'object:${object.id}'
          : 'group:${object.groupId}';
      (units[key] ??= []).add(object);
    }
    // A group containing a locked member cannot be rearranged partially.
    return units.values.where((unit) => unit.every((o) => !o.locked)).toList();
  }

  /// Supports left/right/top/bottom/centerX/centerY; groups remain intact.
  void alignSelection(String alignment) {
    final units = _selectionUnits();
    final bounds = unionBounds(units.expand((unit) => unit));
    if (bounds == null || units.length < 2) return;
    updateObjects(
      units.expand((unit) {
        final b = unionBounds(unit)!;
        final delta = switch (alignment) {
          'left' => Offset(bounds.left - b.left, 0),
          'right' => Offset(bounds.right - b.right, 0),
          'top' => Offset(0, bounds.top - b.top),
          'bottom' => Offset(0, bounds.bottom - b.bottom),
          'centerX' => Offset(bounds.center.dx - b.center.dx, 0),
          'centerY' => Offset(0, bounds.center.dy - b.center.dy),
          _ => Offset.zero,
        };
        return unit.map((o) => o.copyWith(position: o.position + delta));
      }).toList(),
      label: '对象对齐',
    );
  }

  void distributeSelection({bool horizontal = true}) {
    final units = _selectionUnits();
    if (units.length < 3) return;
    // The immutable group geometry does not change while planning this edit.
    // Sorting, gap calculation and placement share one extent per group.
    final moving = [
      for (final unit in units) (objects: unit, bounds: unionBounds(unit)!),
    ];
    moving.sort(
      (a, b) => (horizontal ? a.bounds.left : a.bounds.top)
          .compareTo(horizontal ? b.bounds.left : b.bounds.top),
    );
    final first = moving.first.bounds, last = moving.last.bounds;
    final total = moving.fold<double>(
      0,
      (sum, unit) =>
          sum +
          (horizontal ? unit.bounds.width : unit.bounds.height),
    );
    final span = horizontal ? last.right - first.left : last.bottom - first.top;
    final gap = (span - total) / (moving.length - 1);
    var cursor = horizontal ? first.left : first.top;
    final updates = <NoteObject>[];
    for (final unit in moving) {
      final b = unit.bounds;
      final delta = horizontal
          ? Offset(cursor - b.left, 0)
          : Offset(0, cursor - b.top);
      updates.addAll(
        unit.objects.map((o) => o.copyWith(position: o.position + delta)),
      );
      cursor += (horizontal ? b.width : b.height) + gap;
    }
    updateObjects(updates, label: '等间距排列');
  }

  void cropSelection(Rect crop) {
    // Roundtrip validation applies the same invariants as a native-file import.
    cropFromJson(rectToJson(crop));
    updateObjects(
      selectedObjects
          .where((o) => o.type == ObjectType.image)
          .map((o) => o.copyWith(crop: crop))
          .toList(),
      label: '裁剪图片',
    );
  }

  /// An eraser edits logical geometry once, then rebuilds clipped page views.
  /// Split fragments get independent identities, so later moves cannot revive
  /// an erased segment from a stale neighbouring-page view.
  void _syncCrossPageErase(
    List<NotePage> pages,
    int edited,
    List<NoteObject> before,
    List<NoteObject> after,
  ) {
    if (_notebook.scratchpadMode) {
      final originals = {for (final object in before) object.id: object};
      pages[edited] = pages[edited].copyWith(
        objects: [
          for (final object in after)
            object.crossPageId != null &&
                    !identical(originals[object.id], object)
                ? object.copyWith(crossPageId: null)
                : object,
        ],
      );
      return;
    }
    pages[edited] = pages[edited].copyWith(objects: after);
    final linked = before.where((o) => o.crossPageId != null);
    if (linked.isEmpty) return;
    final nextById = {
      for (final o in after)
        if (o.crossPageId != null) o.id: o,
    };
    final links = {
      for (final o in linked)
        if (!identical(nextById[o.id], o)) o.crossPageId!,
    };
    if (links.isEmpty) return;
    final layout = ContinuousPageLayout(pages);
    final fragments = after
        .where((o) => links.contains(o.crossPageId))
        .toList();
    final lists = [
      for (final page in pages)
        page.objects.where((o) => !links.contains(o.crossPageId)).toList(),
    ];
    for (final fragment in fragments) {
      final global = fragment.copyWith(
        position: fragment.position + layout.offsetOf(edited),
      );
      final targets = layout.visiblePages(objectBounds(global), margin: 0);
      final link = newId('cross');
      for (final i in targets) {
        lists[i].add(
          global.copyWith(
            id: i == edited ? fragment.id : '$link@${pages[i].id}',
            crossPageId: targets.length > 1 ? link : null,
            position: global.position - layout.offsetOf(i),
          ),
        );
      }
    }
    for (var i = 0; i < pages.length; i++) {
      if (!listEquals(pages[i].objects, lists[i])) {
        pages[i] = pages[i].copyWith(objects: lists[i]);
      }
    }
  }

  bool erase(
    List<Offset> path, {
    double radius = 8,
    bool wholeStroke = false,
    String label = '擦除笔迹',
  }) {
    final result = eraseInkObjects(
      page.objects,
      path,
      radius: radius,
      wholeStroke: wholeStroke,
      index: _index,
    );
    if (result.changed) {
      final pages = List<NotePage>.of(_notebook.pages);
      _syncCrossPageErase(pages, _pageIndex, page.objects, result.objects);
      _apply(label, _notebook.copyWith(pages: pages));
    }
    return result.changed;
  }

  bool eraseScribble(List<Offset> path) {
    if (!hasScribbleInkContact([
      ScribbleContactPage(
        clip: Offset.zero & page.size,
        fragments: [path],
        objects: page.objects,
        index: _index,
      ),
    ])) {
      return false;
    }
    final result = eraseScribbleInk(page.objects, path, index: _index);
    if (result.changed) {
      final pages = List<NotePage>.of(_notebook.pages);
      _syncCrossPageErase(pages, _pageIndex, page.objects, result.objects);
      _apply('智能涂划删除', _notebook.copyWith(pages: pages));
    }
    return result.changed;
  }

  bool eraseScribbleAcrossPages(Map<int, List<List<Offset>>> paths) {
    if (!hasScribbleInkContact([
      for (final entry in paths.entries)
        if (entry.key >= 0 && entry.key < _notebook.pages.length)
          ScribbleContactPage(
            clip: Offset.zero & _notebook.pages[entry.key].size,
            fragments: entry.value,
            objects: _notebook.pages[entry.key].objects,
            index: entry.key == _pageIndex ? _index : null,
          ),
    ])) {
      return false;
    }
    final pages = List<NotePage>.of(_notebook.pages);
    var changed = false;
    for (final entry in paths.entries) {
      if (entry.key < 0 || entry.key >= pages.length) continue;
      var objects = pages[entry.key].objects;
      final index =
          entry.key == _pageIndex && !objects.any((o) => o.crossPageId != null)
          ? _index
          : null;
      final result = erasePageScribbleInk(
        objects,
        entry.value,
        pages[entry.key].size,
        index: index,
      );
      if (result.aborted) return false;
      if (result.changed) {
        objects = result.objects;
        changed = true;
      }
      if (!identical(objects, pages[entry.key].objects)) {
        _syncCrossPageErase(
          pages,
          entry.key,
          pages[entry.key].objects,
          objects,
        );
      }
    }
    if (changed) _apply('智能涂划删除', _notebook.copyWith(pages: pages));
    return changed;
  }

  bool eraseAcrossPages(
    Map<int, List<List<Offset>>> paths, {
    double radius = 8,
    bool wholeStroke = false,
  }) {
    final pages = List<NotePage>.of(_notebook.pages);
    var changed = false;
    for (final entry in paths.entries) {
      if (entry.key < 0 || entry.key >= pages.length) continue;
      var objects = pages[entry.key].objects;
      // A previous entry may have rewritten this page's linked fragments.
      // Only query the live index for the exact page it currently describes.
      SpatialIndex? index = identical(pages[entry.key], page) ? _index : null;
      for (final path in entry.value) {
        final result = eraseInkObjects(
          objects,
          path,
          radius: radius,
          wholeStroke: wholeStroke,
          index: index,
        );
        if (result.changed) {
          objects = result.objects;
          // New fragments are not indexed until the atomic apply below.
          index = null;
          changed = true;
        }
      }
      if (!identical(objects, pages[entry.key].objects)) {
        _syncCrossPageErase(
          pages,
          entry.key,
          pages[entry.key].objects,
          objects,
        );
      }
    }
    if (changed) _apply('擦除笔迹', _notebook.copyWith(pages: pages));
    return changed;
  }
}
