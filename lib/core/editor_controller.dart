import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/foundation.dart';

import 'continuous_layout.dart';
import 'geometry.dart';
import 'ink.dart';
import 'ink_compaction.dart';
import 'models.dart';
import 'paper_appearance.dart';
import 'paper_space.dart';
import 'scribble_eraser.dart';
import 'scribble_contact.dart';

part 'selection_projection.dart';
part 'ink_replay.dart';

typedef _Selected = ({int pageIndex, NoteObject object, NoteObject view});

/// Early history and pending saves share one page attachment. Once those
/// snapshots expire the controller no longer holds the opening manuscript.
class _OpeningPage {
  _OpeningPage(NotePage page)
    : id = page.id,
      originals = {
        for (final object in page.objects)
          if (object.crossPageId != null) object.id: object,
      };

  final String id;
  final Map<String, NoteObject> originals;
  late Notebook baseline;
  late int index;

  NotePage protect(NotePage page) => originals.isEmpty
      ? page
      : page.copyWith(
          objects: [
            for (final object in page.objects)
              originals.containsKey(object.id)
                  ? object.copyWith(locked: true)
                  : object,
          ],
        );

  NotePage restore(NotePage page) => originals.isEmpty
      ? page
      : page.copyWith(
          objects: [
            for (final object in page.objects) originals[object.id] ?? object,
          ],
        );

  Notebook attach(Notebook partial) {
    if (partial.id != baseline.id || partial.pages.single.id != id) {
      throw StateError('未加载完整笔记时不能改变页面结构');
    }
    final pages = List.of(baseline.pages);
    pages[index] = restore(partial.pages.single);
    return partial.copyWith(pages: pages);
  }
}

