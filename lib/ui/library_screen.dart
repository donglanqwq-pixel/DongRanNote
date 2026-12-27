import 'new_note_dialog.dart';

import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/gestures.dart';

import 'library_note_drag.dart';
import 'library_drawer_swipe.dart';

import 'package:flutter/services.dart' show HapticFeedback;
import 'package:flutter/services.dart'
    show HardwareKeyboard, KeyDownEvent, LogicalKeyboardKey;
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../core/editor_controller.dart';
import '../core/geometry.dart' show unionBounds;
import '../core/reusable_content.dart';
import '../core/models.dart';
import '../core/image_display_resolution.dart';
import '../core/pdf_display_resolution.dart';
import '../core/viewport.dart';
import '../data/export_service.dart';
import '../data/library_repository.dart';
import '../data/media_service.dart';
import '../data/note_search.dart';
import '../data/note_sync_editor_guard.dart';
import '../data/image_import.dart';
import '../platform/native_files.dart';
import '../platform/external_drop.dart';
import '../platform/browser_note_drag.dart' show DragFileOffer;
import '../platform/browser_page_context_menu.dart';
import '../platform/close_guard.dart';
import 'common.dart';
import 'note_menu.dart';
import 'note_sync_status.dart';
import 'note_sync_panel.dart';
import '../platform/note_sync_controller.dart';
import 'card_menu.dart';
import 'note_selection_checkbox.dart';
import 'note_search_results.dart';
import 'reusable_content_dialog.dart';
import 'note_busy_overlay.dart';
import 'file_delivery_actions.dart';
import 'notebook_export.dart';
import 'note_snapshots_dialog.dart';
import 'menu_motion.dart';
import 'app_theme.dart';
import 'library_background.dart';
import 'library_controls.dart';
import 'library_selection_summary.dart';
import 'crop_dialog.dart';
import 'editor_screen.dart';
import 'note_painter.dart';
import 'note_windows.dart';
import 'settings_screen.dart';

const _gridActionEdge = 2.0;
const _gridCheckboxVisualOffset = Offset(0, -2);
const _itemActionTarget = 44.0;

typedef SplitNoteChoice = ({String id, NoteSearchHit? hit, String? query});

class LibraryScreen extends StatefulWidget {
  const LibraryScreen({super.key, required this.repository})
    : _excludedId = null,
      _destination = null;

  const LibraryScreen._forSplit(this.repository, this._excludedId)
    : _destination = null;

  const LibraryScreen._forMove(this.repository, this._destination)
    : _excludedId = null;

  final ({Set<String> excluded, Set<String?> parents, String? start})?
  _destination;

  static Future<SplitNoteChoice?> pickForSplit(
    BuildContext context, {
    required LibraryRepository repository,
    required String currentNoteId,
  }) => Navigator.of(context).push(
    MaterialPageRoute<SplitNoteChoice>(
      builder: (_) => LibraryScreen._forSplit(repository, currentNoteId),
    ),
  );

  final String? _excludedId;
  final LibraryRepository repository;
  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

typedef _LibraryDrag = ({
  String source,
  Set<String> notes,
  Set<String> folders,
  Set<String?> parents,
});

class _LibraryScreenState extends State<LibraryScreen> {
  static const _folderPreviewIconSize = 90.0;
  static const _openingIndicatorDelay = Duration(milliseconds: 180);
  static const _openingMediaBudget = Duration(seconds: 2);
  static const _openingMediaEdge = 512.0;
  static const _locationMotion = Duration(milliseconds: 400);
  static const _sidebarItemInsets = EdgeInsets.symmetric(
    horizontal: 12,
    vertical: 2,
  );
  static const _gridCardWidth = 127.5;
  static const _gridCoverHeight = 98.0;
  static const _gridCardVerticalInset = 12.0;
  static const _gridCoverBottom = 2.0;
  static const _gridCoverInsets = EdgeInsets.fromLTRB(
    8,
    _gridCardVerticalInset,
    8,
    _gridCoverBottom,
  );
  static const _gridFooterHeight = 44.0;
  static const _gridCardHeight =
      _gridCoverHeight +
      2 * _gridCardVerticalInset +
      _gridCoverBottom +
      _gridFooterHeight;
  late final MediaService media = MediaService(widget.repository);
  String mode = 'all', query = '';
  bool _syncOpen = false;
  void _openSync() {
    if (busy || _currentEditorOpen || _picking) return;
    _scaffold.currentState?.closeDrawer();
    if (_syncOpen) return;
    _noteDrags.cancel();
    _libraryFocus.requestFocus();
    setState(() => _syncOpen = true);
  }

  void _closeSync() {
    if (_syncOpen) setState(() => _syncOpen = false);
  }

  String? folderId;
  final _locationAncestors = <String>[];
  final _trashLocationHistory = <(String?, String)>[];
  LibrarySort sort = LibrarySort.updated;
  LibrarySort _trashSort = LibrarySort.deleted;
  LibrarySort get _currentSort => mode == 'trash' ? _trashSort : sort;
  bool grid = true, busy = false;
  bool _settingsOpen = false;
  bool _selectionMode = false, _searchVisible = false;
  (int, int) _leavingSelectionCounts = (0, 0);
  final _scaffold = GlobalKey<ScaffoldState>();
  final _navigationDrawer = GlobalKey();
  final _libraryFocus = FocusNode(debugLabel: 'Library keyboard');
  final _searchText = TextEditingController();

  Future<void> _openSettings() async {
    if (busy || _currentEditorOpen || _picking || _settingsOpen) return;
    _settingsOpen = true;
    try {
      final scaffold = _scaffold.currentState;
      if (scaffold?.isDrawerOpen ?? false) scaffold!.closeDrawer();
      // onDrawerChanged(false) fires when closing starts, not when the drawer
      // is offscreen. Wait for its real unmount rather than guessing a delay.
      while (mounted && _navigationDrawer.currentContext != null) {
        await SchedulerBinding.instance.endOfFrame;
        if (_scaffold.currentState?.isDrawerOpen ?? false) return;
      }
      if (!mounted ||
          busy ||
          _currentEditorOpen ||
          ModalRoute.isCurrentOf(context) == false) {
        return;
      }
      await Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          builder: (_) => SettingsScreen(repository: repo, fromLibrary: true),
        ),
      );
    } finally {
      _settingsOpen = false;
    }
  }

  _LibraryDrag? _draggedItems;
  Object? _nativeHover;
  late final _noteDrags = LibraryNoteDragCoordinator(
    enabled: () =>
        mounted &&
        !busy &&
        !_syncOpen &&
        mode != 'trash' &&
        !_currentEditorOpen &&
        (ModalRoute.of(context)?.isCurrent ?? false),
    onTouchHoldChanged: () => _updateDragFeedback(() {}),
    onStart: (id) {
      if (mounted && !_disposing) {
        HapticFeedback.selectionClick();
        final items = _dragItems(id);
        _updateDragFeedback(() => _draggedItems = items);
      }
    },
    onEnd: () {
      _updateDragFeedback(() => _draggedItems = null);
    },
    onHover: (token) {
      if (mounted && !_disposing && _nativeHover != token) {
        if (token != null) HapticFeedback.selectionClick();
        _updateDragFeedback(() => _nativeHover = token);
      }
    },
  );
  MaterialPageRoute<void>? _editorRoute;
  Object? _openingRequest;
  Timer? _openingIndicatorTimer;
  bool _showOpeningIndicator = false;
  String? _openingIndicatorLabel;
  ({List<NotebookCatalogEntry> notes, bool emptyLibrary})? _importUnderlay;
  ({Size size, TextScaler scaler, Widget child})? _catalogUnderlay;
  Widget? _idleLibrary;
  bool get _currentEditorOpen =>
      _openingRequest != null || (_editorRoute?.isActive ?? false);
  bool _disposing = false;
  final selected = <String>{};
  final selectedFolders = <String>{};
  Set<String>? _selectionSearchIds;
  Future<Set<String>?>? _searchMatches;
  late final nativeFiles = NativeFiles();
  bool get _moving => widget._destination != null;
  bool get _picking => _moving || widget._excludedId != null;

  bool _allowedFolder(NoteFolder folder) =>
      !(widget._destination?.excluded.contains(folder.id) ?? false);
  late final ExternalDropReceiver _dropReceiver;
  ({String? folder, String mode, int restoreEpoch})? _dropDestination;
  StreamSubscription<IncomingFile>? _incomingSubscription;
  StreamSubscription<String>? _incomingErrors;
  Future<void> _incomingQueue = Future<void>.value();
  int _incomingPending = 0;
  late final void Function() _removeCloseGuard;
  LibraryRepository get repo => widget.repository;
  bool get _emptyNotebookLibrary =>
      !repo.catalogEntries.any((entry) => entry.kind == NotebookKind.note);
  bool get hasSelection => selected.isNotEmpty || selectedFolders.isNotEmpty;
  Color _folderDisplayColor(BuildContext context, int color) {
    final hsl = HSLColor.fromColor(parseThemeSeed(color));
    final dark = Theme.of(context).brightness == Brightness.dark;
    return hsl
        .withLightness(
          dark ? math.max(.68, hsl.lightness) : hsl.lightness.clamp(.36, .52),
        )
        .toColor();
  }

  void _updateDragFeedback(VoidCallback change) {
    if (!mounted || _disposing) return;
    // A source can disappear during sliver reconciliation. Clear native state
    // immediately, but wait until the tree unlocks before rebuilding its owner.
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _updateDragFeedback(change),
      );
    } else {
      setState(change);
    }
  }

  void _clearSelection() {
    if (_selectionMode) {
      _leavingSelectionCounts = (selected.length, selectedFolders.length);
    }
    _selectionMode = false;
    _selectionSearchIds = null;
    selected.clear();
    selectedFolders.clear();
  }

  void _toggleSelection(Set<String> selection, String id) => setState(() {
    HapticFeedback.selectionClick();
    _selectionMode = true;
    if (!selection.remove(id)) selection.add(id);
  });
  @override
  void initState() {
    super.initState();
    folderId = widget._destination?.start;
    _rememberLocationAncestors();
    repo.addListener(_reconcileLocation);
    // The original library remains mounted and owns incoming files and drops.
    if (_picking) return;
    _dropReceiver = ExternalDropReceiver(
      documents: true,
      accept: _canImportDrop,
      onBegin: (point) {
        if (!_canImportDrop(point)) return false;
        _dropDestination = (
          folder: folderId,
          mode: mode,
          restoreEpoch: repo.restoreEpoch,
        );
        return true;
      },
      onDrop: _importDrop,
      onError: (message) {
        if (mounted && !_disposing) showNotice(context, message);
      },
    );
    _removeCloseGuard = appCloseGuards.add(() async {
      if (busy) throw StateError('正在处理文件，请等待完成后再关闭。');
      await _incomingQueue;
    }, hasPendingChanges: () => busy || _incomingPending > 0);
    _incomingSubscription = nativeFiles.incoming.listen((file) {
      _incomingPending++;
      _incomingQueue = _incomingQueue
          .then((_) => _importIncoming(file))
          .whenComplete(() => _incomingPending--);
    });
    _incomingErrors = nativeFiles.errors.listen((message) {
      if (mounted && !_disposing) showNotice(context, message);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      nativeFiles.initialize();
      if (repo.recoveryWarning != null) {
        showNotice(context, repo.recoveryWarning!);
      }
    });
  }

  @override
  void dispose() {
    _disposing = true;
    repo.removeListener(_reconcileLocation);
    _openingIndicatorTimer?.cancel();
    _searchText.dispose();
    _libraryFocus.dispose();
    if (!_picking) {
      _noteDrags.dispose();
      _dropReceiver.dispose();
      _removeCloseGuard();
      _incomingSubscription?.cancel();
      _incomingErrors?.cancel();
      nativeFiles.dispose();
    }
    media.dispose();
    super.dispose();
  }

  bool _canImportDrop(Offset point) =>
      mounted &&
      !_disposing &&
      !_selectionMode &&
      !_syncOpen &&
      !busy &&
      !_currentEditorOpen &&
      mode != 'trash' &&
      ModalRoute.isCurrentOf(context) == true &&
      (Offset.zero & MediaQuery.sizeOf(context)).contains(point);

  Future<void> _importDrop(
    List<ExternalDropPayload> items,
    List<String> rejectedItems,
  ) async {
    final destination = _dropDestination;
    _dropDestination = null;
    if (items.isEmpty ||
        destination == null ||
        !_canImportDrop(items.first.position) ||
        destination.folder != folderId ||
        destination.mode != mode ||
        destination.restoreEpoch != repo.restoreEpoch) {
      return;
    }
    await _runFileImport(foreground: true, () async {
      final notes = <Notebook>[];
      Object? firstError;
      final failures = List<String>.of(rejectedItems);
      final warnings = <String>[];
      for (final item in items) {
        if (!mounted || destination.restoreEpoch != repo.restoreEpoch) {
          return null;
        }
        try {
          if (item.document &&
              ExternalDropPayload.documentExtension(item.name!) == 'dlnote') {
            notes.add(
              await repo.importNative(
                item.bytes!,
                folderId: destination.folder,
              ),
            );
            continue;
          }
          final List<NotePage> pages;
          var chapters = <NoteChapter>[];
          String? outlineWarning;
          if (item.document) {
            final imported = await media.importDroppedPaper(
              item.bytes!,
              item.name!,
            );
            pages = imported.pages;
            chapters = imported.chapters;
            outlineWarning = imported.outlineWarning;
          } else if (item.bytes case final bytes?) {
            final image = await media.importImage(bytes, item.name!);
            pages = [
              NotePage(
                id: newId('page'),
                width: image.width,
                height: image.height,
                background: PageBackground(
                  kind: BackgroundKind.image,
                  assetId: image.assetId,
                ),
              ),
            ];
          } else {
            final savedStyle = repo.settings['defaultPaperStyle'];
            final style = savedStyle is Map
                ? PaperStyle.fromJson(Map<String, dynamic>.from(savedStyle))
                : PaperStyle();
            final page = style.createPage();
            final margin = math.min(
              48.0,
              math.min(page.width, page.height) / 8,
            );
            pages = [
              page.copyWith(
                objects: [
                  NoteObject(
                    id: newId('text'),
                    type: ObjectType.text,
                    text: item.text!,
                    position: Offset(margin, margin),
                    width: page.width - margin * 2,
                    height: page.height - margin * 2,
                  ),
                ],
              ),
            ];
          }
          if (!mounted || destination.restoreEpoch != repo.restoreEpoch) {
            return null;
          }
          final note = Notebook(
            id: newId('note'),
            title: item.name?.replaceFirst(RegExp(r'\.[^.]+$'), '') ?? '拖入文字',
            folderId: destination.folder,
            pages: pages,
            chapters: chapters,
          );
          await repo.saveNotebook(
            note,
            expectedRestoreEpoch: destination.restoreEpoch,
          );
          notes.add(note);
          if (mounted && outlineWarning != null) {
            warnings.add('${item.name}：$outlineWarning');
          }
        } catch (error) {
          firstError ??= error;
          failures.add('${item.name ?? '拖入内容'}：$error');
        }
      }
      if (notes.isEmpty && firstError != null) {
        if (firstError is! FormatException) throw firstError;
        throw FormatException(failures.join('\n'));
      }
      final notices = [
        if (notes.length > 1 || firstError != null) '已导入 ${notes.length} 本笔记。',
        if (failures.isNotEmpty) '部分内容未导入：${failures.join('\n')}',
        ...warnings,
      ];
      if (mounted && notices.isNotEmpty) {
        showNotice(context, notices.join('\n'));
      }
      if (notes.length == 1 && firstError == null) return notes.single;
      if (mounted && notices.isEmpty) {
        showNotice(context, '已导入 ${notes.length} 本笔记。');
      }
      return null;
    });
  }

  Future<void> _importIncoming(IncomingFile file) async {
    if (!mounted) return;
    await guarded(context, () async {
      final name = file.name.toLowerCase();
      if (name.endsWith('.dlbackup')) {
        final prepared = await repo.prepareBackup(file.bytes);
        final info = prepared.summary;
        if (!mounted) return;
        if (await confirmAction(
          context,
          '合并传入的完整备份？',
          '已校验 ${info.noteCount} 份内容、${info.pageCount} 页。当前内容将保留；可在设置中使用替换恢复。',
        )) {
          await repo.restorePreparedBackups([prepared]);
        }
        return;
      }
      await _runFileImport(
        foreground:
            !busy &&
            !_currentEditorOpen &&
            (ModalRoute.isCurrentOf(context) ?? true),
        () async {
          if (name.endsWith('.dlnote')) {
            return repo.importNative(file.bytes, folderId: folderId);
          }
          List<NotePage> pages;
          var chapters = <NoteChapter>[];
          String? outlineWarning;
          if (name.endsWith('.pdf') ||
              name.endsWith('.md') ||
              name.endsWith('.markdown')) {
            final imported = await media.importDroppedPaper(
              file.bytes,
              file.name,
            );
            pages = imported.pages;
            chapters = imported.chapters;
            outlineWarning = imported.outlineWarning;
          } else {
            if (!mounted) return null;
            final crop = await showCropDialog(context, file.bytes);
            if (crop == null) return null;
            final object = await media.importImage(
              file.bytes,
              file.name,
              crop: crop,
            );
            pages = [
              NotePage(
                id: newId('page'),
                width: object.width,
                height: object.height,
                background: PageBackground(
                  kind: BackgroundKind.image,
                  assetId: object.assetId,
                  crop: crop,
                ),
              ),
            ];
          }
          final note = Notebook(
            id: newId('note'),
            title: file.name.replaceFirst(RegExp(r'\.[^.]+$'), ''),
            folderId: folderId,
            pages: pages,
            chapters: chapters,
          );
          await repo.saveNotebook(note);
          if (mounted && outlineWarning != null) {
            showNotice(context, '${file.name}：$outlineWarning');
          }
          return note;
        },
      );
    });
  }

  Future<void> open(Notebook note) => _openNotebook(note.id, note.title);

  Future<void> _openNotebook(
    String noteId,
    String title, {
    NoteSearchHit? searchHit,
    String? searchQuery,
    bool newWindow = false,
  }) async {
    if (!mounted || _disposing) return;
    if (_openingRequest != null) return;
    if (_picking) {
      if (noteId == widget._excludedId ||
          ModalRoute.isCurrentOf(context) != true) {
        return;
      }
      Navigator.of(
        context,
      ).pop<SplitNoteChoice>((id: noteId, hit: searchHit, query: searchQuery));
      return;
    }
    final windows = NoteWindows.of(context);
    if (windows != null && !windows.beginOpen(noteId)) return;
    if (_editorRoute?.isActive ?? false) {
      windows?.endOpen(noteId);
      showNotice(context, '「$title」已保存到笔记库；返回后可打开。');
      return;
    }
    _dropDestination = null;
    final origin = ModalRoute.of(context);
    final request = Object();
    final fromBusyOperation = busy;
    setState(() {
      _openingRequest = request;
      _showOpeningIndicator = fromBusyOperation;
      _openingIndicatorLabel = fromBusyOperation ? null : '正在打开笔记';
    });
    if (!fromBusyOperation) {
      _openingIndicatorTimer = Timer(_openingIndicatorDelay, () {
        if (mounted &&
            !_disposing &&
            identical(_openingRequest, request) &&
            (origin?.isCurrent ?? true)) {
          setState(() => _showOpeningIndicator = true);
        }
      });
    }
    MaterialPageRoute<void>? route;
    MediaService? openingMedia;
    final syncOpening = NoteSyncEditorGuard.forRepository(repo)
        .beginOpening(noteId);
    try {
      await syncOpening.ready;
      // Finish content transactions already in progress, especially a snapshot
      // restore, before choosing the notebook and its editor restore epoch.
      await repo.flush();
      if (!mounted || _disposing || (origin != null && !origin.isCurrent)) {
        return;
      }
      final entry = repo.catalogEntry(noteId);
      if (entry != null && entry.kind != NotebookKind.note) {
        _endOpening(request);
        syncOpening.close();
        await _useReusableContent(entry.kind);
        return;
      }
      final opening = await repo.openNotebookPage(
        noteId,
        initialPageId: searchHit?.pageId,
      );
      final current = opening.notebook;
      if (current.deletedAt != null) return;
      if (!mounted || _disposing || (origin != null && !origin.isCurrent)) {
        return;
      }
      var snapshotEntrance = false;
      EditorWorkspace workspace(MediaService? media) => EditorWorkspace(
        snapshotEntrance: snapshotEntrance,
        initial: EditorScreen(
          repository: repo,
          notebook: current,
          opening: opening,
          openingMedia: media,
          initialSearchHit: searchHit,
          initialSearchQuery: searchQuery,
        ),
      );
      if (newWindow && windows != null) {
        await windows.openWindow(current.title, workspace(null));
        _recordOpenedAfterEntrance(noteId);
        return;
      }
      final page = current.pages.firstWhere(
        (p) => p.id == opening.initialPageId,
      );
      final size = MediaQuery.sizeOf(context);
      final fit = (size.width / page.width).clamp(
        ViewportController.defaultMinScale,
        ViewportController.defaultMaxScale,
      );
      final scale = math.min(
        fit,
        _openingMediaEdge / math.max(page.width, page.height),
      );
      final visible = Rect.fromLTWH(
        (page.width - size.width / fit) / 2,
        0,
        size.width / fit,
        size.height / fit,
      );
      final images = pageImagePixelDemands(page, visible, scale, 1);
      if (images.isNotEmpty ||
          (page.background.kind.isDocument &&
              page.background.assetId != null)) {
        openingMedia = MediaService(repo, reuseSourcePdf: true);
        try {
          await openingMedia
              .preparePage(
                page,
                pixels: pdfDisplayPixels(
                  pageSize: page.size,
                  crop: page.background.crop,
                  scale: scale,
                  devicePixelRatio: 1,
                ),
                imageDemandsByAsset: images,
              )
              .timeout(_openingMediaBudget);
        } catch (_) {
          // Keep the editable note accessible if a decoder reports an error
          // or does not respond within the entrance budget. The editor keeps
          // the same cache and its normal loading/error display.
        }
        if (!mounted || _disposing || (origin != null && !origin.isCurrent)) {
          return;
        }
        if (opening.restoreEpoch != repo.restoreEpoch ||
            !identical(opening.entry, repo.catalogEntry(noteId))) {
          throw const StoreConflictException(message: '笔记已更新，请重新打开。');
        }
      }
      final handedOff = openingMedia;
      // Late media and search positioning remain live throughout the entrance.
      snapshotEntrance =
          searchHit == null &&
          !page.background.kind.isDocument &&
          !page.objects.any((object) => object.type == ObjectType.image);
      route = _LibraryEditorRoute(
        builder: (_) => workspace(handedOff),
        openingMedia: handedOff,
        onEntranceSettled: () => _recordOpenedAfterEntrance(noteId),
      );
      _editorRoute = route;
      final closed = Navigator.of(context).push(route);
      openingMedia = null;
      // Start the editor transition before releasing the source overlay. Its
      // exit retains the current alpha, so the library never flashes bright.
      _endOpening(request);
      // initState registers the editor's save barrier in this frame. Keep the
      // reservation until that writer has taken ownership of the loaded note.
      await WidgetsBinding.instance.endOfFrame;
      syncOpening.close();
      await closed;
    } catch (error) {
      if (mounted && !_disposing) showNotice(context, '打开失败：$error');
    } finally {
      windows?.endOpen(noteId);
      syncOpening.close();
      openingMedia?.dispose();
      if (identical(_editorRoute, route)) _editorRoute = null;
      _endOpening(request);
      if (route != null && mounted && (origin?.isCurrent ?? true)) {
        _libraryFocus.requestFocus();
      }
    }
  }

  void _recordOpenedAfterEntrance(String id) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_disposing) {
        unawaited(guarded(context, () => repo.markOpened(id)));
      }
    });
    SchedulerBinding.instance.ensureVisualUpdate();
  }

  void _endOpening(Object request) {
    if (!identical(_openingRequest, request)) return;
    _openingIndicatorTimer?.cancel();
    _openingIndicatorTimer = null;
    if (!mounted || _disposing) return;
    setState(() {
      _openingRequest = null;
      _showOpeningIndicator = false;
    });
  }

  Future<void> _useReusableContent(NotebookKind kind) async {
    final destination = mode == 'all' ? folderId : null;
    final content = await showReusableContentLibrary(
      context,
      repository: repo,
      initialKind: kind,
    );
    if (!mounted || content == null) return;
    final epoch = repo.restoreEpoch;
    final window = MediaQuery.sizeOf(context);
    final note = await guarded(context, () async {
      final blank = repo.blankNotebook(content.title, folderId: destination);
      final Notebook result;
      if (content.kind == NotebookKind.template) {
        result = blank.copyWith(
          pages: [
            instantiatePageTemplate(content, destinationNoteId: blank.id),
          ],
        );
      } else {
        final editor = EditorController(blank);
        try {
          // The editor opens at page width. Center the copy in the part
          // visible at launch, keeping tall originals on the sheet.
          final page = editor.page;
          final objects = content.pages.single.objects;
          final bounds = unionBounds(objects);
          if (bounds == null) throw StateError('素材为空');
          final visibleHeight = window.height * page.width / window.width;
          final y = math.min(
            page.height,
            math.max(visibleHeight, bounds.height),
          );
          editor.insertMaterial(objects, center: Offset(page.width / 2, y / 2));
          result = editor.notebook;
        } finally {
          editor.dispose();
        }
      }
      await repo.saveNotebook(result, expectedRestoreEpoch: epoch);
      return result;
    });
    if (note != null && mounted) await open(note);
  }

  Future<void> createNote() async {
    final favorite = mode == 'favorite';
    final name = await showNewNoteDialog(
      context,
      repo.catalogEntries.map((n) => n.title),
    );
    if (name == null || !mounted) return;
    _reconcileLocation();
    if (_picking) setState(() => busy = true);
    try {
      final note = await guarded(context, () async {
        if (!favorite) return repo.createNotebook(name, folderId: folderId);
        final note = repo
            .blankNotebook(name, folderId: folderId)
            .copyWith(favorite: true);
        await repo.saveNotebook(note, expectedRestoreEpoch: repo.restoreEpoch);
        return note;
      });
      if (note != null && mounted) await open(note);
    } finally {
      if (mounted && _picking) setState(() => busy = false);
    }
  }

  Future<void> createFolder() async {
    final fromDrawer = _scaffold.currentState?.isDrawerOpen ?? false;
    final name = await requestText(context, '新建文件夹', hint: '文件夹名称');
    if (name != null && mounted) {
      _reconcileLocation();
      final created = await guarded(
        context,
        () => repo.createFolder(name, parentId: folderId),
      );
      if (mounted && created != null && (_moving || fromDrawer)) {
        _openFolder(created);
      }
    }
  }

  Future<void> import(String type) async {
    if (busy || _currentEditorOpen) return;
    final selection = await guarded(
      context,
      () => FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: type == 'pdf'
            ? ['pdf']
            : type == 'native'
            ? ['dlnote']
            : ['png', 'jpg', 'jpeg', 'webp', 'bmp'],
        allowMultiple: true,
        withData: true,
      ),
    );
    if (selection == null || !mounted || busy || _currentEditorOpen) return;
    await _runFileImport(foreground: true, () async {
      Notebook note;
      final files = selection.files;
      for (final file in files) {
        if (file.bytes == null) throw const FormatException('无法读取所选文件');
      }
      if (files.isEmpty) return null;
      if (type == 'native') {
        final notes = await repo.importNativeBatch(
          files.map((file) => file.bytes!).toList(),
          folderId: folderId,
        );
        if (notes.length != 1) {
          if (mounted) showNotice(context, '已导入 ${notes.length} 本笔记。');
          return null;
        }
        note = notes.single;
      } else {
        final pages = <NotePage>[];
        final chapters = <NoteChapter>[];
        final outlineWarnings = <String>[];
        for (final file in selection.files) {
          final bytes = file.bytes;
          if (bytes == null) throw const FormatException('无法读取所选文件');
          if (type == 'pdf') {
            final imported = await media.importPdfDocument(bytes, file.name);
            pages.addAll(imported.pages);
            chapters.addAll(imported.chapters);
            if (imported.outlineWarning case final warning?) {
              outlineWarnings.add('${file.name}：$warning');
            }
          } else {
            if (!mounted) return null;
            final prepared = await prepareImageImport(bytes, file.name);
            if (!mounted) return null;
            final crop = await showCropDialog(context, prepared.bytes);
            if (crop == null) continue;
            final object = await media.importImage(
              prepared.bytes,
              prepared.filename,
              crop: crop,
            );
            pages.add(
              NotePage(
                id: newId('page'),
                width: object.width,
                height: object.height,
                background: PageBackground(
                  kind: BackgroundKind.image,
                  assetId: object.assetId,
                  crop: crop,
                ),
              ),
            );
          }
        }
        if (pages.isEmpty) return null;
        final filename = selection.files.first.name;
        note = Notebook(
          id: newId('note'),
          title: filename.replaceFirst(RegExp(r'\.[^.]+$'), ''),
          folderId: folderId,
          pages: pages,
          chapters: chapters,
        );
        await repo.saveNotebook(note);
        if (mounted && outlineWarnings.isNotEmpty) {
          showNotice(context, outlineWarnings.join('\n'));
        }
      }
      return note;
    });
  }

  Future<void> _runFileImport(
    Future<Notebook?> Function() persist, {
    required bool foreground,
  }) async {
    if (foreground) {
      setState(() {
        _importUnderlay = (
          notes: _queryVisibleNotes(),
          emptyLibrary: _emptyNotebookLibrary,
        );
        busy = true;
      });
    }
    var handoff = false;
    try {
      final note = await persist();
      if (note == null || !mounted || _disposing) return;
      if (foreground) {
        handoff = true;
        // Keep the original library scene under the entrance. Rendering a
        // new cover here would compete with the editor's first paper.
        unawaited(
          open(note).whenComplete(() {
            if (mounted && !_disposing) setState(() => _importUnderlay = null);
          }),
        );
      } else {
        unawaited(open(note));
      }
    } catch (e) {
      if (mounted) showNotice(context, '导入失败：$e');
    } finally {
      if (foreground && mounted && !_disposing) {
        setState(() {
          busy = false;
          if (!handoff) _importUnderlay = null;
        });
      }
    }
  }

  Future<String?> pickFolder({
    required Set<String?> parents,
    Set<String> exclude = const {},
  }) => Navigator.of(context).push(
    MaterialPageRoute<String>(
      builder: (_) => LibraryScreen._forMove(repo, (
        excluded: exclude,
        parents: parents,
        start: exclude.contains(folderId) ? null : folderId,
      )),
    ),
  );

  Widget _moveActions() {
    final parents = widget._destination!.parents;
    final sameLocation = parents.length == 1 && parents.contains(folderId);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
      child: Wrap(
        alignment: WrapAlignment.end,
        spacing: 12,
        runSpacing: 8,
        children: [
          OutlinedButton.icon(
            onPressed: createFolder,
            icon: const Icon(LucideIcons.folderPlus, size: 18),
            label: const Text('新建文件夹'),
          ),
          FilledButton(
            onPressed: sameLocation || query.trim().isNotEmpty
                ? null
                : () => Navigator.pop(context, folderId ?? ''),
            child: const Text('移到这里'),
          ),
        ],
      ),
    );
  }

  String _noteFolder(String id) {
    final parent = repo.catalogEntry(id)?.folderId;
    final folder = parent == null ? null : repo.folder(parent);
    return folder == null ? '主文件夹' : folderPath(folder);
  }

  String _noteSubtitle(NotebookCatalogEntry note) => _picking && mode != 'all'
      ? _noteFolder(note.id)
      : '${note.visiblePageCount} 页 · ${dateLabel(note.updatedAt)}';

  String folderPath(NoteFolder f) {
    final parts = [f.name];
    var current = f.parentId;
    final visited = <String>{f.id};
    while (current != null && visited.add(current)) {
      final p = repo.folder(current);
      if (p == null) break;
      parts.add(p.name);
      current = p.parentId;
    }
    return parts.reversed.join(' / ');
  }

  Future<T> _withEditors<T>(
    Iterable<String> notes,
    Future<T> Function() action, {
    Iterable<String> folders = const [],
  }) => NoteWindows.withOtherEditors(
    context,
    repo,
    action,
    notes: notes,
    folders: folders,
  );

  Future<void> _runBatch(Future<void> Function() action) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      await action();
      if (mounted) {
        HapticFeedback.mediumImpact();
        setState(_clearSelection);
      }
    } catch (error) {
      if (mounted) showNotice(context, '操作未完成：$error');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> moveSelected(
    Iterable<String> ids, {
    Iterable<String> folders = const [],
  }) async {
    final noteIds = ids.toList(), folderIds = folders.toList();
    final excluded = repo.folderSubtreeIds(folderIds);
    final target = await pickFolder(
      exclude: excluded,
      parents: {
        for (final id in noteIds) repo.catalogEntry(id)?.folderId,
        for (final id in folderIds) repo.folder(id)?.parentId,
      },
    );
    if (target == null || !mounted) return;
    await _runBatch(
      () => _withEditors(
        noteIds,
        () => repo.moveLibraryItems(
          noteIds: noteIds,
          folderIds: folderIds,
          targetFolderId: target.isEmpty ? null : target,
        ),
      ),
    );
  }

  Future<void> changeSelectedTrash() async {
    final noteIds = selected.toList(), folderIds = selectedFolders.toList();
    final restore = mode == 'trash';
    await _runBatch(
      () => restore
          ? _restoreItems(noteIds: noteIds, folderIds: folderIds)
          : _withEditors(
              noteIds,
              () => repo.trashLibraryItems(
                noteIds: noteIds,
                folderIds: folderIds,
              ),
              folders: folderIds,
            ),
    );
  }

  Future<void> _confirmPermanentDeletion({
    List<String> noteIds = const [],
    List<String> folderIds = const [],
    bool all = false,
  }) async {
    if (busy || mode != 'trash') return;
    final items = [
      if (noteIds.isNotEmpty) '${noteIds.length} 本笔记',
      if (folderIds.isNotEmpty) '${folderIds.length} 个文件夹（含其内容）',
    ].join('和 ');
    final confirmed = await confirmAction(
      context,
      all ? '永久清空回收站？' : '删除所选项目？',
      all ? '回收站中的所有笔记和文件夹将永久删除。此操作无法撤销。' : '将永久删除 $items。此操作无法撤销。',
      action: '删除',
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    await _runBatch(() async {
      if (all) {
        await repo.emptyTrash();
      } else {
        await repo.purgeTrashedItems(noteIds: noteIds, folderIds: folderIds);
      }
      EditorController.sharedClipboard.clear();
    });
  }

  Future<void> noteAction(String action, NotebookCatalogEntry note) async {
    switch (action) {
      case 'newWindow':
        await _openNotebook(note.id, note.title, newWindow: true);
      case 'snapshots':
        await showAutomaticNoteSnapshots(context, repo, note.id);
      case 'rename':
        final name = await requestText(context, '重命名笔记', value: note.title);
        if (name != null && mounted) {
          await guarded(
            context,
            () => _withEditors([
              note.id,
            ], () => repo.renameNotebook(note.id, name)),
          );
        }
      case 'move':
        await moveSelected([note.id]);
      case 'copy':
        await _runBatch(() async {
          await _withEditors([note.id], () => repo.copyNotebook(note.id));
        });
      case 'pin':
        await guarded(
          context,
          () => _withEditors([
            note.id,
          ], () => repo.setPinned(note.id, !note.pinned)),
        );
      case 'favorite':
        await guarded(
          context,
          () => _withEditors([
            note.id,
          ], () => repo.setFavorite(note.id, !note.favorite)),
        );
      case 'delete':
        await guarded(
          context,
          () => _withEditors([note.id], () => repo.trashNotebooks([note.id])),
        );
      case 'restore':
        await guarded(context, () => _restoreItems(noteIds: [note.id]));
      case 'purge':
        await _confirmPermanentDeletion(noteIds: [note.id]);
      case 'exportDocument':
        if (busy) return;
        final epoch = repo.restoreEpoch;
        setState(() => busy = true);
        final Notebook? snapshot;
        try {
          snapshot = await guarded(
            context,
            () => _withEditors([note.id], () => repo.loadNotebook(note.id)),
          );
        } finally {
          if (mounted) setState(() => busy = false);
        }
        if (snapshot == null ||
            !mounted ||
            repo.restoreEpoch != epoch ||
            ModalRoute.isCurrentOf(context) != true) {
          return;
        }
        await showNotebookExport(
          context,
          repo: repo,
          media: media,
          notebook: snapshot,
        );
      case 'export':
        await showFileDeliveryDialog(
          context,
          title: '导出可编辑笔记',
          prepare: (_) async {
            final bytes = await _withEditors([
              note.id,
            ], () => repo.exportNative(note.id));
            if (!mounted) return null;
            return PreparedNoteFile(
              filename: '${note.title}.dlnote',
              bytes: bytes,
              mimeType: 'application/octet-stream',
            );
          },
        );
    }
  }

  Future<void> folderAction(String action, NoteFolder folder) async {
    switch (action) {
      case 'rename':
        final name = await requestText(context, '重命名文件夹', value: folder.name);
        if (name != null && mounted) {
          await guarded(context, () => repo.renameFolder(folder.id, name));
        }
      case 'move':
        final target = await pickFolder(
          exclude: repo.descendantFolderIds(folder.id),
          parents: {folder.parentId},
        );
        if (target != null && mounted) {
          await guarded(
            context,
            () => repo.moveFolder(folder.id, target.isEmpty ? null : target),
          );
        }
      case 'delete':
        await guarded(
          context,
          () => _withEditors(
            [],
            () => repo.trashFolder(folder.id),
            folders: [folder.id],
          ),
        );
      case 'restore':
        await guarded(context, () => _restoreItems(folderIds: [folder.id]));
      case 'purge':
        await _confirmPermanentDeletion(folderIds: [folder.id]);
    }
  }

  Future<void> _restoreItems({
    List<String> noteIds = const [],
    List<String> folderIds = const [],
  }) async {
    await repo.restoreLibraryItems(noteIds: noteIds, folderIds: folderIds);
    if (!mounted) return;
    final destinations = <String>{
      for (final id in noteIds)
        if (repo.catalogEntry(id) case final note?)
          if (note.deletedAt == null) _noteFolder(id),
      for (final id in folderIds)
        if (repo.folder(id) case final folder?)
          if (folder.deletedAt == null)
            repo.folder(folder.parentId ?? '') != null
                ? folderPath(repo.folder(folder.parentId ?? '')!)
                : '主文件夹',
    };
    if (destinations.isNotEmpty) {
      showNotice(
        context,
        '已恢复到${destinations.map((path) => '「$path」').join('、')}',
      );
    }
  }

  void _rememberLocationAncestors() {
    _locationAncestors.clear();
    final visited = <String>{};
    var current = repo.folder(folderId ?? '');
    while (current != null && visited.add(current.id)) {
      _locationAncestors.add(current.id);
      current = repo.folder(current.parentId ?? '');
    }
  }

  bool _validLocation(String id) {
    final folder = repo.folder(id);
    return folder != null &&
        (mode == 'trash' ? folder.deletedAt != null : folder.deletedAt == null);
  }

  void _reconcileLocation() {
    if (!mounted || _disposing || folderId == null) return;
    if (_validLocation(folderId!)) {
      _rememberLocationAncestors();
      return;
    }
    // Retain the previous path: a remote deletion may remove the whole subtree
    // from the live catalog before this screen observes its notification.
    final parent = _locationAncestors.where(_validLocation).firstOrNull;
    setState(() {
      folderId = parent;
      _clearSelection();
      query = '';
      _searchText.clear();
      _dropDestination = null;
      _trashLocationHistory.removeWhere(
        (location) => location.$1 != null && !_validLocation(location.$1!),
      );
      _rememberLocationAncestors();
    });
  }

  void navigate(String next, {String? folder}) {
    _scaffold.currentState?.closeDrawer();
    _trashLocationHistory.clear();
    _setLocation(next, folder: folder);
  }

  void _setLocation(String next, {String? folder, String search = ''}) {
    if (!_picking) _noteDrags.cancel();
    setState(() {
      _syncOpen = false;
      mode = next;
      folderId = folder;
      _rememberLocationAncestors();
      _clearSelection();
      query = search;
      if (_searchText.text != search) _searchText.text = search;
    });
  }

  void _openFolder(NoteFolder folder) {
    if (mode == 'trash') {
      _trashLocationHistory.add((folderId, query));
      _setLocation('trash', folder: folder.id);
    } else {
      navigate('all', folder: folder.id);
    }
  }

  void _goUpFrom(NoteFolder folder) {
    if (mode == 'trash') {
      final (parent, search) = _trashLocationHistory.isEmpty
          ? (null, '')
          : _trashLocationHistory.removeLast();
      _setLocation('trash', folder: parent, search: search);
    } else {
      navigate('all', folder: folder.parentId);
    }
  }

  List<NotebookCatalogEntry> _queryVisibleNotes({bool fullText = false}) {
    if (_moving) return [];
    final searchIds = !fullText && _selectionMode ? _selectionSearchIds : null;
    final notes = repo.queryCatalog(
      folderId: folderId,
      allFolders:
          fullText ||
          query.isNotEmpty ||
          (mode != 'all' && (mode != 'trash' || folderId == null)),
      query: fullText || searchIds != null ? '' : query,
      favoritesOnly: mode == 'favorite',
      trash: mode == 'trash',
      sort: mode == 'recent' ? LibrarySort.recent : _currentSort,
    );
    if (_picking) notes.removeWhere((n) => n.id == widget._excludedId);
    if (searchIds != null) notes.removeWhere((n) => !searchIds.contains(n.id));
    return notes;
  }

  Future<void> _toggleSelectionMode() async {
    HapticFeedback.selectionClick();
    _libraryFocus.requestFocus();
    if (_selectionMode) {
      setState(_clearSelection);
      return;
    }
    Set<String>? ids;
    if (query.trim().isNotEmpty && mode != 'trash') {
      // Wait for the displayed search, including late PDF and body matches.
      final matches = _searchMatches;
      final search = (mode, folderId, query);
      ids = await matches;
      if (!mounted ||
          ids == null ||
          matches != _searchMatches ||
          search != (mode, folderId, query) ||
          _currentEditorOpen ||
          _syncOpen) {
        return;
      }
    }
    setState(() {
      _selectionSearchIds = ids;
      _selectionMode = true;
    });
  }

  bool get _coveredCatalog {
    final previous = _catalogUnderlay;
    return previous != null &&
        (_editorRoute != null || _settingsOpen) &&
        ModalRoute.isCurrentOf(context) == false &&
        previous.size == MediaQuery.sizeOf(context) &&
        previous.scaler == MediaQuery.textScalerOf(context);
  }

  // A slow open still needs the live busy overlay to fade out. Keep just
  // the scroll view in that case so visible covers do not rebuild with it.
  Widget _catalogViewport({required List<Widget> slivers}) {
    if (_coveredCatalog) return _catalogUnderlay!.child;
    final viewport = CustomScrollView(slivers: slivers);
    _catalogUnderlay = (
      size: MediaQuery.sizeOf(context),
      scaler: MediaQuery.textScalerOf(context),
      child: viewport,
    );
    return viewport;
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    // Covered editors/settings must not re-sort the hidden grid or refresh
    // thumbnails for each save. The route dependency rebuilds with current
    // repository contents as soon as the library is shown.
    animation: Listenable.merge([
      if (ModalRoute.isCurrentOf(context) != false ||
          (_editorRoute == null && !_settingsOpen)) ...[
        repo,
        repo.preferences,
      ],
    ]),
    builder: (context, _) {
      // A route push already owns the transition. Reuse the mounted library
      // instead of sorting its directory and rebuilding its controls in the
      // same frame as the incoming settings page or editor.
      if (_idleLibrary != null && _coveredCatalog) return _idleLibrary!;
      final width = MediaQuery.sizeOf(context).width;
      final wide = width >= 880;
      final compact = width < 600;
      final phone = LibraryControls.phone(context);
      final singleAction = compact && (mode != 'trash' || folderId != null);
      final gutter = phone ? 16.0 : 24.0;
      final iconGutter = phone
          ? gutter - LibraryControls.inset(context)
          : gutter;
      final textScaler = MediaQuery.textScalerOf(context);
      final cardTextGrowth = math.max(
        0.0,
        textScaler.scale(14) + textScaler.scale(12) - 26,
      );
      final folder = folderId == null ? null : repo.folder(folderId!);
      // At large type, keep the title and the folder count intact. The
      // readout can use the next line of the header, never the note grid.
      final titleSpace = textScaler.scale(22) * 4 + 8;
      final stackStatus =
          compact &&
          (folder != null ||
              mode == 'trash' ||
              width - MediaQuery.paddingOf(context).horizontal <
                  248 + titleSpace);
      final location = (mode, folderId);
      final title =
          folder?.name ??
          switch (mode) {
            'recent' => '最近打开',
            'favorite' => '收藏',
            'trash' => '回收站',
            _ => '主文件夹',
          };
      final notes = _importUnderlay?.notes ?? _queryVisibleNotes();
      final contentSearch =
          !_moving &&
          query.trim().isNotEmpty &&
          !_selectionMode &&
          mode != 'trash';
      final folders = mode == 'all' || mode == 'trash'
          ? repo.queryFolders(
              parentId: folderId,
              query: query,
              allFolders:
                  query.isNotEmpty || (mode == 'trash' && folderId == null),
              trash: mode == 'trash',
              recentlyDeletedFirst:
                  mode == 'trash' && _trashSort == LibrarySort.deleted,
            )
          : <NoteFolder>[];
      if (_moving) folders.removeWhere((folder) => !_allowedFolder(folder));
      if (contentSearch || (folders.isEmpty && notes.isEmpty) || _syncOpen) {
        _catalogUnderlay = null;
      }
      final (noteCount, folderCount) = _selectionMode
          ? (selected.length, selectedFolders.length)
          : _leavingSelectionCounts;
      final library = LibraryBackground(
        repository: repo,
        blurWallpaper: true,
        child: Focus(
          focusNode: _libraryFocus,
          autofocus: true,
          onKeyEvent: (_, event) {
            if (event is! KeyDownEvent ||
                event.logicalKey != LogicalKeyboardKey.escape ||
                ModalRoute.isCurrentOf(context) == false) {
              return KeyEventResult.ignored;
            }
            if (_scaffold.currentState?.isDrawerOpen ?? false) {
              _scaffold.currentState!.closeDrawer();
            } else if (_syncOpen) {
              unawaited(Navigator.of(context).maybePop());
            } else if (_selectionMode) {
              setState(_clearSelection);
            } else if (_searchVisible || query.isNotEmpty) {
              setState(() {
                _searchVisible = false;
                query = '';
                _searchText.clear();
              });
            } else if (_picking) {
              unawaited(Navigator.of(context).maybePop());
            } else {
              return KeyEventResult.ignored;
            }
            return KeyEventResult.handled;
          },
          child: Scaffold(
            key: _scaffold,
            backgroundColor: Colors.transparent,
            // Use the drawer's own drag controller: track the finger from
            // inside the library instead of waiting for a swipe to finish.
            drawerEdgeDragWidth: _searchVisible ? null : width,
            drawerDragStartBehavior: DragStartBehavior.down,
            drawerEnableOpenDragGesture:
                !busy &&
                _openingRequest == null &&
                _draggedItems == null &&
                !_noteDrags.touchHeld,
            drawer: wide
                ? null
                : Drawer(
                    key: _navigationDrawer,
                    backgroundColor: Colors.transparent,
                    elevation: 0,
                    shape: const RoundedRectangleBorder(
                      borderRadius: BorderRadius.horizontal(
                        right: Radius.circular(20),
                      ),
                    ),
                    child: NoteGlassSurface(
                      borderRadius: const BorderRadius.horizontal(
                        right: Radius.circular(20),
                      ),
                      child: SafeArea(child: Builder(builder: (_) => _sidebar())),
                    ),
                  ),
            body: _libraryWorkspace(
              wide: wide,
              child: Stack(
                children: [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Padding(
                        padding: EdgeInsets.fromLTRB(
                          wide ? 28 : 12,
                          phone ? 8 : 14,
                          singleAction ? iconGutter : gutter,
                          phone ? 0 : 4,
                        ),
                        child: Row(
                          children: [
                            if (!wide)
                              Builder(
                                builder: (context) => IconButton(
                                  tooltip: '打开导航',
                                  style: phone
                                      ? LibraryControls.iconButton
                                      : null,
                                  onPressed: () =>
                                      Scaffold.of(context).openDrawer(),
                                  icon: const Icon(LucideIcons.menu),
                                ),
                              ),
                            Expanded(
                              child: LayoutBuilder(
                                builder: (context, bounds) => Row(
                                  children: [
                                    Expanded(
                                      child: _locationTransition(
                                        context,
                                        key: const ValueKey(
                                          'library-location-heading',
                                        ),
                                        location: location,
                                        child: Row(
                                          children: [
                                            Expanded(
                                              child: Text(
                                                title,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: Theme.of(context)
                                                    .textTheme
                                                    .headlineMedium
                                                    ?.copyWith(
                                                      fontWeight:
                                                          FontWeight.w600,
                                                      fontSize: compact
                                                          ? 22
                                                          : 26,
                                                      letterSpacing: -0.3,
                                                      color:
                                                          NoteGlassSurface.foregroundOf(
                                                            context,
                                                          ),
                                                    ),
                                              ),
                                            ),
                                            if (folder != null &&
                                                compact &&
                                                !contentSearch)
                                              Padding(
                                                padding: const EdgeInsets.only(
                                                  right: 8,
                                                ),
                                                child: _libraryCount(
                                                  folders.length + notes.length,
                                                ),
                                              ),
                                          ],
                                        ),
                                      ),
                                    ),
                                    if (!_picking && !stackStatus)
                                      ConstrainedBox(
                                        constraints: BoxConstraints(
                                          maxWidth: compact
                                              ? math.max(
                                                  0,
                                                  bounds.maxWidth - titleSpace,
                                                )
                                              : bounds.maxWidth * .62,
                                        ),
                                        child: NoteSyncStatusBar(
                                          onOpen: _openSync,
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            ),
                            _actionGroup(
                              single: singleAction,
                              surfaceKey: const ValueKey(
                                'library-import-surface',
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  NotePresence(
                                    key: const ValueKey(
                                      'library-trash-presence',
                                    ),
                                    visible:
                                        mode == 'trash' && folderId == null,
                                    axis: Axis.horizontal,
                                    child: IconButton(
                                      tooltip: '清空回收站',
                                      style: noteDestructiveButtonStyleFor(
                                        context,
                                      ),
                                      onPressed:
                                          busy ||
                                              _selectionMode ||
                                              !repo.hasTrash
                                          ? null
                                          : () => _confirmPermanentDeletion(
                                              all: true,
                                            ),
                                      icon: const Icon(LucideIcons.trash2),
                                    ),
                                  ),
                                  if (!_picking)
                                    NoteMenuButton<String>(
                                      tooltip: '导入',
                                      onSelected: import,
                                      icon: const Icon(LucideIcons.download),
                                      itemBuilder: (menuContext) => [
                                        PopupMenuItem(
                                          value: 'pdf',
                                          child: noteMenuRow(
                                            menuContext,
                                            LucideIcons.fileText,
                                            '导入 PDF',
                                          ),
                                        ),
                                        PopupMenuItem(
                                          value: 'image',
                                          child: noteMenuRow(
                                            menuContext,
                                            LucideIcons.imagePlus,
                                            '导入图片',
                                          ),
                                        ),
                                        PopupMenuItem(
                                          value: 'native',
                                          child: noteMenuRow(
                                            menuContext,
                                            LucideIcons.notebookPen,
                                            '导入原生笔记',
                                          ),
                                        ),
                                      ],
                                    ),
                                  if (!compact) ...[
                                    _searchButton(),
                                    _sortButton(),
                                    _viewButton(),
                                    if (!_picking) _selectActionButton(context),
                                  ],
                                  if (_picking)
                                    IconButton(
                                      tooltip: _moving ? '取消移动' : '取消分屏打开',
                                      onPressed: () =>
                                          Navigator.of(context).maybePop(),
                                      icon: const Icon(LucideIcons.x),
                                    ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (!_picking && stackStatus)
                        Padding(
                          padding: EdgeInsets.symmetric(horizontal: gutter),
                          child: Align(
                            alignment: Alignment.centerRight,
                            child: NoteSyncStatusBar(
                              ownLine: true,
                              onOpen: _openSync,
                            ),
                          ),
                        ),
                      _animatedStrip(
                        context,
                        key: const ValueKey('library-search-strip'),
                        visible: _searchVisible,
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(24, 6, 24, 4),
                          child: Builder(
                            builder: (context) {
                              final foreground = NoteGlassSurface.foregroundOf(
                                context,
                              );
                              final secondary =
                                  NoteGlassSurface.secondaryForegroundOf(
                                    context,
                                  );
                              final dark =
                                  Theme.of(context).brightness ==
                                  Brightness.dark;
                              return TextFormField(
                                key: ValueKey('search-$mode-$folderId'),
                                controller: _searchText,
                                style: TextStyle(color: foreground),
                                onChanged: (v) => setState(() {
                                  query = v;
                                  _clearSelection();
                                }),
                                decoration: InputDecoration(
                                  hintText: _moving ? '搜索文件夹' : '搜索笔记、正文或文件夹',
                                  prefixIcon: const Icon(
                                    LucideIcons.search,
                                    size: 18,
                                  ),
                                  prefixIconColor: secondary,
                                  suffixIcon: query.isEmpty
                                      ? null
                                      : IconButton(
                                          tooltip: '清除搜索',
                                          icon: const Icon(
                                            LucideIcons.x,
                                            size: 16,
                                          ),
                                          onPressed: () => setState(() {
                                            query = '';
                                            _searchText.clear();
                                            _clearSelection();
                                          }),
                                        ),
                                  hintStyle: TextStyle(color: secondary),
                                  fillColor: foreground.withValues(
                                    alpha: dark ? .08 : .06,
                                  ),
                                  isDense: true,
                                ),
                              );
                            },
                          ),
                        ),
                      ),
                      Padding(
                        padding: EdgeInsets.symmetric(horizontal: gutter),
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(minHeight: 42),
                          child: LayoutBuilder(
                            builder: (context, bounds) => Row(
                              children: [
                                Expanded(
                                  child: _locationTransition(
                                    context,
                                    key: const ValueKey(
                                      'library-location-context',
                                    ),
                                    location: location,
                                    child: folder == null
                                        ? contentSearch
                                              ? const SizedBox.shrink()
                                              : _libraryCount(
                                                  folders.length + notes.length,
                                                )
                                        : _folderNavigation(
                                            folder,
                                            count: compact || contentSearch
                                                ? null
                                                : folders.length + notes.length,
                                          ),
                                  ),
                                ),
                                if (phone && compact) const SizedBox(width: 8),
                                if (compact)
                                  ConstrainedBox(
                                    constraints: BoxConstraints(
                                      maxWidth: bounds.maxWidth * .72,
                                    ),
                                    child: _actionGroup(
                                      surfaceKey: const ValueKey(
                                        'library-tools-surface',
                                      ),
                                      child: Wrap(
                                        alignment: WrapAlignment.end,
                                        crossAxisAlignment:
                                            WrapCrossAlignment.center,
                                        children: [
                                          _searchButton(),
                                          _sortButton(),
                                          _viewButton(),
                                          if (!_picking)
                                            _selectActionButton(context),
                                        ],
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      _animatedStrip(
                        context,
                        key: const ValueKey('library-selection-strip'),
                        visible: _selectionMode,
                        child: Padding(
                          padding: EdgeInsets.symmetric(
                            horizontal: wide ? 28 : 16,
                            vertical: phone ? 2 : 6,
                          ),
                          child: _actionGroup(
                            key: const ValueKey('library-selection-bar'),
                            surfaceKey: const ValueKey(
                              'library-selection-surface',
                            ),
                            padding: EdgeInsets.symmetric(
                              horizontal: phone ? 6 : 10,
                              vertical: 4,
                            ),
                            child: SingleChildScrollView(
                              scrollDirection: Axis.horizontal,
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  LibrarySelectionSummary(
                                    notes: noteCount,
                                    folders: folderCount,
                                  ),
                                  Wrap(
                                    spacing: phone ? 2 : 8,
                                    children: [
                                      TextButton(
                                        onPressed: busy
                                            ? null
                                            : () => setState(() {
                                                HapticFeedback.selectionClick();
                                                selected.addAll(
                                                  notes.map((n) => n.id),
                                                );
                                                selectedFolders.addAll(
                                                  folders.map((f) => f.id),
                                                );
                                              }),
                                        child: const Text('全选'),
                                      ),
                                      NotePresence(
                                        visible: mode != 'trash',
                                        axis: Axis.horizontal,
                                        child: TextButton(
                                          onPressed: !hasSelection || busy
                                              ? null
                                              : () => moveSelected(
                                                  selected.toList(),
                                                  folders: selectedFolders
                                                      .toList(),
                                                ),
                                          child: const Text('移动'),
                                        ),
                                      ),
                                      TextButton(
                                        style: mode == 'trash'
                                            ? null
                                            : noteDestructiveButtonStyleFor(
                                                context,
                                              ),
                                        onPressed: !hasSelection || busy
                                            ? null
                                            : changeSelectedTrash,
                                        child: Text(
                                          mode == 'trash' ? '恢复' : '删除',
                                        ),
                                      ),
                                      NotePresence(
                                        visible: mode == 'trash',
                                        axis: Axis.horizontal,
                                        child: TextButton(
                                          style: noteDestructiveButtonStyleFor(
                                            context,
                                          ),
                                          onPressed: !hasSelection || busy
                                              ? null
                                              : () => _confirmPermanentDeletion(
                                                  noteIds: selected.toList(),
                                                  folderIds: selectedFolders
                                                      .toList(),
                                                ),
                                          child: const Text('删除'),
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                      Expanded(
                        child: LibraryDrawerSwipe(
                          enabled: !wide,
                          canOpen: () => !busy && _draggedItems == null,
                          onOpen: () => _scaffold.currentState?.openDrawer(),
                          child: NoteContentTransition(
                            duration: _locationMotion,
                            child: KeyedSubtree(
                              key: ValueKey(
                                '$mode-$folderId-$grid-$_currentSort-${notes.isEmpty && folders.isEmpty}',
                              ),
                              child: contentSearch
                                  ? NoteSearchResults(
                                      notebookPath: _picking
                                          ? _noteFolder
                                          : null,
                                      query: query,
                                      identity: (
                                        mode,
                                        folderId,
                                        repo.restoreEpoch,
                                        repo.committedCatalogRevision,
                                        _currentEditorOpen,
                                      ),
                                      onSearchStarted: (matches) =>
                                          _searchMatches = matches,
                                      search: (active) =>
                                          NoteSearch(repo, media).library(
                                            query,
                                            shouldContinue: () =>
                                                active() && !_currentEditorOpen,
                                            entries: _queryVisibleNotes(
                                              fullText: true,
                                            ),
                                          ),
                                      leading: [
                                        for (final folder in folders)
                                          ListTile(
                                            leading: const Icon(
                                              LucideIcons.folder,
                                              size: 20,
                                            ),
                                            title: Text(folder.name),
                                            onTap: () => _setLocation(
                                              'all',
                                              folder: folder.id,
                                            ),
                                          ),
                                      ],
                                      onSelected: (hits, index) {
                                        final hit = hits[index];
                                        unawaited(
                                          _openNotebook(
                                            hit.noteId,
                                            hit.noteTitle,
                                            searchHit: hit,
                                            searchQuery: query,
                                          ),
                                        );
                                      },
                                    )
                                  : notes.isEmpty && folders.isEmpty
                                  ? _empty()
                                  : _catalogViewport(
                                      slivers: [
                                        if (!grid && folders.isNotEmpty)
                                          SliverPadding(
                                            padding: const EdgeInsets.fromLTRB(
                                              24,
                                              16,
                                              24,
                                              0,
                                            ),
                                            sliver: SliverList.builder(
                                              itemCount: folders.length,
                                              itemBuilder: (context, i) {
                                                final f = folders[i];
                                                final foreground =
                                                    NoteGlassSurface.foregroundOf(
                                                      context,
                                                    );
                                                final dark =
                                                    Theme.of(context)
                                                        .brightness ==
                                                    Brightness.dark;
                                                final accent =
                                                    NoteGlassSurface.accentOf(
                                                      context,
                                                    );
                                                return _folderDropTarget(
                                                  f,
                                                  (
                                                    available,
                                                    hovered,
                                                  ) => _folderActions(
                                                    f,
                                                    (
                                                      menu,
                                                      onTap,
                                                      preview,
                                                    ) => Card(
                                                      margin:
                                                          const EdgeInsets.only(
                                                            bottom: 8,
                                                          ),
                                                      color: hovered
                                                          ? accent.withValues(
                                                              alpha: .16,
                                                            )
                                                          : dark
                                                          ? const Color(
                                                              0x16ffffff,
                                                            )
                                                          : const Color(
                                                              0x40ffffff,
                                                            ),
                                                      shape: RoundedRectangleBorder(
                                                        borderRadius:
                                                            BorderRadius.circular(
                                                              12,
                                                            ),
                                                        side: BorderSide(
                                                          color: foreground
                                                              .withValues(
                                                                alpha: .08,
                                                              ),
                                                          width: 1,
                                                        ),
                                                      ),
                                                      clipBehavior:
                                                          Clip.antiAlias,
                                                      child: ListTile(
                                                        key: ValueKey(
                                                          'folder-row-${f.id}',
                                                        ),
                                                        shape: RoundedRectangleBorder(
                                                          borderRadius:
                                                              BorderRadius.circular(
                                                                12,
                                                              ),
                                                          side: BorderSide(
                                                            color: available
                                                                ? accent
                                                                : Colors
                                                                      .transparent,
                                                            width: hovered
                                                                ? 2
                                                                : 1,
                                                          ),
                                                        ),
                                                        selected:
                                                            selectedFolders
                                                                .contains(f.id),
                                                        leading: SizedBox(
                                                          height: 44,
                                                          child: Row(
                                                            mainAxisSize:
                                                                MainAxisSize
                                                                    .min,
                                                            children: [
                                                              NotePresence(
                                                                visible:
                                                                    _selectionMode,
                                                                axis: Axis
                                                                    .horizontal,
                                                                child: Checkbox(
                                                                  key: ValueKey(
                                                                    'folder-select-${f.id}',
                                                                  ),
                                                                  value: selectedFolders
                                                                      .contains(
                                                                        f.id,
                                                                      ),
                                                                  onChanged: (_) =>
                                                                      _toggleSelection(
                                                                        selectedFolders,
                                                                        f.id,
                                                                      ),
                                                                ),
                                                              ),
                                                              SizedBox(
                                                                width: 32,
                                                                child: Center(
                                                                  child: preview(
                                                                    Icon(
                                                                      LucideIcons
                                                                          .folder,
                                                                      color: _folderDisplayColor(
                                                                        context,
                                                                        f.color,
                                                                      ),
                                                                    ),
                                                                  ),
                                                                ),
                                                              ),
                                                            ],
                                                          ),
                                                        ),
                                                        title: Text(f.name),
                                                        subtitle:
                                                            query.isNotEmpty
                                                            ? Text(
                                                                folderPath(f),
                                                              )
                                                            : null,
                                                        onTap: onTap,
                                                        trailing: menu,
                                                      ),
                                                    ),
                                                  ),
                                                );
                                              },
                                            ),
                                          ),
                                        if (!grid &&
                                            folders.isNotEmpty &&
                                            notes.isNotEmpty)
                                          SliverToBoxAdapter(
                                            child: Divider(
                                              key: const ValueKey(
                                                'library-list-divider',
                                              ),
                                              indent: 24,
                                              endIndent: 24,
                                              height: 16,
                                              thickness: 1,
                                              color:
                                                  NoteGlassSurface.foregroundOf(
                                                    context,
                                                  ).withValues(alpha: .10),
                                            ),
                                          ),
                                        SliverPadding(
                                          padding: EdgeInsets.fromLTRB(
                                            wide ? 28 : 16,
                                            16,
                                            wide ? 24 : 16,
                                            104,
                                          ),
                                          sliver: grid
                                              ? _cardGrid(
                                                  folders,
                                                  notes,
                                                  textGrowth: cardTextGrowth,
                                                  compact: compact,
                                                )
                                              : SliverList.builder(
                                                  itemCount: notes.length,
                                                  itemBuilder: (c, i) =>
                                                      _noteRow(notes[i]),
                                                ),
                                        ),
                                      ],
                                    ),
                            ),
                          ),
                        ),
                      ),
                      if (_moving) _moveActions(),
                    ],
                  ),
                  if (!_moving)
                    Positioned(
                      right: iconGutter,
                      bottom: iconGutter,
                      child: NotePresence(
                        key: const ValueKey('library-create-presence'),
                        visible:
                            mode != 'trash' && (wide || _draggedItems == null),
                        child: Builder(
                          builder: (context) {
                            final accent = NoteGlassSurface.accentOf(context);
                            return NoteGlassSurface(
                              key: phone
                                  ? const ValueKey('library-create-surface')
                                  : null,
                              radius: 28,
                              borderColor: accent.withValues(alpha: .38),
                              child: FloatingActionButton(
                                tooltip: '新建笔记',
                                onPressed: busy ? null : createNote,
                                shape: const CircleBorder(),
                                backgroundColor: Colors.transparent,
                                foregroundColor:
                                    NoteGlassSurface.accentForegroundOf(
                                      context,
                                    ),
                                hoverColor: accent.withValues(alpha: .10),
                                splashColor: accent.withValues(alpha: .16),
                                elevation: 0,
                                focusElevation: 0,
                                hoverElevation: 0,
                                highlightElevation: 0,
                                child: const Icon(LucideIcons.plus, size: 26),
                              ),
                            );
                          },
                        ),
                      ),
                    ),
                  if (!wide && !_picking)
                    Positioned(
                      right: phone ? iconGutter - 6 : 24,
                      bottom: phone ? iconGutter - 6 : 24,
                      child: IgnorePointer(
                        ignoring: _draggedItems == null,
                        child: _compactTrashTarget(),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      );
      _idleLibrary = !busy && _openingRequest == null && _draggedItems == null
          ? library
          : null;
      return library;
    },
  );

  Widget _locationTransition(
    BuildContext context, {
    required Key key,
    required (String, String?) location,
    required Widget child,
  }) {
    final contents = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 48),
      child: RepaintBoundary(
        child: Align(alignment: Alignment.centerLeft, child: child),
      ),
    );
    return NoteContentTransition(
      key: key,
      duration: _locationMotion,
      curve: Curves.easeInOutSine,
      fadeThrough: true,
      // Only the current label determines layout. Outgoing labels can still
      // fade without moving the fixed header controls or becoming actionable.
      layoutBuilder: (current, previous) => Stack(
        alignment: Alignment.centerLeft,
        fit: StackFit.passthrough,
        children: [
          for (final outgoing in previous)
            Positioned.fill(
              child: IgnorePointer(
                child: ExcludeFocus(
                  child: ExcludeSemantics(
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: outgoing,
                    ),
                  ),
                ),
              ),
            ),
          ?current,
        ],
      ),
      child: KeyedSubtree(key: ValueKey(location), child: contents),
    );
  }

  Widget _libraryCount(int count) => LayoutBuilder(
    builder: (context, constraints) {
      final accent = NoteGlassSurface.accentOf(context);
      final dark = Theme.of(context).brightness == Brightness.dark;
      final phone = LibraryControls.phone(context);
      final labelSpace =
          MediaQuery.textScalerOf(context).scale(14) *
          (1.5 + .65 * count.toString().length);
      final showIcon =
          !phone ||
          constraints.maxWidth >= labelSpace + LibraryControls.iconSize + 18;
      return Container(
        height: phone ? LibraryControls.height(context) : null,
        padding: phone
            ? const EdgeInsets.symmetric(horizontal: 6)
            : const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: dark ? accent.withValues(alpha: .16) : const Color(0xd8ffffff),
          borderRadius: BorderRadius.circular(
            phone ? LibraryControls.radius : 12,
          ),
          border: Border.all(color: accent.withValues(alpha: .28)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (showIcon) ...[
              Icon(
                LucideIcons.files,
                size: phone ? LibraryControls.iconSize : 15,
                color: NoteGlassSurface.foregroundOf(context),
              ),
              SizedBox(width: phone ? 4 : 6),
            ],
            Flexible(
              child: Text(
                '$count 项',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: phone ? 14 : 12,
                  fontWeight: FontWeight.w600,
                  color: NoteGlassSurface.foregroundOf(context),
                ),
              ),
            ),
          ],
        ),
      );
    },
  );

  Widget _folderNavigation(NoteFolder folder, {int? count}) {
    final path = folderPath(folder);
    return LayoutBuilder(
      builder: (context, bounds) {
        void goUp() => _goUpFrom(folder);
        final labelWidth = MediaQuery.textScalerOf(context).scale(14) * 3 + 50;
        return Row(
          key: const ValueKey('library-folder-navigation'),
          children: [
            if (bounds.maxWidth >= labelWidth + 46)
              Tooltip(
                message: '上一级',
                excludeFromSemantics: true,
                child: TextButton.icon(
                  key: const ValueKey('library-folder-up'),
                  onPressed: goUp,
                  icon: const Icon(LucideIcons.arrowLeft, size: 16),
                  label: const Text('上一级'),
                ),
              )
            else
              IconButton(
                key: const ValueKey('library-folder-up'),
                tooltip: '上一级',
                onPressed: goUp,
                icon: const Icon(LucideIcons.arrowLeft, size: 16),
                constraints: const BoxConstraints.tightFor(
                  width: 44,
                  height: 44,
                ),
              ),
            const SizedBox(width: 4),
            Expanded(
              child: Tooltip(
                message: path,
                excludeFromSemantics: true,
                child: Text(path, maxLines: 1, overflow: TextOverflow.ellipsis),
              ),
            ),
            if (count != null) ...[
              const SizedBox(width: 12),
              _libraryCount(count),
              const SizedBox(width: 8),
            ],
          ],
        );
      },
    );
  }

  Widget _animatedStrip(
    BuildContext context, {
    required Key key,
    required bool visible,
    required Widget child,
  }) {
    final style = noteMenuAnimationStyle(context);
    return NotePresence(
      key: key,
      visible: visible,
      axis: Axis.vertical,
      alignment: Alignment.topLeft,
      duration: style.duration ?? Duration.zero,
      reverseDuration: style.reverseDuration ?? Duration.zero,
      child: child,
    );
  }

  Widget _libraryWorkspace({required bool wide, required Widget child}) =>
      LibraryGlassSurface(
        key: const ValueKey('library-workspace'),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (wide)
              Builder(
                builder: (context) {
                  final dark = Theme.of(context).brightness == Brightness.dark;
                  final foreground = NoteGlassSurface.foregroundOf(context);
                  return SizedBox(
                    key: const ValueKey('library-sidebar'),
                    width: 238,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: dark
                            ? const Color(0x280c111a)
                            : const Color(0x48ffffff),
                        border: Border(
                          right: BorderSide(
                            color: foreground.withValues(alpha: .08),
                          ),
                        ),
                      ),
                      child: SafeArea(right: false, child: _sidebar()),
                    ),
                  );
                },
              ),
            Expanded(
              child: Stack(
                key: const ValueKey('library-content-region'),
                fit: StackFit.expand,
                children: [
                  SafeArea(
                    left: !wide,
                    child: KeyedSubtree(
                      key: const ValueKey('library-content'),
                      child: NoteContentTransition(
                        fadeThrough: true,
                        child: _syncOpen
                            ? LibraryDrawerSwipe(
                                enabled: !wide,
                                canOpen: () => !busy,
                                onOpen: () =>
                                    _scaffold.currentState?.openDrawer(),
                                child: NoteSyncPanel(
                                  controller: NoteSyncScope.maybeOf(context)!,
                                  repository: repo,
                                  onBack: _closeSync,
                                ),
                              )
                            : child,
                      ),
                    ),
                  ),
                  if (_openingRequest != null)
                    const Positioned.fill(
                      child: AbsorbPointer(child: SizedBox.expand()),
                    ),
                  Positioned.fill(
                    key: const ValueKey('library-opening-overlay'),
                    child: NoteBusyOverlay(
                      visible: busy || _showOpeningIndicator,
                      label: busy ? null : _openingIndicatorLabel,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      );

  Widget _sortButton() => NoteMenuButton<LibrarySort>(
    tooltip: '排序',
    isChoice: true,
    currentValue: mode == 'trash' ? _trashSort : sort,
    onSelected: (s) => setState(() {
      if (mode == 'trash') {
        _trashSort = s;
      } else {
        sort = s;
      }
    }),
    icon: const Icon(LucideIcons.listFilter),
    itemBuilder: (_) => [
      for (final s in [
        if (mode == 'trash') LibrarySort.deleted,
        ...LibrarySort.values.where((s) => s != LibrarySort.deleted),
      ])
        PopupMenuItem(
          value: s,
          child: Text(switch (s) {
            LibrarySort.title => '名称',
            LibrarySort.created => '创建时间',
            LibrarySort.updated => '最近修改',
            LibrarySort.recent => '最近打开',
            LibrarySort.deleted => '最近删除',
          }),
        ),
    ],
  );

  Widget _searchButton() => Builder(
    builder: (context) {
      final active = _searchVisible || query.isNotEmpty;
      final accent = NoteGlassSurface.accentOf(context);
      return IconButton(
        tooltip: '搜索',
        style: active
            ? IconButton.styleFrom(
                foregroundColor: NoteGlassSurface.accentForegroundOf(context),
                backgroundColor: accent.withValues(alpha: .15),
              )
            : null,
        onPressed: () => setState(() => _searchVisible = !_searchVisible),
        icon: const Icon(LucideIcons.search),
      );
    },
  );

  Widget _viewButton() => IconButton(
    tooltip: grid ? '列表视图' : '网格视图',
    onPressed: () => setState(() => grid = !grid),
    icon: Icon(grid ? LucideIcons.list : LucideIcons.layoutGrid),
  );

  Widget _actionGroup({
    Key? key,
    Key? surfaceKey,
    bool single = false,
    required Widget child,
    EdgeInsets padding = const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
  }) {
    final foreground = NoteGlassSurface.foregroundOf(context);
    final accent = NoteGlassSurface.accentOf(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final phone = LibraryControls.phone(context);
    final decoration = BoxDecoration(
      color: Color.lerp(
        foreground.withValues(alpha: dark ? .07 : .05),
        accent.withValues(alpha: dark ? .14 : .08),
        .35,
      ),
      borderRadius: BorderRadius.circular(phone ? LibraryControls.radius : 22),
      border: Border.all(
        color: Color.lerp(
          foreground.withValues(alpha: .08),
          accent.withValues(alpha: .22),
          .35,
        )!,
      ),
    );
    final controls = TextButtonTheme(
      data: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: foreground,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(phone ? 11 : 16),
          ),
          visualDensity: phone ? LibraryControls.density : null,
          tapTargetSize: phone ? MaterialTapTargetSize.padded : null,
          minimumSize: phone ? const Size(48, 30) : null,
          padding: phone
              ? const EdgeInsets.symmetric(horizontal: 4)
              : const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        ),
      ),
      child: child,
    );
    if (!phone) {
      return Container(
        key: key,
        padding: padding,
        decoration: decoration,
        child: controls,
      );
    }
    final inset = LibraryControls.inset(context);
    final group = Stack(
      key: key,
      children: [
        Positioned.fill(
          top: inset,
          bottom: inset,
          left: single ? inset : 0,
          right: single ? inset : 0,
          child: DecoratedBox(key: surfaceKey, decoration: decoration),
        ),
        Padding(
          padding: EdgeInsets.symmetric(
            horizontal: single ? 0 : padding.horizontal / 2,
          ),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: LibraryControls.height(context),
            ),
            child: Center(
              widthFactor: 1,
              heightFactor: 1,
              child: IconButtonTheme(
                data: IconButtonThemeData(style: LibraryControls.iconButton),
                child: controls,
              ),
            ),
          ),
        ),
      ],
    );
    // The import button is its entire group. Lift its outline with the icon.
    if (!single || _picking) return group;
    return NoteCardMenuAnchor(
      matchSourceEdge: true,
      child: NoteCardMenuContent(background: Colors.transparent, child: group),
    );
  }

  Widget _selectActionButton(BuildContext context) {
    final foreground = NoteGlassSurface.foregroundOf(context);
    final accent = NoteGlassSurface.accentOf(context);
    return TextButton(
      key: const ValueKey('library-select'),
      style: TextButton.styleFrom(
        foregroundColor: _selectionMode
            ? NoteGlassSurface.accentForegroundOf(context)
            : foreground,
        backgroundColor: _selectionMode
            ? accent.withValues(alpha: .14)
            : Colors.transparent,
      ),
      onPressed: busy ? null : _toggleSelectionMode,
      child: Text(
        _selectionMode ? '完成' : '选择',
        style: TextStyle(
          fontWeight: _selectionMode ? FontWeight.w600 : FontWeight.w500,
        ),
      ),
    );
  }

  Widget _sidebar() => Material(
    color: Colors.transparent,
    child: CustomScrollView(
      slivers: [
        SliverList.list(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 16, 20, 22),
              child: Row(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(14),
                    child: Image.asset(
                      'assets/branding/app-icon.png',
                      key: const ValueKey('app-brand-icon'),
                      width: 40,
                      height: 40,
                      filterQuality: FilterQuality.high,
                      excludeFromSemantics: true,
                    ),
                  ),
                  const SizedBox(width: 12),
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerLeft,
                          child: Text(
                            '冬冉Note',
                            style: TextStyle(
                              fontSize: 22,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            for (final item in <(String, String, IconData)>[
              ('all', '主文件夹', LucideIcons.house),
              if (!_moving) ('recent', '最近打开', LucideIcons.history),
              if (!_moving) ('favorite', '收藏', LucideIcons.star),
              if (!_picking) ('trash', '回收站', LucideIcons.trash2),
            ])
              Padding(
                padding: _sidebarItemInsets,
                child: _sidebarNavItem(item),
              ),
            if (!_picking)
              Padding(
                padding: _sidebarItemInsets,
                child: _sidebarTile(
                  selected: false,
                  icon: const Icon(LucideIcons.bookCopy, size: 21),
                  title: '模板与素材',
                  onTap: () {
                    if (busy || _currentEditorOpen) return;
                    _scaffold.currentState?.closeDrawer();
                    unawaited(_useReusableContent(NotebookKind.template));
                  },
                ),
              ),
            if (!_picking)
              Builder(
                builder: (context) {
                  final sync = NoteSyncScope.maybeOf(context);
                  if (sync == null || !sync.supported) {
                    return const SizedBox.shrink();
                  }
                  return Padding(
                    padding: _sidebarItemInsets,
                    child: _sidebarTile(
                      key: const ValueKey('library-sync'),
                      selected: _syncOpen,
                      icon: const Icon(LucideIcons.refreshCw, size: 21),
                      title: '同步',
                      onTap: _openSync,
                    ),
                  );
                },
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 24, 16, 4),
              child: Builder(
                builder: (context) {
                  final accent = NoteGlassSurface.accentOf(context);
                  return Row(
                    children: [
                      Container(
                        width: 3,
                        height: 13,
                        margin: const EdgeInsets.only(right: 8),
                        decoration: BoxDecoration(
                          color: accent,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                      Expanded(
                        child: Text(
                          '我的文件夹',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            letterSpacing: 0.4,
                            color: NoteGlassSurface.secondaryForegroundOf(
                              context,
                            ),
                          ),
                        ),
                      ),
                      if (!_picking)
                        IconButton(
                          tooltip: '新建文件夹',
                          style: IconButton.styleFrom(
                            foregroundColor:
                                NoteGlassSurface.accentForegroundOf(context),
                          ),
                          onPressed: createFolder,
                          icon: const Icon(LucideIcons.folderPlus, size: 19),
                        ),
                    ],
                  );
                },
              ),
            ),
            for (final f in repo.queryFolders().where(_allowedFolder))
              Padding(
                padding: _sidebarItemInsets,
                child: _folderDropTarget(
                  f,
                  (available, hovered) => _sidebarTile(
                    key: ValueKey('sidebar-folder-${f.id}'),
                    side: BorderSide(
                      color: available
                          ? const Color(0xff3b82f6)
                          : Colors.transparent,
                      width: hovered ? 2 : 1,
                    ),
                    hovered: hovered,
                    icon: Icon(
                      LucideIcons.folder,
                      size: 21,
                      color: _folderDisplayColor(context, f.color),
                    ),
                    title: f.name,
                    selected: !_syncOpen && folderId == f.id,
                    onTap: () => navigate('all', folder: f.id),
                  ),
                ),
              ),
          ],
        ),
        if (!_picking)
          SliverFillRemaining(
            hasScrollBody: false,
            child: Align(
              alignment: Alignment.bottomCenter,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Divider(indent: 8, endIndent: 8),
                    _sidebarTile(
                      key: const ValueKey('sidebar-settings'),
                      selected: false,
                      icon: const Icon(LucideIcons.settings, size: 21),
                      title: '设置',
                      onTap: _openSettings,
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    ),
  );
  Widget _empty() {
    if (_moving) return const SizedBox.shrink();
    final foreground = NoteGlassSurface.foregroundOf(context);
    final secondary = NoteGlassSurface.secondaryForegroundOf(context);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              mode == 'trash' ? LucideIcons.trash2 : LucideIcons.bookOpen,
              size: 64,
              color: secondary.withValues(alpha: .55),
            ),
            const SizedBox(height: 18),
            Text(
              query.isNotEmpty
                  ? '这次没找到'
                  : mode == 'trash'
                  ? folderId == null
                        ? '回收站是空的'
                        : '文件夹是空的'
                  : mode == 'favorite'
                  ? '还没有收藏'
                  : mode == 'recent'
                  ? '还没翻过笔记'
                  : folderId != null
                  ? '这里还空着'
                  : '从这一页开始',
              style: Theme.of(context).textTheme.titleLarge
                  ?.copyWith(color: foreground, fontWeight: FontWeight.w600),
            ),
            if (query.isNotEmpty || mode == 'favorite' || mode == 'recent') ...[
              const SizedBox(height: 10),
              Text(
                query.isNotEmpty
                    ? '换个词试试。'
                    : mode == 'favorite'
                    ? '点星标，留住常看。'
                    : '打开一本，接着写。',
                textAlign: TextAlign.center,
                style: TextStyle(color: secondary),
              ),
            ],
            if (query.isEmpty && mode != 'trash') ...[
              const SizedBox(height: 24),
              FilledButton.icon(
                onPressed: createNote,
                style: LibraryControls.phone(context)
                    ? FilledButton.styleFrom(
                        iconSize: LibraryControls.iconSize,
                        minimumSize: Size(44, LibraryControls.height(context)),
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        tapTargetSize: MaterialTapTargetSize.padded,
                      )
                    : null,
                icon: const Icon(LucideIcons.plus),
                label: Text(
                  (_importUnderlay?.emptyLibrary ?? _emptyNotebookLibrary)
                      ? '开始写'
                      : '新建笔记',
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _noteActions(
    NotebookCatalogEntry n,
    Widget Function(Widget menu, VoidCallback tap) builder, {
    bool onPreview = false,
  }) => _picking
      ? builder(const SizedBox.shrink(), () => _openNotebook(n.id, n.title))
      : _LibraryItemActions(
          label: '笔记操作',
          onPreview: onPreview,
          canHold: !busy,
          onSelected: (a) => noteAction(a, n),
          onTap: () {
            if (_selectionMode) {
              _toggleSelection(selected, n.id);
            } else {
              _openNotebook(n.id, n.title);
            }
          },
          builder: builder,
          entries: [
            if (mode == 'trash') ...[
              PopupMenuItem(
                value: 'restore',
                child: noteMenuRow(context, LucideIcons.rotateCcw, '恢复'),
              ),
              PopupMenuItem(
                value: 'purge',
                textStyle: noteDestructiveTextStyle,
                child: noteMenuRow(
                  context,
                  LucideIcons.trash2,
                  '删除',
                  destructive: true,
                ),
              ),
            ],
            if (mode != 'trash') ...[
              if (NoteWindows.of(context) != null)
                PopupMenuItem(
                  value: 'newWindow',
                  child: noteMenuRow(
                    context,
                    LucideIcons.externalLink,
                    '在新窗口打开',
                  ),
                ),
              PopupMenuItem(
                value: 'rename',
                child: noteMenuRow(context, LucideIcons.penLine, '重命名'),
              ),
              PopupMenuItem(
                value: 'copy',
                child: noteMenuRow(context, LucideIcons.copyPlus, '复制'),
              ),
              PopupMenuItem(
                value: 'move',
                child: noteMenuRow(context, LucideIcons.folderInput, '移动'),
              ),
              PopupMenuItem(
                value: 'favorite',
                child: noteMenuRow(
                  context,
                  LucideIcons.star,
                  n.favorite ? '取消收藏' : '收藏',
                ),
              ),
              PopupMenuItem(
                value: 'pin',
                child: noteMenuRow(
                  context,
                  LucideIcons.pin,
                  n.pinned ? '取消置顶' : '置顶',
                ),
              ),
              PopupMenuItem(
                value: 'exportDocument',
                child: noteMenuRow(context, LucideIcons.share2, '导出 PDF / 图片'),
              ),
              PopupMenuItem(
                value: 'export',
                child: noteMenuRow(context, LucideIcons.download, '导出可编辑笔记'),
              ),
              if (repo.supportsAutomaticSnapshots)
                PopupMenuItem(
                  value: 'snapshots',
                  child: noteMenuRow(context, LucideIcons.history, '快照'),
                ),
              PopupMenuItem(
                value: 'delete',
                textStyle: noteDestructiveTextStyle,
                child: noteMenuRow(
                  context,
                  LucideIcons.trash2,
                  '删除',
                  destructive: true,
                ),
              ),
            ],
          ],
        );
  Widget _noteRow(NotebookCatalogEntry n) => _draggableNote(n, (
    previewKey,
    paintReady,
  ) {
    final foreground = NoteGlassSurface.foregroundOf(context);
    final secondary = NoteGlassSurface.secondaryForegroundOf(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    return _noteActions(
      n,
      (menu, onTap) => Card(
        key: ValueKey('note-row-${n.id}'),
        color: dark ? const Color(0x16ffffff) : const Color(0x40ffffff),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: foreground.withValues(alpha: .08)),
        ),
        margin: const EdgeInsets.only(bottom: 8),
        child: ListTile(
          leading: SizedBox(
            height: 44,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                NotePresence(
                  visible: _selectionMode,
                  axis: Axis.horizontal,
                  child: Checkbox(
                    key: ValueKey('note-select-${n.id}'),
                    value: selected.contains(n.id),
                    onChanged: (v) => setState(
                      () => v! ? selected.add(n.id) : selected.remove(n.id),
                    ),
                  ),
                ),
                SizedBox(
                  width: 32,
                  child: Center(
                    child: LibraryDragPreviewBoundary(
                      key: previewKey,
                      onPaintReady: paintReady,
                      child: Icon(
                        LucideIcons.fileText,
                        color: foreground.withValues(alpha: .82),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          title: Text(n.title, style: TextStyle(color: foreground)),
          subtitle: Text(_noteSubtitle(n), style: TextStyle(color: secondary)),
          trailing: menu,
          onTap: onTap,
        ),
      ),
    );
  }, iconOnly: true);

  Widget _folderActions(
    NoteFolder folder,
    Widget Function(
      Widget menu,
      VoidCallback tap,
      Widget Function(Widget) preview,
    )
    builder, {
    bool onPreview = false,
  }) => _picking
      ? builder(
          const SizedBox.shrink(),
          () => _openFolder(folder),
          (icon) => icon,
        )
      : LibraryNoteDragSource(
          liftAbovePointer: MediaQuery.sizeOf(context).shortestSide < 600,
          key: ValueKey('folder-drag-source-${folder.id}'),
          count: _selectionMode ? selected.length + selectedFolders.length : 1,
          id: 'folder:${folder.id}',
          enabled:
              !busy &&
              mode != 'trash' &&
              (!_selectionMode || selectedFolders.contains(folder.id)),
          coordinator: _noteDrags,
          localOnly: true,
          aspectRatio: 1,
          iconOnly: true,
          revision: folder,
          builder: (key, ready) => _LibraryItemActions(
            label: '文件夹操作',
            onPreview: onPreview,
            canHold: !busy,
            onSelected: (action) => folderAction(action, folder),
            onTap: () {
              if (_selectionMode) {
                _toggleSelection(selectedFolders, folder.id);
              } else {
                _openFolder(folder);
              }
            },
            builder: (menu, tap) => builder(
              menu,
              tap,
              (icon) => LibraryDragPreviewBoundary(
                key: key,
                onPaintReady: ready,
                child: icon,
              ),
            ),
            entries: [
              if (mode == 'trash') ...[
                PopupMenuItem(
                  value: 'restore',
                  child: noteMenuRow(
                    context,
                    LucideIcons.rotateCcw,
                    '恢复文件夹及内容',
                  ),
                ),
                PopupMenuItem(
                  value: 'purge',
                  textStyle: noteDestructiveTextStyle,
                  child: noteMenuRow(
                    context,
                    LucideIcons.trash2,
                    '删除',
                    destructive: true,
                  ),
                ),
              ],
              if (mode != 'trash') ...[
                PopupMenuItem(
                  value: 'rename',
                  child: noteMenuRow(context, LucideIcons.penLine, '重命名'),
                ),
                PopupMenuItem(
                  value: 'move',
                  child: noteMenuRow(context, LucideIcons.folderInput, '移动'),
                ),
                PopupMenuItem(
                  value: 'delete',
                  textStyle: noteDestructiveTextStyle,
                  child: noteMenuRow(
                    context,
                    LucideIcons.trash2,
                    '删除',
                    destructive: true,
                  ),
                ),
              ],
            ],
          ),
        );

  Widget _sidebarTile({
    Key? key,
    required Widget icon,
    required String title,
    required bool selected,
    required VoidCallback onTap,
    bool hovered = false,
    BorderSide side = const BorderSide(color: Colors.transparent),
  }) {
    const corners = BorderRadius.all(Radius.circular(12));
    final foreground = NoteGlassSurface.foregroundOf(context);
    final accent = NoteGlassSurface.accentOf(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Material(
      type: MaterialType.transparency,
      borderRadius: corners,
      clipBehavior: Clip.antiAlias,
      child: ListTile(
        key: key,
        shape: RoundedRectangleBorder(borderRadius: corners, side: side),
        tileColor: hovered ? const Color(0x333b82f6) : null,
        selectedTileColor: hovered
            ? const Color(0x333b82f6)
            : accent.withValues(alpha: dark ? .20 : .13),
        selectedColor: NoteGlassSurface.accentForegroundOf(context),
        textColor: foreground,
        iconColor: foreground.withValues(alpha: .78),
        selected: selected,
        leading: icon,
        title: Text(
          title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
          ),
        ),
        onTap: onTap,
      ),
    );
  }

  Widget _sidebarNavItem((String, String, IconData) item) {
    final trash = item.$1 == 'trash';
    final favorite = item.$1 == 'favorite';
    if (item.$1 != 'all' && !trash && !favorite) {
      return _sidebarTile(
        selected: !_syncOpen && mode == item.$1 && folderId == null,
        icon: Icon(item.$3, size: 21),
        title: item.$2,
        onTap: () => navigate(item.$1),
      );
    }
    return _folderDropTarget(
      null,
      (available, hovered) => Container(
        key: ValueKey(
          'sidebar-${trash
              ? 'trash'
              : favorite
              ? 'favorite'
              : 'root'}-drop-outline',
        ),
        foregroundDecoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: available ? const Color(0xff3b82f6) : Colors.transparent,
            width: hovered ? 2 : 1,
          ),
        ),
        child: _sidebarTile(
          key: ValueKey(
            trash
                ? 'sidebar-trash'
                : favorite
                ? 'sidebar-favorite'
                : 'sidebar-root-folder',
          ),
          hovered: hovered,
          selected: !_syncOpen && mode == item.$1 && folderId == null,
          icon: Icon(item.$3, size: 21),
          title: item.$2,
          onTap: () => navigate(item.$1),
        ),
      ),
      trash: trash,
      favorite: favorite,
    );
  }

  // Freeze membership at pickup. A folder and its descendants are moved
  // together by the same repository transaction as the Move command.
  _LibraryDrag _dragItems(String id) {
    final active = _draggedItems;
    if (active != null && active.source == id) return active;
    final folder = id.startsWith('folder:');
    final notes = _selectionMode ? {...selected} : (folder ? <String>{} : {id});
    final folders = _selectionMode
        ? {...selectedFolders}
        : (folder ? {id.substring('folder:'.length)} : <String>{});
    return (
      source: id,
      notes: notes,
      folders: folders,
      parents: {
        for (final note in notes) repo.catalogEntry(note)?.folderId,
        for (final folder in folders) repo.folder(folder)?.parentId,
      },
    );
  }

  bool _canDropItems(String id, NoteFolder? target) {
    if (busy || mode == 'trash' || _currentEditorOpen) return false;
    final items = _dragItems(id);
    if (items.parents.isEmpty ||
        items.parents.length == 1 && items.parents.single == target?.id) {
      return false;
    }
    // Follow only the target path when painting each visible drop zone.
    // The repository validates the full batch again before committing.
    final seen = <String>{};
    for (var key = target?.id; key != null;) {
      if (!seen.add(key) || items.folders.contains(key)) return false;
      final folder = repo.folder(key);
      if (folder == null || folder.deletedAt != null) return false;
      key = folder.parentId;
    }
    return true;
  }

  void _dropItems(String id, NoteFolder? target) {
    if (!_canDropItems(id, target)) return;
    final items = _dragItems(id);
    _runBatch(
      () => _withEditors(
        items.notes,
        () => repo.moveLibraryItems(
          noteIds: items.notes,
          folderIds: items.folders,
          targetFolderId: target?.id,
        ),
      ),
    );
  }

  Widget _folderDropTarget(
    NoteFolder? folder,
    Widget Function(bool, bool) builder, {
    bool trash = false,
    bool favorite = false,
  }) {
    if (_picking) return builder(false, false);
    bool accepts(String id) {
      if (!trash && !favorite) return _canDropItems(id, folder);
      final items = _draggedItems;
      return !busy &&
          mode != 'trash' &&
          !_currentEditorOpen &&
          items != null &&
          items.source == id &&
          (!favorite || (items.folders.isEmpty && items.notes.isNotEmpty)) &&
          items.parents.isNotEmpty;
    }

    void drop(String id) {
      if (!accepts(id)) return;
      if (favorite) {
        final notes = _draggedItems!.notes;
        unawaited(
          _runBatch(
            () => _withEditors(notes, () => repo.setFavorites(notes, true)),
          ),
        );
        return;
      }
      if (!trash) {
        _dropItems(id, folder);
        return;
      }
      final items = _draggedItems!;
      unawaited(
        _runBatch(
          () => _withEditors(
            items.notes,
            () => repo.trashLibraryItems(
              noteIds: items.notes,
              folderIds: items.folders,
            ),
            folders: items.folders,
          ),
        ),
      );
    }

    return LibraryNativeDropTarget(
      coordinator: _noteDrags,
      canDrop: accepts,
      onDrop: drop,
      builder: (token) => DragTarget<String>(
        onWillAcceptWithDetails: (details) {
          if (!accepts(details.data)) return false;
          HapticFeedback.selectionClick();
          return true;
        },
        onAcceptWithDetails: (details) => drop(details.data),
        builder: (context, candidates, rejected) => builder(
          _draggedItems != null && accepts(_draggedItems!.source),
          candidates.isNotEmpty || identical(_nativeHover, token),
        ),
      ),
    );
  }

  Widget _compactTrashTarget() => _folderDropTarget(
    null,
    (available, hovered) => SizedBox.square(
      dimension: 56,
      child: NotePresence(
        visible: available,
        child: Builder(
          builder: (context) => Center(
            child: SizedBox.square(
              dimension: LibraryControls.phone(context)
                  ? LibraryControls.height(context)
                  : 56,
              child: Semantics(
                label: '移入回收站',
                child: NoteGlassSurface(
                  key: const ValueKey('library-drop-trash'),
                  radius: 28,
                  borderColor: hovered
                      ? noteDestructiveColorFor(context)
                      : NoteGlassSurface.accentOf(context),
                  child: ColoredBox(
                    color: hovered
                        ? noteDestructiveColorFor(context)
                              .withValues(alpha: .18)
                        : Colors.transparent,
                    child: Icon(
                      LucideIcons.trash2,
                      size: LibraryControls.phone(context)
                          ? LibraryControls.iconSize
                          : 26,
                      color: noteDestructiveColorFor(context),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
    trash: true,
  );

  Widget _cardGrid(
    List<NoteFolder> folders,
    List<NotebookCatalogEntry> notes, {
    required double textGrowth,
    required bool compact,
  }) => SliverLayoutBuilder(
    builder: (context, constraints) {
      const gap = 10.0;
      final available = constraints.crossAxisExtent;
      // Decide from the available width, not the font scale or item count.
      // A larger font grows the footer; it must not collapse the whole row.
      final fit = math.max(
        1,
        ((available + gap) / (_gridCardWidth + gap)).floor(),
      );
      final columns = compact ? math.min(2, fit) : fit;
      final gaps = (columns - 1) * gap;
      final width = compact
          ? (available - gaps) / columns
          : math.min(_gridCardWidth, available);
      final extra = width - _gridCardWidth;
      final spare = math.max(0.0, available - columns * width - gaps);
      return SliverPadding(
        padding: EdgeInsetsDirectional.only(end: spare),
        sliver: SliverGrid.builder(
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columns,
            mainAxisExtent:
                _gridCardHeight +
                math.max(0.0, extra) * 1.30 +
                textGrowth * 1.4,
            crossAxisSpacing: gap,
            mainAxisSpacing: gap,
          ),
          itemCount: folders.length + notes.length,
          itemBuilder: (context, index) => index < folders.length
              ? _folderCard(folders[index])
              : _noteCard(notes[index - folders.length], compact: compact),
        ),
      );
    },
  );

  Widget _folderCard(NoteFolder folder) => _folderDropTarget(
    folder,
    (available, hovered) => _folderActions(
      folder,
      (_, tap, preview) => Builder(
        builder: (context) {
          final folderColor = _folderDisplayColor(context, folder.color);
          return _libraryCard(
            key: ValueKey('folder-card-${folder.id}'),
            dropAvailable: available,
            dropHighlighted: hovered,
            chosen: selectedFolders.contains(folder.id),
            title: folder.name,
            subtitle: query.isNotEmpty
                ? folderPath(folder)
                : folder.createdAt == null
                ? '文件夹'
                : dateLabel(folder.createdAt!),
            preview: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
              child: Center(
                child: FittedBox(
                  fit: BoxFit.contain,
                  child: preview(
                    Icon(
                      LucideIcons.folder,
                      size: _folderPreviewIconSize,
                      color: folderColor.withValues(alpha: .86),
                    ),
                  ),
                ),
              ),
            ),
            checkbox: Checkbox(
              key: ValueKey('folder-select-${folder.id}'),
              value: selectedFolders.contains(folder.id),
              onChanged: (_) => _toggleSelection(selectedFolders, folder.id),
            ),
            onTap: tap,
          );
        },
      ),
      onPreview: true,
    ),
  );

  Widget _draggableNote(
    NotebookCatalogEntry n,
    Widget Function(GlobalKey?, VoidCallback?) builder, {
    bool iconOnly = false,
    Object? cover,
    double? aspectRatio,
  }) => _picking
      ? builder(null, null)
      : LibraryNoteDragSource(
          liftAbovePointer: MediaQuery.sizeOf(context).shortestSide < 600,
          key: ValueKey('note-drag-source-${n.id}'),
          id: n.id,
          revision: cover ?? n,
          count: _selectionMode ? selected.length + selectedFolders.length : 1,
          prepareFiles:
              !busy &&
                  mode != 'trash' &&
                  _selectionMode &&
                  selected.contains(n.id) &&
                  selectedFolders.isEmpty
              ? () {
                  final entries = [
                    for (final id in selected) repo.catalogEntry(id),
                  ];
                  if (entries.any((entry) => entry == null)) return const [];
                  return [
                    for (final entry in entries.cast<NotebookCatalogEntry>())
                      DragFileOffer(
                        '${entry.title}.dlnote',
                        'application/vnd.lightweightnotes.document',
                        entry,
                        repo.bindNotebookDragExport(entry.id),
                      ),
                  ];
                }
              : null,
          file: busy || mode == 'trash' || _selectionMode
              ? null
              : DragFileOffer(
                  '${n.title}.dlnote',
                  'application/vnd.lightweightnotes.document',
                  n,
                  repo.bindNotebookDragExport(n.id),
                  prefetch: (shouldContinue) => repo.prepareNoteDragArchive(
                    n,
                    shouldContinue: shouldContinue,
                  ),
                ),
          enabled:
              !busy &&
              mode != 'trash' &&
              (!_selectionMode || selected.contains(n.id)) &&
              (_selectionMode || iconOnly || cover != null),
          localOnly: _selectionMode,
          coordinator: _noteDrags,
          aspectRatio: aspectRatio ?? 1,
          iconOnly: iconOnly,
          builder: builder,
        );

  Widget _noteCard(
    NotebookCatalogEntry n, {
    required bool compact,
  }) => _CatalogCover(
    key: ValueKey('catalog-cover-${n.id}'),
    repository: repo,
    entry: n,
    builder: (preview, retry, error, loadedAsync, persist, rebuildRaster) =>
        _draggableNote(
          n,
          (previewKey, paintReady) => _noteActions(
            n,
            (_, tap) => Builder(
              builder: (context) {
                final foreground = NoteGlassSurface.foregroundOf(context);
                final accent = NoteGlassSurface.accentOf(context);
                final dark = Theme.of(context).brightness == Brightness.dark;
                return _libraryCard(
                  key: ValueKey('note-card-${n.id}'),
                  chosen: selected.contains(n.id),
                  title: n.title,
                  subtitle: _noteSubtitle(n),
                  preview: Padding(
                    key: ValueKey('note-cover-frame-${n.id}'),
                    padding: _gridCoverInsets,
                    child: Center(
                      child: ConstrainedBox(
                        constraints: compact
                            ? const BoxConstraints()
                            : const BoxConstraints(
                                maxWidth: 112,
                                maxHeight: _gridCoverHeight,
                              ),
                        child: AspectRatio(
                          aspectRatio: preview?.aspectRatio ?? 1,
                          child: preview == null
                              ? Center(
                                  child: error == null
                                      ? const SizedBox.expand()
                                      : LibraryDragBlocker(
                                          child: IconButton(
                                            tooltip: '封面加载失败，点击重试：$error',
                                            onPressed: retry,
                                            icon: const Icon(
                                              LucideIcons.imageOff,
                                            ),
                                          ),
                                        ),
                                )
                              : DecoratedBox(
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(5),
                                    border: Border.all(
                                      color: foreground.withValues(alpha: .14),
                                      width: 0.75,
                                    ),
                                    boxShadow: [
                                      BoxShadow(
                                        color: Colors.black.withValues(
                                          alpha: dark ? .28 : .08,
                                        ),
                                        blurRadius: 8,
                                        offset: const Offset(0, 2),
                                      ),
                                    ],
                                  ),
                                  child: ClipRRect(
                                    borderRadius: BorderRadius.circular(5),
                                    child: preview.raster != null
                                        ? _ThumbnailPng(
                                            pageId: n.pageIds.first,
                                            pixels: preview.raster!.png,
                                            placeholder: _coverPlaceholder,
                                            previewKey: previewKey,
                                            onPaintReady: paintReady,
                                            onDecodeFailure: rebuildRaster,
                                          )
                                        : PageThumbnail(
                                            page: preview.page!,
                                            media: media,
                                            libraryCover: true,
                                            animateVector: loadedAsync,
                                            previewKey: previewKey,
                                            onPaintReady: paintReady,
                                            persist: persist,
                                          ),
                                  ),
                                ),
                        ),
                      ),
                    ),
                  ),
                  checkbox: Checkbox(
                    key: ValueKey('note-select-${n.id}'),
                    value: selected.contains(n.id),
                    onChanged: (v) => setState(
                      () => v! ? selected.add(n.id) : selected.remove(n.id),
                    ),
                  ),
                  badge: n.favorite || n.pinned
                      ? Container(
                          padding: const EdgeInsets.all(4),
                          decoration: BoxDecoration(
                            color: dark
                                ? const Color(0xcc1e222a)
                                : const Color(0xf0ffffff),
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: foreground.withValues(alpha: .12),
                              width: 0.75,
                            ),
                          ),
                          child: Icon(
                            n.pinned ? LucideIcons.pin : LucideIcons.star,
                            size: 13,
                            color: n.pinned ? accent : const Color(0xffe8a15a),
                          ),
                        )
                      : null,
                  onTap: tap,
                );
              },
            ),
            onPreview: true,
          ),
          cover: preview?.revision,
          aspectRatio: preview?.aspectRatio,
        ),
  );

  Widget _libraryCard({
    required Key key,
    required String title,
    String? subtitle,
    required Widget preview,
    required Checkbox checkbox,
    Widget? badge,
    bool dropHighlighted = false,
    bool dropAvailable = false,
    bool chosen = false,
    required VoidCallback onTap,
  }) {
    final foreground = NoteGlassSurface.foregroundOf(context);
    final secondary = NoteGlassSurface.secondaryForegroundOf(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final cardBackground = dropHighlighted || chosen
        ? (dark ? const Color(0x2effffff) : const Color(0x70ffffff))
        : (dark ? const Color(0x16ffffff) : const Color(0x40ffffff));
    final labels = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: foreground,
          ),
        ),
        if (subtitle != null) ...[
          const SizedBox(height: 4),
          Text(
            subtitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11,
              letterSpacing: -0.2,
              color: secondary,
            ),
          ),
        ],
      ],
    );
    return Card(
      key: key,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(
          color: dropHighlighted || dropAvailable
              ? const Color(0xff3b82f6)
              : chosen
              ? NoteGlassSurface.accentOf(context)
              : foreground.withValues(alpha: dark ? .10 : .08),
          width: dropHighlighted || chosen ? 2 : 1,
        ),
      ),
      color: cardBackground,
      clipBehavior: Clip.antiAlias,
      child: NoteCardMenuContent(
        background: cardBackground,
        child: InkWell(
          onTap: onTap,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      preview,
                      Positioned(
                        left: _gridActionEdge,
                        top: _gridActionEdge,
                        child: NotePresence(
                          visible: _selectionMode,
                          child: NoteSelectionCheckboxFace(
                            outline: dark
                                ? const Color(0xddffffff)
                                : const Color(0x99171b23),
                            visualOffset: _gridCheckboxVisualOffset,
                            child: checkbox,
                          ),
                        ),
                      ),
                      Positioned(
                        right: 12,
                        bottom: 8,
                        child: NotePresence(
                          visible: badge != null,
                          child: badge ?? const SizedBox.shrink(),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  16,
                  0,
                  14,
                  _gridCardVerticalInset,
                ),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    minHeight: _gridFooterHeight,
                  ),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Tooltip(
                      message: subtitle == null ? title : '$title\n$subtitle',
                      triggerMode: TooltipTriggerMode.manual,
                      excludeFromSemantics: true,
                      child: labels,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _LibraryEditorRoute extends MaterialPageRoute<void> {
  _LibraryEditorRoute({
    required super.builder,
    required this.onEntranceSettled,
    this.openingMedia,
  });

  final VoidCallback onEntranceSettled;
  final MediaService? openingMedia;

  @override
  void dispose() {
    openingMedia?.dispose();
    super.dispose();
  }

  @override
  TickerFuture didPush() {
    final entrance = super.didPush();
    // ModalRoute.animation can temporarily report completed during offstage
    // layout. The push ticker follows the actual entrance instead.
    entrance.whenCompleteOrCancel(() {
      if (controller?.isCompleted == true) {
        onEntranceSettled();
      } else {
        // A quick return during the entrance still counts as one opening.
        unawaited(completed.then<void>((_) => onEntranceSettled()));
      }
    });
    return entrance;
  }
}

/// The same menu in list and grid. List rows reveal their action button on
/// hover or focus; a stationary touch hold opens either menu on release.
class _LibraryItemActions extends StatefulWidget {
  const _LibraryItemActions({
    required this.label,
    required this.onPreview,
    required this.canHold,
    required this.entries,
    required this.builder,
    required this.onTap,
    required this.onSelected,
  });

  final String label;
  final bool onPreview, canHold;
  final List<PopupMenuEntry<String>> entries;
  final Widget Function(Widget menu, VoidCallback tap) builder;
  final VoidCallback onTap;
  final ValueChanged<String> onSelected;

  @override
  State<_LibraryItemActions> createState() => _LibraryItemActionsState();
}

class _LibraryItemActionsState extends State<_LibraryItemActions> {
  final _cardAnchor = GlobalKey<NoteCardMenuAnchorState>();
  final _itemTarget = GlobalKey();
  late final VoidCallback _removeBrowserMenu;
  int? _secondaryPointer;
  int? _pointer;
  Offset _down = Offset.zero;
  Timer? _hold;
  bool _held = false, _suppressTap = false, _swiping = false;
  Timer? _liftDeadline;
  bool _canSwipe = false;
  bool _hover = false, _focused = false, _opening = false;

  @override
  void initState() {
    super.initState();
    _removeBrowserMenu = installPageContextMenu((position) {
      if (!mounted ||
          !widget.canHold ||
          ModalRoute.isCurrentOf(context) == false) {
        return false;
      }
      final target = _itemTarget.currentContext?.findRenderObject();
      if (target is! RenderBox ||
          !target.hasSize ||
          !(target.localToGlobal(Offset.zero) & target.size).contains(
            position,
          )) {
        return false;
      }
      final hit = HitTestResult();
      GestureBinding.instance.hitTestInView(
        hit,
        position,
        View.of(context).viewId,
      );
      if (!hit.path.any((entry) => identical(entry.target, target))) {
        return false;
      }
      unawaited(_open());
      return true;
    });
  }

  void _cancelHold() {
    _hold?.cancel();
    _liftDeadline?.cancel();
    _pointer = null;
    _swiping = _canSwipe = false;
    _held = false;
  }

  Future<void> _open({bool fromListButton = false}) async {
    if (_opening) return;
    final card = _cardAnchor.currentState;
    if (card == null) return;
    setState(() => _opening = true);
    try {
      final index = await card.openMenu<String>(
        entries: widget.entries,
        label: widget.label,
        preferBelow: fromListButton,
      );
      if (!mounted ||
          index == null ||
          index < 0 ||
          index >= widget.entries.length) {
        return;
      }
      final entry = widget.entries[index];
      if (entry is PopupMenuItem<String> &&
          entry.enabled &&
          entry.value != null) {
        entry.onTap?.call();
        widget.onSelected(entry.value!);
      }
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  @override
  void dispose() {
    _removeBrowserMenu();
    _cancelHold();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    Widget menu = const SizedBox.shrink();
    if (!widget.onPreview) {
      final visible = _hover || _focused || _opening;
      final style = noteMenuAnimationStyle(context);
      menu = LibraryDragBlocker(
        child: AnimatedOpacity(
          opacity: visible ? 1 : 0,
          duration:
              (visible ? style.duration : style.reverseDuration) ??
              Duration.zero,
          child: IgnorePointer(
            ignoring: !visible,
            child: Focus(
              skipTraversal: true,
              onFocusChange: (value) {
                if (mounted) setState(() => _focused = value);
              },
              child: IconButton(
                key: const ValueKey('library-item-menu-button'),
                tooltip: widget.label,
                style: ButtonStyle(
                  minimumSize: const WidgetStatePropertyAll(
                    Size.square(_itemActionTarget),
                  ),
                  maximumSize: const WidgetStatePropertyAll(
                    Size.square(_itemActionTarget),
                  ),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  alignment: Alignment.center,
                  padding: const WidgetStatePropertyAll(EdgeInsets.zero),
                  overlayColor: const WidgetStatePropertyAll(
                    Colors.transparent,
                  ),
                  backgroundColor: const WidgetStatePropertyAll(
                    Colors.transparent,
                  ),
                  foregroundColor: WidgetStateProperty.resolveWith(
                    (states) =>
                        states.contains(WidgetState.hovered) ||
                            states.contains(WidgetState.pressed) ||
                            states.contains(WidgetState.focused)
                        ? NoteGlassSurface.accentForegroundOf(context)
                        : NoteGlassSurface.foregroundOf(context),
                  ),
                  foregroundBuilder: (_, states, child) => Container(
                    width: _itemActionTarget,
                    height: _itemActionTarget,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(8),
                      border: states.contains(WidgetState.focused) && !_opening
                          ? Border.all(
                              color: NoteGlassSurface.accentForegroundOf(
                                context,
                              ),
                            )
                          : null,
                    ),
                    child: child,
                  ),
                ),
                icon: const Icon(LucideIcons.ellipsis, size: 18),
                onPressed: () => _open(fromListButton: true),
              ),
            ),
          ),
        ),
      );
      menu = NoteCardMenuAnchor(
        key: _cardAnchor,
        radius: _itemActionTarget / 2,
        child: menu,
      );
    }
    final card = Focus(
      skipTraversal: true,
      onKeyEvent: (_, event) {
        if (!widget.canHold || event is! KeyDownEvent) {
          return KeyEventResult.ignored;
        }
        if (event.logicalKey == LogicalKeyboardKey.contextMenu ||
            (event.logicalKey == LogicalKeyboardKey.f10 &&
                HardwareKeyboard.instance.isShiftPressed)) {
          unawaited(_open());
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: MouseRegion(
        key: _itemTarget,
        hitTestBehavior: HitTestBehavior.deferToChild,
        onEnter: (event) {
          if (!widget.onPreview && event.kind == PointerDeviceKind.mouse) {
            setState(() => _hover = true);
          }
        },
        onExit: (_) {
          if (!widget.onPreview) setState(() => _hover = false);
        },
        child: Semantics(
          onLongPress: widget.canHold ? _open : null,
          child: Listener(
            onPointerDown: (event) {
              if (widget.canHold &&
                  event.kind == PointerDeviceKind.mouse &&
                  event.buttons == kSecondaryMouseButton) {
                _secondaryPointer = event.pointer;
                return;
              }
              if (_pointer != null) {
                _cancelHold();
                return;
              }
              if (!widget.canHold ||
                  event.kind != PointerDeviceKind.touch ||
                  _opening) {
                return;
              }
              _pointer = event.pointer;
              _down = event.position;
              _canSwipe = !(Scaffold.maybeOf(context)?.hasDrawer ?? false);
              _liftDeadline = Timer(libraryItemLift, () => _canSwipe = false);
              _hold = Timer(libraryItemHold, () {
                _held = true;
                HapticFeedback.lightImpact();
              });
            },
            onPointerMove: (event) {
              if (_pointer != event.pointer) return;
              final delta = event.position - _down;
              if (!_swiping && delta.distance <= libraryItemDragSlop) return;
              if (-delta.dx < delta.dy.abs() * 1.5 ||
                  (!_swiping && !_canSwipe)) {
                _cancelHold();
                return;
              }
              _hold?.cancel();
              _swiping = true;
            },
            onPointerCancel: (event) {
              if (_secondaryPointer == event.pointer) _secondaryPointer = null;
              if (_pointer == event.pointer) _cancelHold();
            },
            onPointerUp: (event) {
              if (_secondaryPointer == event.pointer) {
                _secondaryPointer = null;
                if (!kIsWeb && widget.canHold) unawaited(_open());
                return;
              }
              if (_pointer != event.pointer) return;
              final delta = event.position - _down;
              final swipe =
                  _swiping &&
                  -delta.dx >= 42 &&
                  -delta.dx > delta.dy.abs() * 1.5;
              final open = (_held || swipe) && widget.canHold;
              _cancelHold();
              if (open) {
                _suppressTap = true;
                scheduleMicrotask(() {
                  _suppressTap = false;
                  if (mounted) unawaited(_open());
                });
              }
            },
            child: widget.builder(menu, () {
              if (!_held && !_suppressTap) widget.onTap();
            }),
          ),
        ),
      ),
    );
    return widget.onPreview
        ? NoteCardMenuAnchor(key: _cardAnchor, child: card)
        : card;
  }
}

/// Only mounted grid items request a real first page; directory rows never
/// masquerade as an editable notebook or synthesize the remaining pages.
class _CatalogPreview {
  const _CatalogPreview.page(this.page) : raster = null;
  const _CatalogPreview.raster(this.raster) : page = null;

  final NotePage? page;
  final NotebookCoverRaster? raster;
  double get aspectRatio => raster?.aspectRatio ?? page!.width / page!.height;
  Object get revision => raster ?? page!;
}

typedef _PersistThumbnail = Future<void> Function(NotePage, Uint8List);

class _CatalogCover extends StatefulWidget {
  const _CatalogCover({
    super.key,
    required this.repository,
    required this.entry,
    required this.builder,
  });
  final LibraryRepository repository;
  final NotebookCatalogEntry entry;
  final Widget Function(
    _CatalogPreview?,
    VoidCallback retry,
    Object?,
    bool loadedAsync,
    _PersistThumbnail?,
    VoidCallback rebuildRaster,
  )
  builder;
  @override
  State<_CatalogCover> createState() => _CatalogCoverState();
}

class _CatalogCoverState extends State<_CatalogCover> {
  _CatalogPreview? _cached;
  Future<_CatalogPreview?>? _cover;
  _PersistThumbnail? _persist;
  String? _version;
  int _epoch = -1;

  void _load({bool skipRaster = false}) {
    final repo = widget.repository;
    final id = widget.entry.id;
    final version = _version = repo.notebookCoverVersion(id);
    final epoch = _epoch = repo.restoreEpoch;
    _persist = version == null
        ? null
        : (page, png) =>
              repo.storeNotebookCoverRaster(id, version, epoch, page, png);
    final page = repo.cachedNotebookCover(id);
    _cached = page == null ? null : _CatalogPreview.page(page);
    _cover = _cached == null
        ? (() async {
            final raster = !skipRaster && version != null
                ? await repo.loadNotebookCoverRaster(id, version)
                : null;
            if (raster != null) return _CatalogPreview.raster(raster);
            final page = await repo.loadNotebookCover(id);
            return page == null ? null : _CatalogPreview.page(page);
          })()
        : null;
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(_CatalogCover oldWidget) {
    super.didUpdateWidget(oldWidget);
    final repo = widget.repository;
    final version = repo.notebookCoverVersion(widget.entry.id);
    if (oldWidget.repository != repo ||
        _epoch != repo.restoreEpoch ||
        _version != version ||
        (version == null && !identical(oldWidget.entry, widget.entry))) {
      _load();
    }
  }

  void _rebuildRaster() {
    final opening = _cover;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && identical(opening, _cover)) {
        setState(() => _load(skipRaster: true));
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_cover == null) {
      return widget.builder(
        _cached,
        () => setState(() => _load()),
        null,
        false,
        _persist,
        _rebuildRaster,
      );
    }
    return FutureBuilder<_CatalogPreview?>(
      future: _cover,
      builder: (context, snapshot) => widget.builder(
        snapshot.connectionState == ConnectionState.done ? snapshot.data : null,
        () => setState(() => _load()),
        snapshot.error,
        true,
        _persist,
        _rebuildRaster,
      ),
    );
  }
}

class PageThumbnail extends StatefulWidget {
  const PageThumbnail({
    super.key,
    required this.page,
    required this.media,
    this.libraryCover = false,
    this.animateVector = false,
    this.previewKey,
    this.onPaintReady,
    this.persist,
  });
  final GlobalKey? previewKey;
  final VoidCallback? onPaintReady;
  final NotePage page;
  final MediaService media;
  final bool libraryCover;
  final bool animateVector;
  final Future<void> Function(NotePage, Uint8List)? persist;
  @override
  State<PageThumbnail> createState() => _PageThumbnailState();
}

// Page models and their referenced assets are immutable. Repository identity and
// restore epoch keep replacement libraries separate even when IDs are reused.
typedef _ThumbnailKey = (Object, int, Object);

class _ThumbnailJob {
  final consumers = <bool Function()>[];
  late final Future<Uint8List?> result;
}

class _ThumbnailRasters {
  static const _maxEntries = 24;
  static const _maxBytes = 8 * 1024 * 1024;
  // Tokens preserve identity without retaining repositories or page object graphs.
  static final _repositories = Expando<Object>();
  static final _pages = Expando<Object>();
  static _ThumbnailKey key(LibraryRepository repository, NotePage page) => (
    _repositories[repository] ??= Object(),
    repository.restoreEpoch,
    _pages[page] ??= Object(),
  );
  static final _pixels = <_ThumbnailKey, Uint8List>{};
  static final _pending = <_ThumbnailKey, _ThumbnailJob>{};
  static int _bytes = 0;
  // Serial rendering bounds transient source decode and PNG encoding memory.
  static Future<void>? _queue;

  static Uint8List? cached(_ThumbnailKey key) {
    final pixels = _pixels.remove(key);
    if (pixels != null) _pixels[key] = pixels;
    return pixels;
  }

  static Future<Uint8List?> load(
    _ThumbnailKey key,
    LibraryRepository repository,
    NotePage page,
    bool Function() stillNeeded, {
    required bool yieldToLibraryFrame,
    required Future<Uint8List?> Function(String)? readOriginal,
  }) {
    final existing = _pending[key];
    if (existing != null) {
      existing.consumers.add(stillNeeded);
      return existing.result;
    }
    final job = _ThumbnailJob()..consumers.add(stillNeeded);
    _pending[key] = job;
    job.result = (_queue ?? Future<void>.value())
        .then((_) async {
          final epoch = key.$2;
          bool needed() =>
              repository.restoreEpoch == epoch &&
              job.consumers.any((consumer) => consumer());
          if (!needed()) return null;
          if (yieldToLibraryFrame) {
            await SchedulerBinding.instance.endOfFrame;
            if (!needed()) return null;
          }
          final media = MediaService(
            repository,
            pixelBudget: 12 * 1024 * 1024,
            readOriginal: readOriginal,
          );
          try {
            final scale = math.min(
              1.0,
              480 / math.max(page.width, page.height),
            );
            if (yieldToLibraryFrame) {
              final demands = pageImagePixelDemands(
                page,
                Rect.fromLTWH(0, 0, page.width, page.height),
                scale,
                1,
              );
              if (demands.isNotEmpty) {
                media.pinPages(
                  [page],
                  pixels: 480,
                  imageDemandsByAsset: demands,
                );
              }
            }
            final bytes = await ExportService(media).renderImage(
              page,
              ExportOptions(format: ExportFormat.png, scale: scale),
              shouldContinue: yieldToLibraryFrame ? needed : null,
            );
            if (repository.restoreEpoch != epoch) return null;
            if (bytes.lengthInBytes <= _maxBytes) {
              _pixels[key] = bytes;
              _bytes += bytes.lengthInBytes;
              while (_pixels.length > _maxEntries || _bytes > _maxBytes) {
                _bytes -= _pixels.remove(_pixels.keys.first)!.lengthInBytes;
              }
            }
            return bytes;
          } on ThumbnailRenderCancelled {
            return null;
          } finally {
            media.dispose();
          }
        })
        .whenComplete(() {
          _pending.remove(key);
          if (_pending.isEmpty) _queue = null;
        });
    // A failed thumbnail must neither poison the queue nor cache the failure.
    _queue = job.result.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return job.result;
  }
}

class _PageThumbnailState extends State<PageThumbnail> {
  bool _visible = true;
  // Visible covers retain their own bytes independently of source/cache eviction.
  int _restoreEpoch = -1;
  Uint8List? _pixels;
  String? _error;
  int _generation = 0;
  bool get _needsRaster =>
      (widget.libraryCover && widget.page.objects.isNotEmpty) ||
      widget.page.background.assetId != null ||
      widget.page.objects.any((o) => o.type == ObjectType.image);

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final visible =
        !widget.libraryCover || ModalRoute.isCurrentOf(context) != false;
    if (_visible == visible) return;
    _visible = visible;
    if (!visible) {
      _generation++;
    } else if (_pixels == null && _error == null) {
      _load();
    }
  }

  @override
  void didUpdateWidget(PageThumbnail old) {
    super.didUpdateWidget(old);
    if (old.page != widget.page ||
        old.media != widget.media ||
        old.libraryCover != widget.libraryCover ||
        _restoreEpoch != widget.media.repository.restoreEpoch) {
      _load();
    }
  }

  void _load() {
    final generation = ++_generation;
    _pixels = null;
    _error = null;
    final repository = widget.media.repository;
    _restoreEpoch = repository.restoreEpoch;
    if (!_visible || !_needsRaster) return;
    final key = _ThumbnailRasters.key(repository, widget.page);
    _pixels = _ThumbnailRasters.cached(key);
    if (_pixels != null) return;
    _ThumbnailRasters.load(
      key,
      repository,
      widget.page,
      () => mounted && generation == _generation,
      yieldToLibraryFrame: widget.libraryCover,
      readOriginal: widget.media.readOriginal,
    ).then(
      (bytes) {
        if (bytes == null) return;
        if (mounted && generation == _generation) {
          setState(() => _pixels = bytes);
          if (widget.persist case final persist?) {
            unawaited(persist(widget.page, bytes));
          }
        }
      },
      onError: (Object error, StackTrace stack) {
        if (mounted && generation == _generation) {
          setState(() => _error = error.toString());
        }
      },
    );
  }

  @override
  void dispose() {
    _generation++;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_needsRaster) {
      final paper = _dragBoundary(
        CustomPaint(
          painter: NotePainter(page: widget.page, media: widget.media),
          child: const SizedBox.expand(),
        ),
      );
      return widget.animateVector
          ? _thumbnailReveal(ObjectKey(widget.page), ready: true, child: paper)
          : paper;
    }
    final pixels = _pixels;
    if (pixels == null) return _placeholder();
    return _ThumbnailPng(
      pageId: widget.page.id,
      pixels: pixels,
      placeholder: _placeholder(),
      previewKey: widget.previewKey,
      onPaintReady: widget.onPaintReady,
    );
  }

  Widget _dragBoundary(Widget child) => LibraryDragPreviewBoundary(
    key: widget.previewKey,
    onPaintReady: () => widget.onPaintReady?.call(),
    child: child,
  );

  Widget _placeholder() => Tooltip(
    message: _error == null ? '正在生成缩略图' : '缩略图生成失败：$_error',
    child: ColoredBox(
      color: widget.libraryCover
          ? Colors.transparent
          : Color(widget.page.background.color),
      child: _error == null
          ? _coverPlaceholder
          : LibraryDragBlocker(
              child: Center(
                child: IconButton(
                  tooltip: '重试缩略图',
                  onPressed: () => setState(_load),
                  icon: const Icon(LucideIcons.imageOff, color: Colors.grey),
                ),
              ),
            ),
    ),
  );
}

const _coverPlaceholder = SizedBox.expand();

class _ThumbnailPng extends StatelessWidget {
  const _ThumbnailPng({
    required this.pageId,
    required this.pixels,
    required this.placeholder,
    this.previewKey,
    this.onPaintReady,
    this.onDecodeFailure,
  });

  final String pageId;
  final Uint8List pixels;
  final Widget placeholder;
  final GlobalKey? previewKey;
  final VoidCallback? onPaintReady, onDecodeFailure;

  @override
  Widget build(BuildContext context) => Image.memory(
    pixels,
    key: ValueKey('thumbnail-$pageId'),
    fit: BoxFit.fill,
    errorBuilder: onDecodeFailure == null
        ? null
        : (_, _, _) {
            onDecodeFailure!();
            return placeholder;
          },
    frameBuilder: (context, child, frame, synchronous) {
      // Admit only a decoded bitmap; loading has no temporary document icon.
      final ready = frame != null;
      final raster = ready
          ? LibraryDragPreviewBoundary(
              key: previewKey,
              onPaintReady: () => onPaintReady?.call(),
              child: child,
            )
          : const SizedBox.expand();
      if (synchronous) {
        return ready ? raster : placeholder;
      }
      return _thumbnailReveal(ObjectKey(pixels), ready: ready, child: raster);
    },
  );
}

Widget _thumbnailReveal(
  Key key, {
  required bool ready,
  required Widget child,
}) => TweenAnimationBuilder<double>(
  key: key,
  duration: const Duration(milliseconds: 180),
  curve: Curves.easeOutCubic,
  tween: Tween(begin: 0, end: ready ? 1 : 0),
  child: child,
  builder: (context, opacity, raster) =>
      Opacity(opacity: opacity, child: raster),
);