class _EditorSnapshot {
  const _EditorSnapshot(
    this.notebook,
    this.pageId,
    this.selection, {
    required this.opening,
  });
  final _OpeningPage? opening;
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
       clipboard = clipboard ?? sharedClipboard {
    if (notebook.pages.isEmpty) throw ArgumentError('笔记至少需要一页');
    if (automaticBlankPages < 0 || automaticBlankPages > 10) {
      throw ArgumentError.value(automaticBlankPages, 'automaticBlankPages');
    }
    if (!notebookComplete) {
      final first = notebook.pages.single;
      final opening = _opening = _OpeningPage(first);
      if (opening.originals.isNotEmpty) {
        notebook = notebook.copyWith(pages: [opening.protect(first)]);
      }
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
  _OpeningPage? _opening;
  bool get notebookComplete => _opening == null;
  Map<String, NoteObject> get _openingProtectedObjects =>
      _opening?.originals ?? const {};
  bool get hasOpeningProtectedSelection =>
      !notebookComplete && selection.any(_openingProtectedObjects.containsKey);

  Notebook get recoverableNotebook {
    final opening = _opening;
    return opening == null
        ? _notebook
        : _notebook.copyWith(pages: [opening.restore(_notebook.pages.single)]);
  }

  /// Capture this edit, not the live page at the time the write finally runs.
  Notebook Function()? captureOpeningEdit() {
    final opening = _opening;
    if (opening == null) return null;
    final edit = _notebook;
    return () {
      if (!notebookComplete) throw StateError('笔记尚未完整读取，不能保存局部快照');
      return _extendPages(opening.attach(edit));
    };
  }

  int _pageIndex = 0;
  // Selection changes publish a new value. Readers and both history stacks
  // can safely retain it without copying every selected ID on each access.
  Map<String, Set<String>> _selectionByPage = const {};
  static Map<String, Set<String>> _freezeSelection(
    Map<String, Set<String>> value,
  ) => Map.unmodifiable({
    for (final e in value.entries)
      if (e.value.isNotEmpty) e.key: Set<String>.unmodifiable(e.value),
  });
  final SpatialIndex _index = SpatialIndex();
  final List<_EditCommand> _undo = [], _redo = [];
  _EditorSnapshot? _transaction;
  String _transactionLabel = '';
  int revision = 0;
  int committedRevision = 0;
  Notebook get notebook => _notebook;

  ContinuousPageLayout? _layout;
  ContinuousPageLayout get pageLayout {
    final current = _layout;
    if (current != null &&
        current.pageGap == _notebook.pageGap &&
        identical(current.pages, _notebook.pages)) {
      return current;
    }
    return _layout = ContinuousPageLayout.forNotebook(_notebook, current);
  }

  int get pageIndex => _pageIndex;
  NotePage get page => _notebook.pages[_pageIndex];
  Set<String> get selection => selectionForPage(page.id);
  bool get hasSelection => _selectionByPage.isNotEmpty;
  Map<String, Set<String>> get selectionByPage => _selectionByPage;
  Set<String> selectionForPage(String pageId) =>
      _selectionByPage[pageId] ?? const <String>{};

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

  List<_Selected> _selectedRecords(
    Notebook note,
    Map<String, Set<String>> selection,
    String focusId,
  ) {
    if (selection.isEmpty) return [];
    final focus = identical(note, _notebook) && page.id == focusId
        ? _pageIndex
        : note.pages.indexWhere((p) => p.id == focusId);
    // Off-page views need document coordinates and collision-safe synthetic
    // IDs. Local selection (including copy) needs neither full-library scan.
    late final layout = identical(note, _notebook)
        ? pageLayout
        : ContinuousPageLayout.forNotebook(note, _layout);
    late final origin = layout.offsetOf(focus < 0 ? 0 : focus);
    late final realIds = {
      for (final p in note.pages) ...p.relations.reservedViewIds,
    };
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

  EditorSelection? _currentSelection;
  EditorSelection get selectionView => _currentSelection ??= EditorSelection._(
    _selectedRecords(_notebook, _selectionByPage, page.id),
    page.id,
    _selectionRevision,
  );

  // Callers that own and edit the returned list still receive an independent copy.
  List<NoteObject> get selectedObjects => selectionView.objects.toList();
  Rect? get selectionBounds => selectionView.bounds;
  SpatialIndex get spatialIndex => _index;

  bool hasEditableInk(int index, Rect region) {
    return _candidates(_notebook.pages[index], region).any(
      (object) =>
          object.type == ObjectType.ink &&
          !object.locked &&
          objectBounds(object).overlaps(region),
    );
  }

  bool get canUndo => _undo.isNotEmpty;
  bool get canRedo => _redo.isNotEmpty;
  bool get hasTransaction => _transaction != null;
  String? get undoLabel => _undo.isEmpty ? null : _undo.last.label;
  String? get redoLabel => _redo.isEmpty ? null : _redo.last.label;
  int get undoCount => _undo.length;

  // The outline is immutable and shared by ordinary content edits.
  static final _anchors = Expando<Set<String>>();
  static Set<String> _chapterPages(List<NoteChapter> chapters) {
    final result = <String>{};
    final pending = List.of(chapters);
    while (pending.isNotEmpty) {
      final chapter = pending.removeLast();
      result.add(chapter.pageId);
      pending.addAll(chapter.children);
    }
    return result;
  }

  Notebook _extendPages(Notebook value, {Notebook? previous}) {
    if (!notebookComplete) return value;
    final extend = automaticBlankPages > 0 && !value.scratchpadMode;
    // Even with automatic extension off, a new chapter makes its sheet permanent.
    if (!extend &&
        (previous == null || identical(value.chapters, previous.chapters))) {
      return value;
    }
    late final anchors = _anchors[value.chapters] ??= _chapterPages(
      value.chapters,
    );
    final pages = value.pages;
    List<NotePage>? changed;
    var trailing = 0;
    for (var i = 0; i < pages.length; i++) {
      final paper = pages[i];
      if (!paper.automaticBlank) {
        trailing = 0;
      } else if ((extend &&
              (!paper.isBlank || paper.bookmarked || paper.label.isNotEmpty)) ||
          anchors.contains(paper.id)) {
        (changed ??= pages.toList())[i] = paper.copyWith(automaticBlank: false);
        trailing = 0;
      } else {
        trailing++;
      }
    }
    if (extend) {
      // Keep one permanent sheet even when every page was a blank placeholder.
      if (trailing == pages.length) {
        (changed ??= pages.toList())[0] = pages.first.copyWith(
          automaticBlank: false,
        );
        trailing--;
      }
      if (trailing != automaticBlankPages) {
        final result = changed ??= pages.toList();
        if (trailing > automaticBlankPages) {
          result.length -= trailing - automaticBlankPages;
        }
        final template = result.last;
        for (; trailing < automaticBlankPages; trailing++) {
          result.add(
            value.newPageStyle?.createPage(automaticBlank: true) ??
                NotePage(
                  id: newId('page'),
                  width: template.width,
                  height: template.sourceHeight,
                  background: template.background.kind.hasSource
                      ? const PageBackground()
                      : template.background,
                  automaticBlank: true,
                ),
          );
        }
      }
    }
    return changed == null ? value : value.copyWith(pages: changed);
  }

  _EditorSnapshot _snapshot() =>
      _EditorSnapshot(_notebook, page.id, _selectionByPage, opening: _opening);
  void _notify() {
    revision++;
    _currentSelection = null;
    notifyListeners();
  }

  void _restore(_EditorSnapshot snapshot, {String? preferredPageId}) {
    final previousPage = page;
    _currentSelection = null;
    final opening = snapshot.opening;
    _notebook = _extendPages(
      opening != null && notebookComplete
          ? opening.attach(snapshot.notebook)
          : snapshot.notebook,
    );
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
    _selectionByPage = snapshot.selection;
    _pruneSelection();
    _updatePageIndex(previousPage);
  }

  void _pruneSelection() {
    if (!hasSelection) return;
    final retained = <String, Set<String>>{};
    for (final paper in _notebook.pages) {
      final selected = _selectionByPage[paper.id];
      if (selected == null ||
          (_notebook.scratchpadMode && paper.id != page.id)) {
        continue;
      }
      final ids = <String>{};
      for (final object in paper.objects) {
        if (selected.contains(object.id)) ids.add(object.id);
        if (ids.length == selected.length) break;
      }
      if (ids.length == selected.length) {
        retained[paper.id] = selected;
      } else if (ids.isNotEmpty) {
        retained[paper.id] = Set.unmodifiable(selected.where(ids.contains));
      }
    }
    _selectionByPage = Map.unmodifiable(retained);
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
    List<NoteObject>? appendedToCurrentPage,
  }) {
    if (identical(next, _notebook)) return;
    if (!notebookComplete &&
        (next.pages.length != 1 ||
            next.pages.single.id != _opening!.id ||
            next.pages.single.size != page.size)) {
      throw StateError('页面结构操作需要先读取完整笔记');
    }
    // A page insertion/reorder/resize changes document-space placement. Keep
    // each visible view exactly where it is on its paper, but detach identities
    // whose old shared coordinates no longer describe the new layout.
    if (appendedToCurrentPage == null &&
        !ContinuousPageLayout.preservesPlacement(
          _notebook.pages,
          next.pages,
          beforeGap: _notebook.pageGap,
          afterGap: next.pageGap,
        )) {
      next = next.copyWith(
        pages: [
          for (final page in next.pages)
            page.storedObjects.any((o) => o.crossPageId != null)
                ? page.mapStoredObjects(
                    (o) => o.crossPageId == null
                        ? o
                        : o.copyWith(crossPageId: null),
                  )
                : page,
        ],
      );
    }
    final before = _transaction ?? _snapshot(), previousPage = page;
    _currentSelection = null;
    // Appending to a permanent page cannot affect the automatic tail.
    if (appendedToCurrentPage == null || previousPage.automaticBlank) {
      next = _extendPages(next, previous: _notebook);
    }
    _notebook = next.copyWith(updatedAt: DateTime.now().toUtc());
    if (pageIndex != null) _pageIndex = pageIndex;
    _pageIndex = _pageIndex.clamp(0, _notebook.pages.length - 1);
    if (selectionByPage != null) {
      _selectionByPage = _freezeSelection(selectionByPage);
    } else if (selection != null) {
      _selectionByPage = selection.isEmpty
          ? const {}
          : _freezeSelection({page.id: selection});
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
    _notify();
  }

  void _updatePageIndex(NotePage previousPage) {
    if (identical(previousPage.objects, page.objects)) return;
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
      for (var i = start; i < newEnd; i++) {
        final object = after[i];
        if (!identical(previous.remove(object.id), object)) {
          _index.insert(object);
        }
      }
      for (final id in previous.keys) {
        _index.remove(id);
      }
    }
  }

  Notebook _withPage(NotePage value) => _notebook.withPage(_pageIndex, value);

  /// Live transforms/erasures stay private until this transaction commits.
  /// Navigation taking over a single-finger edit must call cancelTransaction.
  Object beginTransaction([String label = '编辑对象']) {
    if (_transaction != null) throw StateError('已有未结束的编辑事务');
    _transaction = _snapshot();
    _baseline = _currentSelection;
    _transactionLabel = label;
    return _transaction!;
  }

  bool ownsTransaction(Object? transaction) =>
      transaction != null && identical(_transaction, transaction);

  void commitTransaction() {
    final before = _transaction;
    if (before == null) return;
    _endTransaction();
    if (!identical(before.notebook, _notebook)) {
      _record(_transactionLabel, before);
    }
    _notify();
  }

  void cancelTransaction() {
    final before = _transaction;
    if (before == null) return;
    _endTransaction();
    _restore(before);
    _notify();
  }

  void _endTransaction() {
    _transaction = null;
    _baseline = null;
    _projection = null;
  }

  EditorSelection? _baseline;
  EditorSelection get transactionSelection {
    final before = _transaction;
    if (before == null) return selectionView;
    return _baseline ??= EditorSelection._(
      _selectedRecords(before.notebook, before.selection, before.pageId),
      before.pageId,
      _selectionRevision,
    );
  }

  List<NoteObject> get transactionObjects =>
      transactionSelection.objects.toList();

  void undo() => _replay(_undo, _redo, (command) => command.before);
  void redo() => _replay(_redo, _undo, (command) => command.after);

  void _replay(
    List<_EditCommand> from,
    List<_EditCommand> to,
    _EditorSnapshot Function(_EditCommand) target,
  ) {
    cancelTransaction();
    if (from.isEmpty) return;
    final command = from.removeLast();
    to.add(command);
    _restore(target(command), preferredPageId: page.id);
    committedRevision++;
    onChanged?.call(_notebook);
    _notify();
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
    _EditorSnapshot snapshot(_EditorSnapshot value) => _EditorSnapshot(
      refresh(value.notebook),
      value.pageId,
      value.selection,
      opening: value.opening,
    );
    for (final stack in [_undo, _redo]) {
      for (var i = 0; i < stack.length; i++) {
        final command = stack[i];
        stack[i] = _EditCommand(
          command.label,
          snapshot(command.before),
          snapshot(command.after),
        );
      }
    }
    _notebook = refresh(_notebook);
    _notify();
  }

  void replaceNotebook(Notebook value) {
    cancelTransaction();
    if (value.pages.isEmpty) throw ArgumentError('笔记至少需要一页');
    _notebook = _extendPages(value);
    _viewSources.clear();
    _pageIndex = 0;
    _selectionByPage = const {};
    _undo.clear();
    _redo.clear();
    _index.rebuild(page.objects);
    _notify();
  }

  /// Add persisted off-screen pages without replaying navigation, recording an
  /// edit, replacing local ink, or losing edits in either history direction.
  /// Publish between gestures: the transaction baseline uses page indices.
  void completeOpening(Notebook full) {
    final opening = _opening;
    if (opening == null) return;
    if (hasTransaction) throw StateError('请在编辑事务结束后补全页面');
    final index = full.pages.indexWhere((page) => page.id == opening.id);
    if (full.id != _notebook.id || index < 0) throw StateError('打开的笔记已更改');
    final indexedPage = page;
    opening.index = index;
    opening.baseline = full;
    final next = opening.attach(_notebook);
    _opening = null;
    _notebook = _extendPages(next);
    // Reuse the same automatically added blank pages in early undo and writes.
    opening.baseline = _notebook;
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
      _selectionByPage = const {};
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

  void setPageGap(double? gap) {
    if (gap != null && (!gap.isFinite || gap < 0 || gap > 120)) {
      throw ArgumentError.value(gap, 'gap', '页面间距必须在 0–120 pt 之间');
    }
    if (_notebook.pageGap == gap) return;
    if (!notebookComplete) throw StateError('页面间距操作需要先读取完整笔记');
    cancelTransaction();
    _apply('页面间距', _notebook.copyWith(pageGap: gap));
  }

  void insertPage(NotePage value, {int? at}) => insertPages([value], at: at);

  void insertPages(
    List<NotePage> values, {
    int? at,
    List<NoteChapter> chapters = const [],
  }) {
    if (values.isEmpty) return;
    cancelTransaction();
    final index = (at ?? _pageIndex + 1).clamp(0, _notebook.pages.length);
    _insertPages(index, values, chapters, '插入页面');
  }

  /// Mixed drops keep the original sheet active with the new objects selected.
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
    _insertPages(_pageIndex + 1, pdfPages, chapters, '拖入内容', objects);
  }

  void _insertPages(
    int index,
    List<NotePage> values,
    List<NoteChapter> chapters,
    String label, [
    List<NoteObject> objects = const [],
  ]) {
    final ids = _notebook.pages.map((p) => p.id).toSet();
    if (values.any((p) => !ids.add(p.id))) throw ArgumentError('重复页面 ID');
    final pages = List.of(_notebook.pages);
    if (objects.isNotEmpty) pages[_pageIndex] = page.appendObjects(objects);
    pages.insertAll(index, values);
    _apply(
      label,
      _notebook.copyWith(
        pages: pages,
        chapters: chapters.isEmpty
            ? null
            : NoteChapter.parseList([..._notebook.chapters, ...chapters], ids),
      ),
      pageIndex: objects.isEmpty ? index : _pageIndex,
      selection: objects.map((object) => object.id).toSet(),
    );
  }

  void addPage({PageBackground? background, double? width, double? height}) =>
      insertPage(
        NotePage(
          id: newId('page'),
          width: width ?? _notebook.newPageStyle?.width ?? page.width,
          height: height ?? _notebook.newPageStyle?.height ?? page.sourceHeight,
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
    if (!notebookComplete) throw StateError('章节操作需要先读取完整笔记');
    final validated = NoteChapter.parseList(
      chapters,
      _notebook.pages.map((p) => p.id).toSet(),
    );
    cancelTransaction();
    _apply(label, _notebook.copyWith(chapters: validated));
  }

  bool recoverPdfChapters(Notebook source, List<NoteChapter> chapters) {
    if (!identical(source, _notebook) ||
        !notebookComplete ||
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

  /// One structural edit, including all other faces of this sheet. Do not
  /// carry a lasso or a pending object transform onto a different answer.
  void changePaper(NotePage value, String label) {
    if (identical(value, page)) return;
    if (value.id != page.id || !notebookComplete || hasTransaction) {
      throw StateError('请先结束当前编辑再操作纸面');
    }
    _apply(
      label,
      _withPage(value.copyWith(automaticBlank: false)),
      selection: {},
    );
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

  void setPdfNotesHidden(
    bool hidden, {
    bool wholePdf = false,
    Set<int>? pages,
  }) {
    if (page.background.kind != BackgroundKind.pdf) return;
    _changePaperDisplay(
      label: hidden ? '隐藏 PDF 原笔记' : '显示 PDF 原笔记',
      wholeDocument: wholePdf,
      update: (bg) {
        if (bg.pdfNotesHidden == hidden) return bg;
        if (hidden && pages != null && !pages.contains(bg.sourcePage)) {
          return bg;
        }
        return bg.copyWith(pdfNotesHidden: hidden);
      },
    );
  }

  void _changePaperDisplay({
    String? label,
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
      _apply(
        label ?? (all ? '翻转所有页' : '翻转本页'),
        _notebook.copyWith(pages: pages),
      );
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
                paperAspect: target.width / target.sourceHeight,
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
      return target.resizeSource(width, height);
    }
    // The previous crop already fills the old sheet. Recover the original
    // aspect without loading or decoding the attachment on each resize.
    final sourceAspect =
        target.width / target.sourceHeight * bg.crop.height / bg.crop.width;
    return target
        .resizeSource(width, height)
        .copyWith(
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
      if (!appearanceOnly) {
        return target
            .resizeSource(style.width, style.height)
            .copyWith(background: style.background);
      }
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
    bool extendWritingSpace = false,
  }) {
    if (objects.isEmpty) return;
    final index = page.id == pageId
        ? _pageIndex
        : _notebook.pages.indexWhere((p) => p.id == pageId);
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
    var paper = target;
    // Pasted groups and excerpts contain ink too. Their size and chosen drop
    // position must not change the geometry of the destination sheet.
    if (extendWritingSpace && paper.folds.isNotEmpty && notebookComplete) {
      for (final object in objects) {
        if (object.type == ObjectType.ink) paper = paper.makeInkRoom(object);
      }
    }
    _apply(
      label,
      _notebook.withPage(index, paper.appendObjects(objects)),
      appendedToCurrentPage: current && identical(paper, target)
          ? objects
          : null,
      selectionByPage: select ? {pageId: added} : null,
    );
  }

  NoteObject _stroke(List<InkPoint> points, BrushPreset preset) =>
      InkCompaction.compact(
        createInkStroke(points, preset.copyWith(inkVersion: currentInkVersion)),
      );

  NoteObject addInk(
    List<InkPoint> points,
    BrushPreset preset, {
    String? pageId,
    NoteObject? shape,
  }) {
    final target = pageId ?? page.id;
    final ink = _stroke(points, preset);
    addObjectsToPage(target, [ink], label: '书写', extendWritingSpace: true);
    if (shape != null) {
      // Undo regularization separately so the original trace is recoverable.
      final index = pageLayout.indexOf(target);
      final paper = _notebook.pages[index];
      final objects = paper.objects.toList();
      objects[objects.length - 1] = shape.copyWith(opacity: preset.opacity);
      _apply(
        '规整图形',
        _notebook.withPage(
          index,
          paper.copyWith(objects: objects, automaticBlank: false),
        ),
      );
    }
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
      final strokes = [
        for (final points in entry.value)
          if (points.isNotEmpty) _stroke(points, preset),
      ];
      if (strokes.isNotEmpty) {
        var target = pages[entry.key];
        if (target.folds.isNotEmpty && notebookComplete) {
          for (final stroke in strokes) {
            target = target.makeInkRoom(stroke);
          }
        }
        pages[entry.key] = target.appendObjects(strokes);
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
    if (replacements.isEmpty) return;
    final recordsByView = <String, _Selected>{};
    for (final record in selectionView._records) {
      recordsByView.putIfAbsent(record.view.id, () => record);
    }
    final objectsByPage = <int, Map<String, NoteObject>>{};
    late final layout = pageLayout;
    // Replacements all read the same immutable notebook. Index linked views
    // once on demand, rather than scanning every page for each selected view.
    late final linkedObjects = () {
      final result = <String, List<(int, NoteObject)>>{};
      for (var i = 0; i < _notebook.pages.length; i++) {
        for (final object in _notebook.pages[i].relations.members) {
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
          (!notebookComplete && _openingProtectedObjects.containsKey(old.id)) ||
          identical(old, replacement) ||
          (old.locked && !allowLocked)) {
        continue;
      }
      final local =
          index == _pageIndex && address == null && !_notebook.scratchpadMode
          ? replacement
          : replacement.copyWith(
              id: actualId,
              // A single-page edit owns this page's view, not hidden linked views
              // created earlier on the continuous canvas. Undo retains the link.
              crossPageId: _notebook.scratchpadMode
                  ? null
                  : replacement.crossPageId,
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
                  local.position + layout.offsetOf(index) - layout.offsetOf(i),
            );
          }
        }
      }
    }
    if (byPage.isEmpty) return;
    if (geometryChanged &&
        (_selectionByPage.length > 1 ||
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
    final seen = <String>{};
    final changed = <_Selected>[];
    for (final entry in updates.entries) {
      for (final old in _notebook.pages[entry.key].objects) {
        final next = entry.value[old.id];
        if (next == null ||
            (old.crossPageId != null && !seen.add(old.crossPageId!))) {
          continue;
        }
        changed.add((pageIndex: entry.key, object: old, view: next));
      }
    }
    final source = _PageProjection(pageLayout, changed);
    final frame = source.project(
      _selectionByPage,
      (r) => r.view.copyWith(
        position: r.view.position + source.layout.offsetOf(r.pageIndex),
      ),
    );
    _apply(
      label,
      _notebook.copyWith(pages: frame.pages),
      selectionByPage: frame.selection,
    );
  }

  /// The current paper already owns a live grid. Other papers need just
  /// one extent per immutable object list, including any ink outside the sheet.
  Iterable<NoteObject> _candidates(
    NotePage paper,
    Rect region, {
    bool topFirst = false,
  }) {
    final objects = paper.objects;
    if (objects.isEmpty) return const [];
    final ordered = topFirst ? objects.reversed : objects;
    if (!identical(paper, page)) {
      return paper.contentBounds.overlaps(region) ? ordered : const [];
    }
    final ids = _index.query(region);
    return ids.isEmpty ? const [] : ordered.where((o) => ids.contains(o.id));
  }

  NoteObject? _hit(
    NotePage paper,
    Offset point,
    double tolerance, {
    bool includeLocked = true,
  }) {
    final region = Rect.fromCircle(center: point, radius: tolerance + .01);
    for (final object in _candidates(paper, region, topFirst: true)) {
      if ((includeLocked || !object.locked) &&
          hitTestObject(object, point, tolerance: tolerance)) {
        return object;
      }
    }
    return null;
  }

  NoteObject? objectAt(
    Offset point, {
    double tolerance = 6,
    bool includeLocked = true,
  }) => _hit(page, point, tolerance, includeLocked: includeLocked);

  void selectAt(Offset point, {bool additive = false, double tolerance = 6}) {
    final object = objectAt(point, tolerance: tolerance);
    _selectPointHit(page.id, object?.id, additive: additive);
  }

  // A point hit selects exactly the top painted object. Polygon and explicit
  // ID selection still expand linked fragments and groups.
  void _selectPointHit(String? pageId, String? id, {required bool additive}) {
    _selectionRevision++;
    if (!additive) _selectionByPage = const {};
    if (pageId != null && id != null) {
      _selectionByPage = Map.unmodifiable({
        ..._selectionByPage,
        pageId: Set<String>.unmodifiable({...selectionForPage(pageId), id}),
      });
    }
    _notify();
  }

  int _selectionRevision = 0;
  int get selectionRevision => _selectionRevision;

  void selectIds(Iterable<String> ids, {bool additive = false}) {
    final wanted = ids.toSet();
    _selectHits(
      page.objects.where((o) => wanted.contains(o.id)).map((o) => (page.id, o)),
      additive: additive,
    );
  }

  void selectLasso(List<Offset> polygon, {bool additive = false}) =>
      _lasso(polygon, additive: additive);

  void selectLassoAcrossPages(
    List<Offset> documentPolygon, {
    bool additive = false,
    Set<String>? allowedPageIds,
  }) => _lasso(
    documentPolygon,
    layout: pageLayout,
    additive: additive,
    allowedPageIds: allowedPageIds,
  );

  bool _selectable(NotePage paper, Set<String>? allowed) =>
      (!_notebook.scratchpadMode || paper.id == page.id) &&
      (allowed == null || allowed.contains(paper.id));

  void _lasso(
    List<Offset> polygon, {
    ContinuousPageLayout? layout,
    required bool additive,
    Set<String>? allowedPageIds,
  }) {
    final hits = <(String, NoteObject)>[];
    var locked = 0;
    if (polygon.length >= 3) {
      final bounds = boundsOfPoints(polygon);
      final pages = layout?.pages ?? [page];
      for (final (i, paper) in pages.indexed) {
        if (!_selectable(paper, allowedPageIds)) continue;
        final offset = layout?.offsetOf(i) ?? Offset.zero;
        final box = bounds.shift(-offset);
        late final local = offset == Offset.zero
            ? polygon
            : polygon.map((p) => p - offset).toList();
        for (final object in _candidates(paper, box.inflate(.01))) {
          if (!objectIntersectsLasso(object, local, polygonBounds: box)) {
            continue;
          }
          hits.add((paper.id, object));
          if (object.locked) locked++;
        }
      }
    }
    _selectHits(
      hits,
      additive: additive,
      allowedPageIds: allowedPageIds,
      includeLocked: locked * 2 > hits.length,
    );
  }

  /// Restores a complete transient selection without modifying document data.
  void restoreSelection(Map<String, Set<String>> value) {
    _selectionRevision++;
    _selectionByPage = _freezeSelection(value);
    _pruneSelection();
    _notify();
  }

  // Count direct hits before expanding any group. A linked replica outside
  // the gesture must not change the locked-majority decision.
  void _selectHits(
    Iterable<(String, NoteObject)> hits, {
    required bool additive,
    Set<String>? allowedPageIds,
    bool includeLocked = true,
  }) {
    _selectionRevision++;
    final next = <String, Set<String>>{
      if (additive)
        for (final e in _selectionByPage.entries) e.key: Set.of(e.value),
    };
    final groups = <String>{}, links = <String>{};
    for (final (id, object) in hits) {
      if (!includeLocked && object.locked) continue;
      (next[id] ??= {}).add(object.id);
      if (object.groupId case final group?) groups.add(group);
      if (object.crossPageId case final link?) links.add(link);
    }
    if (groups.isNotEmpty || links.isNotEmpty) {
      for (final p in _notebook.pages) {
        if (!_selectable(p, allowedPageIds)) continue;
        for (final o in p.relations.members) {
          if (!includeLocked && o.locked) continue;
          if (groups.contains(o.groupId) || links.contains(o.crossPageId)) {
            (next[p.id] ??= {}).add(o.id);
          }
        }
      }
    }
    _selectionByPage = _freezeSelection(next);
    _notify();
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
    final layout = pageLayout;
    for (var i = _notebook.pages.length - 1; i >= 0; i--) {
      final p = _notebook.pages[i];
      if (allowedPageIds != null && !allowedPageIds.contains(p.id)) continue;
      final object = _hit(p, point - layout.offsetOf(i), tolerance);
      if (object != null) return (pageId: p.id, object: object);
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

  void selectAll() =>
      _selectHits(page.objects.map((o) => (page.id, o)), additive: false);

  void clearSelection() {
    _selectionRevision++;
    if (!hasSelection) return;
    _selectionByPage = const {};
    _notify();
  }

  bool selectedHit(Offset point, {double tolerance = 6}) {
    final objects = selectionView.objects.where((object) => !object.locked);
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
        _selectionByPage.length > 1 ||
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
          _selectionByPage.length > 1 ||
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
    final layout = pageLayout;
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
    final ids = <int, Set<String>>{};
    final links = <String>{};
    for (final record in selectionView._records) {
      final object = record.object;
      if (_openingProtectedObjects.containsKey(object.id) ||
          (!includeLocked && object.locked)) {
        continue;
      }
      (ids[record.pageIndex] ??= {}).add(object.id);
      if (!_notebook.scratchpadMode && object.crossPageId != null) {
        links.add(object.crossPageId!);
      }
    }
    if (ids.isEmpty) return;
    final pages = _notebook.pages.toList();
    for (var i = 0; i < pages.length; i++) {
      final local = ids[i];
      if (local == null && links.isEmpty) continue;
      final page = pages[i];
      bool remove(NoteObject object) =>
          (includeLocked || !object.locked) &&
          (local?.contains(object.id) == true ||
              links.contains(object.crossPageId));
      if (page.objects.any(remove)) {
        pages[i] = page.copyWith(
          objects: page.objects.where((o) => !remove(o)).toList(),
        );
      }
    }
    _apply('删除对象', _notebook.copyWith(pages: pages));
  }

  // A transaction projects every preview from its immutable starting state.
  _PageProjection? _projection;

  /// Redistributes complete immutable objects; page clipping hides only the gap.
  /// No point sampling, brush reconstruction or pixel scan is involved.
  void moveSelectionAcrossPages(Offset delta, {double? gap}) =>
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
    double? gap,
  }) => _projectSelection(
    _SelectionTransform(delta, scale, scaleX, scaleY, axisRotation, rotation),
    pivot,
    gap,
  );

  void _projectSelection(
    _SelectionTransform transform,
    Offset? pivot,
    double? gap,
  ) {
    final before = _transaction;
    if (before == null || !transform.valid) return;
    if (transform.isIdentity) {
      if (!identical(_notebook, before.notebook)) {
        _restore(before);
        _notify();
      }
      return;
    }
    // Existing canvas callers pass the resolved numeric gap. Keep automatic
    // Markdown joins when that value already describes the notebook layout.
    final configuredGap = before.notebook.pageGap;
    final requestedGap = gap == null || gap == (configuredGap ?? 24)
        ? configuredGap
        : gap;
    var source = _projection;
    if (source == null || source.layout.pageGap != requestedGap) {
      final moving = transactionSelection._records
          .where((r) => !r.object.locked)
          .toList();
      if (moving.isEmpty) return;
      source = _projection = _PageProjection(
        requestedGap == _notebook.pageGap &&
                identical(before.notebook.pages, _notebook.pages)
            ? pageLayout
            : ContinuousPageLayout(before.notebook.pages, gap: requestedGap),
        moving,
      );
    }
    final focus = source.layout.offsetOf(_pageIndex);
    final origin = pivot ?? source.center;
    final frame = source.project(
      before.selection,
      (r) => transform.apply(r.view, origin, id: r.object.id, offset: focus),
      preview: true,
    );
    // Each drag frame projects the same papers, not the previous frame's
    // temporary blank tail. Treating it as a page reorder breaks linked ink.
    final previous = page;
    _notebook = _extendPages(
      before.notebook.copyWith(
        pages: frame.pages,
        updatedAt: DateTime.now().toUtc(),
      ),
      previous: before.notebook,
    );
    _selectionByPage = _freezeSelection(frame.selection);
    _updatePageIndex(previous);
    _notify();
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
    double? pageGap,
  }) {
    final transform = _SelectionTransform(
      delta,
      scale,
      scaleX,
      scaleY,
      axisRotation,
      rotation,
    );
    if (!transform.valid) return;
    if (pageGap != null) {
      _projectSelection(transform, pivot, pageGap);
      return;
    }
    final baseline =
        (fromTransactionStart ? transactionSelection : selectionView).objects;
    final moving = baseline.where((o) => !o.locked).toList();
    if (moving.isEmpty) return;
    if (!_notebook.scratchpadMode &&
        (_selectionByPage.length > 1 ||
            moving.any((o) => o.crossPageId != null))) {
      final ownsTransaction = _transaction == null;
      if (ownsTransaction) beginTransaction('跨页变换');
      _projectSelection(transform, pivot, null);
      if (ownsTransaction) commitTransaction();
      return;
    }
    final origin = pivot ?? unionBounds(moving)!.center;
    updateObjects([
      for (final object in moving) transform.apply(object, origin),
    ], label: '变换对象');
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
              final selected = _selectionByPage[p.id];
              if (selected == null || selected.isEmpty) return p;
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
    for (final object in selectionView.objects) {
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
      (a, b) => (horizontal ? a.bounds.left : a.bounds.top).compareTo(
        horizontal ? b.bounds.left : b.bounds.top,
      ),
    );
    final first = moving.first.bounds, last = moving.last.bounds;
    final total = moving.fold<double>(
      0,
      (sum, unit) =>
          sum + (horizontal ? unit.bounds.width : unit.bounds.height),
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

  bool erase(
    List<Offset> path, {
    double radius = 8,
    bool wholeStroke = false,
    String label = '擦除笔迹',
  }) => _eraseInkPaths(
    {
      _pageIndex: [path],
    },
    radius,
    wholeStroke,
    label,
  );

  bool eraseAcrossPages(
    Map<int, List<List<Offset>>> paths, {
    double radius = 8,
    bool wholeStroke = false,
  }) => _eraseInkPaths(paths, radius, wholeStroke, '擦除笔迹');

  bool _eraseInkPaths(
    Map<int, List<List<Offset>>> paths,
    double radius,
    bool wholeStroke,
    String label,
  ) => _erasePages(paths, label, (paper, parts, index) {
    var objects = paper.objects;
    for (final path in parts) {
      final result = eraseInkObjects(
        objects,
        path,
        radius: radius,
        wholeStroke: wholeStroke,
        index: index,
      );
      if (result.changed) {
        objects = result.objects;
        // Split fragments are not in the original grid.
        index = null;
      }
    }
    return objects;
  });

  bool eraseScribble(List<Offset> path) => eraseScribbleAcrossPages({
    _pageIndex: [path],
  });

  bool eraseScribbleAcrossPages(Map<int, List<List<Offset>>> paths) {
    final contacts = [
      for (final entry in paths.entries)
        if (entry.key >= 0 && entry.key < _notebook.pages.length)
          ScribbleContactPage(
            clip: Offset.zero & _notebook.pages[entry.key].size,
            fragments: entry.value,
            objects: _notebook.pages[entry.key].objects,
            index: entry.key == _pageIndex ? _index : null,
          ),
    ];
    if (!hasScribbleInkContact(contacts)) return false;
    return _erasePages(paths, '智能涂划删除', (paper, parts, index) {
      final result = erasePageScribbleInk(
        paper.objects,
        parts,
        paper.size,
        index: index,
      );
      return result.aborted ? null : result.objects;
    });
  }

  /// Stage the whole gesture, including linked views, before publishing it.
  /// A miss returns the original list; an aborted region discards all edits.
  bool _erasePages(
    Map<int, List<List<Offset>>> paths,
    String label,
    List<NoteObject>? Function(NotePage, List<List<Offset>>, SpatialIndex?)
    erasePage,
  ) {
    List<NotePage>? changed;
    for (final entry in paths.entries) {
      final i = entry.key;
      if (i < 0 || i >= _notebook.pages.length) continue;
      final paper = (changed ?? _notebook.pages)[i];
      // An earlier fragment may already have replaced this paper.
      final next = erasePage(
        paper,
        entry.value,
        identical(paper, page) ? _index : null,
      );
      if (next == null) return false;
      if (identical(next, paper.objects)) continue;
      _replaceErased(changed ??= _notebook.pages.toList(), i, next);
    }
    if (changed == null) return false;
    _apply(label, _notebook.copyWith(pages: changed));
    return true;
  }

  void _replaceErased(
    List<NotePage> pages,
    int edited,
    List<NoteObject> after,
  ) {
    final paper = pages[edited];
    final linked = {
      for (final o in paper.relations.members)
        if (o.crossPageId != null) o.id: o,
    };
    if (_notebook.scratchpadMode && linked.isNotEmpty) {
      pages[edited] = paper.copyWith(
        objects: [
          for (final o in after)
            o.crossPageId != null && !identical(o, linked[o.id])
                ? o.copyWith(crossPageId: null)
                : o,
        ],
      );
      return;
    }
    for (final o in after) {
      if (linked.isEmpty) break;
      if (identical(linked[o.id], o)) linked.remove(o.id);
    }
    if (linked.isEmpty) {
      pages[edited] = paper.copyWith(objects: after);
      return;
    }
    final links = linked.values.map((o) => o.crossPageId!).toSet();

    // Replace complete logical strokes. Give each surviving fragment its own
    // link so moving one cannot resurrect the erased segment from another view.
    late final layout = pageLayout;
    final additions = <int, List<NoteObject>>{};
    for (final fragment in after.where((o) => links.contains(o.crossPageId))) {
      final global = fragment.copyWith(
        position: fragment.position + layout.offsetOf(edited),
      );
      final targets = layout.visiblePages(objectBounds(global), margin: 0);
      final link = newId('cross');
      for (final i in targets) {
        (additions[i] ??= []).add(
          global.copyWith(
            id: i == edited ? fragment.id : '$link@${pages[i].id}',
            crossPageId: targets.length > 1 ? link : null,
            position: global.position - layout.offsetOf(i),
          ),
        );
      }
    }
    for (final (i, p) in pages.indexed) {
      if (i != edited &&
          !additions.containsKey(i) &&
          !p.relations.members.any((o) => links.contains(o.crossPageId))) {
        continue;
      }
      pages[i] = p.copyWith(
        objects: [
          for (final o in i == edited ? after : p.objects)
            if (!links.contains(o.crossPageId)) o,
          ...?additions[i],
        ],
      );
    }
  }
}
