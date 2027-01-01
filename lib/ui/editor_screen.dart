import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart'
    show compute, kIsWeb, defaultTargetPlatform, listEquals;
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';

import '../core/editor_controller.dart';
import '../core/feature_defaults.dart';
import '../core/geometry.dart';
import '../core/image_placement.dart' show visibleImageBatchArea;
import '../core/interaction.dart';
import '../core/models.dart';
import '../core/reusable_content.dart';
import '../core/paper_appearance.dart';
import '../core/paper_space.dart';
import '../core/scribble.dart';
import '../core/viewport.dart';
import '../data/export_service.dart';
import 'notebook_export.dart';
import '../data/library_repository.dart';
import '../data/draft_save.dart';
import '../data/notebook_autosave.dart';
import '../data/notebook_editor_guard.dart';
import '../data/note_image_draft.dart';
import '../data/media_service.dart';
import '../data/pdf_notes.dart';
import '../data/paper_excerpt.dart';
import '../data/note_search.dart';
import 'note_search_results.dart';
import 'chapter_outline.dart';
import 'library_background.dart';
import 'reusable_content_dialog.dart';
import '../data/image_import.dart';
import '../platform/native_files.dart';
import '../platform/clipboard_write.dart';
import '../platform/external_drop.dart';
import '../platform/native_drag_source.dart';
import '../platform/browser_note_drag.dart';
import '../platform/close_guard.dart';
import '../platform/pencil_bridge.dart';
import '../platform/note_sync_controller.dart' show NoteImageRequest;
import 'app_theme.dart';
import 'common.dart';
import 'editor_clipboard_access.dart';
import 'browser_fullscreen_button.dart';
import 'note_menu.dart';
import 'card_menu.dart';
import 'note_selection_checkbox.dart';
import 'note_dialog.dart';
import 'note_dialog_route.dart';
import 'file_delivery_actions.dart';
import 'menu_motion.dart';
import 'selection_arrange_menu.dart';
import 'brush_presets_dialog.dart';
import 'brush_popover.dart';
import 'crop_dialog.dart';
import 'paper_import.dart';
import 'editor_dialogs.dart';
import 'tool_properties.dart';
import 'library_controls.dart';
import 'input_tool_button.dart';
import 'floating_toolbar.dart';
import 'toolbar_geometry.dart';
import 'toolbar_popover.dart';
import 'selection_toolbar_layout.dart';
import 'selection_command_layer.dart';
import 'editor_utility_panels.dart';
import 'page_jump_control.dart';
import 'page_thumbnail_gesture.dart';
import 'paper_style_controls.dart';
import 'setting_choice.dart';
import 'utility_section.dart';
import 'tool_switch_notice.dart';
import 'library_screen.dart' show LibraryScreen, PageThumbnail;
import 'note_windows.dart';
import 'note_canvas.dart';
import 'markdown_reading.dart';
import 'answer_curtain.dart';
import 'ink_replay_dialog.dart';
import 'geometry_studio.dart';
import 'page_gap_control.dart';
import 'settings_screen.dart';
import 'note_screenshot.dart';

part 'editor_workspace.dart';
part 'editor_excerpt.dart';
part 'editor_paper_tools.dart';
part 'editor_image_relay.dart';

bool _samePencilCapabilities(PencilCapabilities a, PencilCapabilities b) =>
    a.platformSupported == b.platformSupported &&
    a.doubleTap == b.doubleTap &&
    a.preferredAction == b.preferredAction &&
    a.reason == b.reason;

enum _PdfNotesAction { togglePage, hideAll, showAll, extract }

class _UtilityAction extends StatelessWidget {
  const _UtilityAction({
    required this.icon,
    required this.label,
    required this.onPressed,
    this.selected = false,
  });
  final IconData icon;
  final String label;
  final VoidCallback onPressed;
  final bool selected;
  @override
  Widget build(BuildContext context) {
    final compact = MediaQuery.sizeOf(context).shortestSide < 600;
    final foreground = NoteGlassSurface.foregroundOf(context);
    final accent = NoteGlassSurface.accentOf(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Tooltip(
        message: label,
        child: TextButton.icon(
          onPressed: onPressed,
          style: TextButton.styleFrom(
            alignment: Alignment.centerLeft,
            minimumSize: const Size.fromHeight(44),
            foregroundColor: selected
                ? NoteGlassSurface.accentForegroundOf(context)
                : foreground,
            backgroundColor: selected
                ? accent.withValues(alpha: .14)
                : Colors.transparent,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
            ),
            tapTargetSize: compact
                ? MaterialTapTargetSize.shrinkWrap
                : MaterialTapTargetSize.padded,
            padding: EdgeInsets.symmetric(
              horizontal: compact ? 10 : 12,
              vertical: compact ? 6 : 10,
            ),
          ),
          icon: Icon(icon, size: 19),
          label: Text(label),
        ),
      ),
    );
  }
}

/// One retained drawer reverses from its current position. Unlike a switcher,
/// rapid reopen never paints two glass surfaces over the same canvas.
class _EditorSettingsDrawer extends StatefulWidget {
  const _EditorSettingsDrawer({
    required this.visible,
    required this.prebuilt,
    required this.child,
  });
  final bool visible, prebuilt;
  final Widget child;

  @override
  State<_EditorSettingsDrawer> createState() => _EditorSettingsDrawerState();
}

class _EditorSettingsDrawerState extends State<_EditorSettingsDrawer>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(
    vsync: this,
    animationBehavior: AnimationBehavior.preserve,
    duration: const Duration(milliseconds: 180),
    reverseDuration: const Duration(milliseconds: 120),
    value: widget.visible ? 1 : 0,
  )..addStatusListener(_statusChanged);
  late final _position = Tween<Offset>(
    begin: const Offset(-1, 0),
    end: Offset.zero,
  ).animate(_controller.drive(CurveTween(curve: Curves.easeOutCubic)));
  late bool _retained = widget.visible;

  void _statusChanged(AnimationStatus status) {
    if (status == AnimationStatus.dismissed && !widget.visible && _retained) {
      setState(() => _retained = false);
    }
  }

  void _updateAnimation() {
    if (widget.visible) {
      _retained = true;
      _controller.forward();
    } else {
      _controller.reverse();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _updateAnimation();
  }

  @override
  void didUpdateWidget(_EditorSettingsDrawer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.visible != widget.visible) _updateAnimation();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => !_retained && !widget.prebuilt
      ? const SizedBox.shrink()
      : Offstage(
          offstage: !_retained,
          child: TickerMode(
            enabled: _retained,
            child: NoteMotionInteraction(
              enabled: widget.visible,
              motion: _controller,
              child: SlideTransition(position: _position, child: widget.child),
            ),
          ),
        );
}

class EditorScreen extends StatefulWidget {
  const EditorScreen({
    super.key,
    required this.repository,
    required this.notebook,
    this.opening,
    this.openingMedia,
    this.initialSearchHit,
    this.initialSearchQuery,
    this.relay,
  });
  final LibraryRepository repository;
  final Notebook notebook;
  final NotebookOpening? opening;
  final NoteSearchHit? initialSearchHit;
  final String? initialSearchQuery;
  final EditorImageRelay? relay;

  /// The library route owns this cache until that route is disposed.
  final MediaService? openingMedia;
  @override
  State<EditorScreen> createState() => _EditorScreenState();
}

class _TextDrafts extends DraftSave {
  _TextDrafts(this.repo, this.noteId, this.epoch)
    : super(const Duration(milliseconds: 250));

  final LibraryRepository repo;
  final String noteId;
  final int epoch;
  final values = <(String, String?), TextDialogDraft>{};
  bool loaded = false;

  Future<void> load(Notebook Function() current) async {
    if (loaded) return;
    final saved = await repo.readNotebookTextDrafts(noteId);
    if (loaded || repo.restoreEpoch != epoch) return;
    final notebook = current();
    final pages = repo.catalogEntry(noteId)?.pageIds ?? const [];
    for (final entry in saved?['drafts'] as List? ?? const []) {
      try {
        final item = Map<String, dynamic>.from(entry as Map);
        final pageId = item['pageId'] as String;
        final objectId = item['objectId'] as String?;
        if (!pages.contains(pageId)) continue;
        // Hydration may not have read all pages yet. Validate objects on pages
        // already available; a missing target can never become a new object.
        final loadedPage = notebook.pages.where((p) => p.id == pageId);
        if (objectId != null &&
            loadedPage.isNotEmpty &&
            !loadedPage.first.objects.any(
              (o) => o.id == objectId && o.type == ObjectType.text,
            )) {
          continue;
        }
        values[(pageId, objectId)] = TextDialogDraft.fromJson(
          Map<String, dynamic>.from(item['draft'] as Map),
        )..onChanged = changed;
      } on FormatException {
        continue;
      } on TypeError {
        continue;
      }
    }
    loaded = true;
  }

  @override
  Future<void> saveSnapshot() async {
    final drafts = [
      for (final entry in values.entries)
        if (!entry.value.discarded &&
            (entry.key.$2 != null || entry.value.value.text.isNotEmpty))
          {
            'pageId': entry.key.$1,
            'objectId': entry.key.$2,
            'draft': entry.value.toJson(),
          },
    ];
    await repo.saveNotebookTextDrafts(
      noteId,
      drafts.isEmpty ? null : {'drafts': drafts},
      expectedRestoreEpoch: epoch,
    );
  }
}

class _EditorScreenState extends State<EditorScreen> {
  bool _relayWorking = false;

  void _setRelayWorking(bool value) {
    if (!mounted) return;
    setState(() => _relayWorking = value);
    if (_documentInput.currentContext?.findRenderObject()
        case final RenderAbsorbPointer input) {
      input.absorbing = busy || !_imageRelayActive;
    }
  }

  late final Map<String, dynamic> _relayPreferences = Map.of(
    widget.relay?.destination.settings ?? const {},
  );
  // This template never classifies input. Each editor gets its own mutable
  // inference session, sharing only the parsed, read-only forest parameters.
  static ScribbleEraseRecognizer? _recognizerModel;
  static Future<ScribbleEraseRecognizer>? _recognizerModelLoading;

  static Future<ScribbleEraseRecognizer> _readRecognizerModel() async {
    try {
      final json = await rootBundle.loadString(
        'assets/models/scribble_intent_v2.json',
      );
      final loaded = await compute(
        ScribbleEraseRecognizer.fromJson,
        json,
        debugLabel: 'scribble-model',
      );
      if (loaded.available) _recognizerModel = loaded;
      return loaded;
    } finally {
      // Failed asset reads or invalid models remain retryable on the next open.
      _recognizerModelLoading = null;
    }
  }

  late final EditorController editor;
  late final MediaService media =
      widget.openingMedia ??
      MediaService(widget.repository, reuseSourcePdf: true);
  late final viewport = widget.relay == null
      ? ViewportController()
      : ViewportController(minScale: .01);
  late final InteractionCoordinator coordinator;

  void _toolsChanged() {
    _dismissCommandPopover();
    setState(() {});
  }

  final canvasKey = GlobalKey<NoteCanvasState>();
  final _overlayKey = GlobalKey();
  final _safeOverlayKey = GlobalKey();
  final _entryBackSurfaceKey = GlobalKey();
  final _entryBackStatusKey = GlobalKey();
  final _entryBackUtilityKey = GlobalKey();
  final _entryBackLayout = ValueNotifier(0);
  late final _EditorWorkspaceState? _workspace;
  bool get _activeWindow =>
      _workspace?.host == null ||
      _workspace!.host!.focusedView == _workspace.viewId;
  bool get _activePane =>
      _workspace == null || _workspace.active == widget.notebook.id;
  late final _EditorWindow _window;
  Timer? _toolSwitchTimer;
  Timer? _entryBackTimer;
  bool _entryBackInitialized = false;
  bool _entryBackVisible = false, _entryBackDismissed = true;
  Offset _entryBackPosition = const Offset(12, 12);
  Object? _entryBackObstacles;
  InputTool? _toolSwitchTool;
  int _toolSwitchGeneration = 0;
  PencilBridge get pencil => _window.pencil;
  late final _clipboardAccess = EditorClipboardAccess(
    read: _window.nativeFiles.readClipboard,
    readRevision: _window.nativeFiles.clipboardRevision,
    publish: publishClipboardSelection,
    web: kIsWeb,
    nativePublish: !kIsWeb && defaultTargetPlatform == TargetPlatform.windows,
    publishedRevision: publishedClipboardRevision,
  );
  bool _pastePending = false;
  int _pasteGeneration = 0;
  Future<void>? _copyPending;
  int? _selectionDragPointer;
  static const _shareObjectHold = Duration(seconds: 2);
  String? _dropPageId;
  Offset? _dropPoint;
  int _dropGeneration = 0;

  ScribbleEraseRecognizer? recognizer;
  bool _loadingRecognizer = false;
  BrushPreset get brush => _window.brush;

  void _reportToolFailure() {
    if (mounted) showNotice(context, '工具属性未保存，请重试');
  }

  bool _settingsBusy = false;
  bool _busyValue = false;
  bool get _lifecycleActive =>
      _window.lifecycleState == AppLifecycleState.resumed;
  bool get _lifecycleVisible =>
      _lifecycleActive || _window.lifecycleState == AppLifecycleState.inactive;
  ToolbarPopoverSession? get _liveEdit =>
      _selectionCommands.currentState?.liveEdit;
  bool get _settingsVisible => _window.settingsVisibility.value;
  set _settingsVisible(bool value) {
    if (value != _window.settingsVisibility.value) _invalidateDrop();
    _window.settingsVisibility.value = value;
  }

  bool get busy => _busyValue || _publishingLibrary || _relayWorking;
  set busy(bool value) {
    if (value != _busyValue) _invalidateDrop();
    _busyValue = value;
  }

  final _navigationScroll = ScrollController();
  final _liftedPage = ValueNotifier<String?>(null);
  final _departingNavigationPages = <String, NotePage>{};
  List<String> _navigationDeletionOrder = const [];
  Timer? _navigationDeletionTimer;
  bool _selectingPages = false;
  Set<String> _selectedPages = const {};
  bool _paperExpanded = false, _bookmarksExpanded = false;
  bool _chaptersExpanded = false,
      _readingOutline = false,
      _checkedOutline = false;
  void _toggleChapters() {
    setState(() => _chaptersExpanded = !_chaptersExpanded);
    if (_chaptersExpanded &&
        !_readingOutline &&
        !_checkedOutline &&
        editor.notebook.chapters.isEmpty &&
        !editor.notebook.chaptersCleared) {
      unawaited(_recoverOutline());
    }
  }

  Future<void> _recoverOutline() async {
    _readingOutline = true;
    try {
      if (!await _completeForCommand()) return;
      final source = editor.notebook;
      bool active() =>
          mounted &&
          !_window.closing.value &&
          repo.restoreEpoch == _restoreEpoch &&
          identical(editor.notebook, source);
      final chapters = await media.recoverPdfChapters(source, active: active);
      if (!active() || _libraryApplying != null || _inputInFlight) {
        return;
      }
      _checkedOutline =
          chapters.isEmpty || editor.recoverPdfChapters(source, chapters);
    } catch (_) {
      if (mounted && _chaptersExpanded) {
        showNotice(context, '无法读取 PDF 目录，请重新展开重试');
      }
    } finally {
      _readingOutline = false;
    }
  }

  PaperStyleScope _paperScope = PaperStyleScope.currentPage;
  int? _readingFont;
  bool _curtainVisible = false;
  bool _facesExpanded = false, _foldsExpanded = false, _placingFold = false;
  ({String pageId, String faceId})? _tracing;

  void _paperState(VoidCallback change) => setState(change);
  bool get _utilityVisible => _window.utilityVisible;
  set _utilityVisible(bool value) {
    if (value != _window.utilityVisible) _invalidateDrop();
    if (!value) {
      _jumpRequest++;
      _clearPageSelection();
    }
    if (value) _workspaceWarm.value = true;
    _window.utilityVisible = value;
  }

  Timer? _panelWarmup;
  final _settingsWarm = ValueNotifier(false);
  final _workspaceWarm = ValueNotifier(false);
  final _paperWarm = ValueNotifier(false);
  Widget? _workspaceBody;
  SettingsScreen? _settingsBody;

  bool get _toolsOpening => _window.toolsOpening;
  set _toolsOpening(bool value) {
    if (value != _window.toolsOpening) {
      _invalidateDrop();
      if (!value) _dismissCommandPopover();
    }
    _window.toolsOpening = value;
  }

  bool get _dropBlocked =>
      widget.relay != null ||
      !_lifecycleVisible ||
      _readingFont != null ||
      _placingFold ||
      _curtainVisible ||
      _toolsOpening ||
      _editorBusyOrCovered;

  bool get _editorBusyOrCovered =>
      busy || _settingsVisible || _utilityVisible || _settingsBusy;

  void _invalidateDrop() {
    _dropGeneration++;
    _dropPageId = null;
    _dropPoint = null;
    _pasteGeneration++;
  }

  double progress = 0;
  Object? get saveError => _autosave.error;
  String? _openingError;
  late final int _restoreEpoch;
  late final NotebookAutosave _autosave;
  VoidCallback? _removeLibraryEditor;
  Future<void>? _libraryApplying;
  bool _publishingLibrary = false;
  final _documentInput = GlobalKey();
  int _activeEditorCommands = 0;
  Timer? _hydrationTimer, _positionTimer;
  Future<void>? _hydration;
  Timer? _openingWaitTimer;
  Completer<void>? _openingWait;
  Map<String, NotePage>? _openingPages;
  bool _openingRequested = false;
  bool get _openingDirty =>
      !editor.notebookComplete && _autosave.hasPendingChanges;
  String? _rememberedPageId;
  bool _positionPending = false;
  LibraryRepository get repo => widget.repository;
  Map<String, dynamic> get settings => _window.draft.overlay(
    widget.relay == null
        ? repo.settings
        : {..._relayPreferences, ...repo.settings},
  );

  @override
  void initState() {
    super.initState();
    _workspace = widget.relay == null
        ? context.findAncestorStateOfType<_EditorWorkspaceState>()
        : null;
    _window =
        _workspace?.window ??
        _EditorWindow(
          repo,
          current: () => mounted ? this : null,
          editors: () => [this],
          viewId:
              context.findAncestorWidgetOfExactType<View>()?.view.viewId ?? 0,
          onCapabilities: () {
            if (mounted) setState(() {});
          },
        );
    _restoreEpoch = repo.restoreEpoch;
    final saveRepository = repo;
    _autosave = NotebookAutosave(
      save: (note) => saveRepository.saveNotebook(
        note,
        expectedRestoreEpoch: _restoreEpoch,
      ),
      onErrorChanged: (_) => _refreshControls(),
    );
    editor = EditorController(
      widget.notebook,
      automaticBlankPages: widget.relay == null ? 2 : 0,
      clipboard: widget.relay == null ? null : EditorClipboard(),
      notebookComplete: widget.opening?.complete ?? true,
      onChanged: (note) {
        if (widget.relay != null) return;
        final complete = editor.captureOpeningEdit();
        if (complete == null) {
          _autosave.schedule(note);
        } else {
          _autosave.schedule(
            note,
            prepare: () async {
              await _ensureNotebookComplete();
              return complete();
            },
          );
        }
      },
    );
    final opening = widget.opening;
    if (opening != null) {
      editor.setPage(
        editor.notebook.pages.indexWhere((p) => p.id == opening.initialPageId),
      );
      if (!opening.complete) {
        _openingPages = {
          for (final page in opening.notebook.pages) page.id: page,
        };
      }
    }
    _rememberedPageId = editor.page.id;
    coordinator = InteractionCoordinator(
      temporaryEraser: _window.eraser,
      viewport: viewport,
      onAction: (action) => canvasKey.currentState?.handleAction(action),
      isSelectedHit: (p) =>
          canvasKey.currentState?.selectedHit(p) ?? editor.selectedHit(p),
    );
    if (widget.relay != null) _initializeImageRelay();
    // A warm model is part of the initial canvas, without scheduling a second
    // shell build. Later preference changes publish through setState below.
    if (featureEnabled(settings, 'smartErase')) {
      recognizer = _recognizerModel?.newSession();
    }
    _applySettings();
    repo.preferences.addListener(_preferencesChanged);
    editor.addListener(_documentChanged);
    _removeLibraryEditor = NotebookEditorGuard.forRepository(repo)
        .register(editor.notebook.id, _withLibraryUpdate);
    if (widget.initialSearchHit case final hit?
        when hit.source != NoteSearchSource.title) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          unawaited(_completeSearch(widget.initialSearchQuery ?? '', hit));
        }
      });
    }
    if (!editor.notebookComplete) {
      _hydrationTimer = Timer(
        const Duration(milliseconds: 500),
        _startHydration,
      );
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _schedulePanelWarmup();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_entryBackInitialized || widget.relay != null) return;
    _entryBackInitialized = true;
    final touchPlatform =
        defaultTargetPlatform == TargetPlatform.iOS ||
        defaultTargetPlatform == TargetPlatform.android;
    if (!touchPlatform || useCompactNotePanels(context)) return;
    _entryBackVisible = true;
    _entryBackDismissed = false;
    _entryBackTimer = Timer(const Duration(seconds: 15), () {
      if (!mounted) return;
      setState(() => _entryBackVisible = false);
      // Keep only the normal fade; layout listeners stop at the deadline.
      _entryBackTimer = Timer(const Duration(milliseconds: 220), () {
        if (mounted) setState(() => _entryBackDismissed = true);
      });
    });
  }

  void _schedulePanelWarmup() {
    if (widget.relay != null ||
        _panelWarmup != null ||
        _window.held.isNotEmpty ||
        !_lifecycleActive ||
        (_settingsWarm.value && _workspaceWarm.value && _paperWarm.value)) {
      return;
    }
    _panelWarmup = Timer(const Duration(milliseconds: 500), () {
      _panelWarmup = null;
      if (!mounted || !_lifecycleActive) return;
      final route = ModalRoute.of(context);
      if (editor.notebookComplete &&
          _openingCanRead &&
          !busy &&
          !_settingsBusy &&
          (route == null ||
              (route.isCurrent &&
                  route.animation?.status == AnimationStatus.completed))) {
        // Mount at most one layout per idle turn; an early tap opens normally.
        if (!_settingsWarm.value) {
          _settingsWarm.value = true;
        } else if (!_workspaceWarm.value) {
          _workspaceWarm.value = true;
        } else {
          // Mount the fields in a separate quiet turn, not on the tap frame.
          _paperWarm.value = true;
        }
      }
      _schedulePanelWarmup();
    });
  }

  bool get _openingCanRead =>
      mounted &&
      _window.held.isEmpty &&
      (_lifecycleActive || _openingRequested) &&
      !editor.hasTransaction &&
      !_inputInFlight &&
      (_openingRequested || _window.quiet);

  void _startHydration() {
    _hydrationTimer = null;
    unawaited(
      _ensureNotebookComplete(background: true).catchError((Object _) {}),
    );
  }

  Future<void> _ensureNotebookComplete({bool background = false}) async {
    if (editor.notebookComplete) return;
    if (!background) _openingRequested = true;
    _hydrationTimer?.cancel();
    _hydrationTimer = null;
    final running = _hydration ??= _hydrateOpening();
    try {
      await running;
    } catch (error) {
      final message = '其余页面读取失败：$error';
      if (mounted && _openingError != message) {
        setState(() => _openingError = message);
      }
      rethrow;
    } finally {
      if (identical(_hydration, running)) _hydration = null;
    }
  }

  Future<bool> _completeForCommand() async {
    try {
      await _ensureNotebookComplete();
      return mounted;
    } catch (_) {
      if (mounted) {
        showNotice(context, _openingDirty ? '其余页面未能读取，当前编辑已保留。' : '其余页面未能读取。');
      }
      return false;
    }
  }

  Future<void> _hydrateOpening() async {
    final opening = widget.opening!;
    final pages = _openingPages!;
    // Neighbouring papers are admitted first; no page decode starts while a
    // pointer is held. The block decoder also checks the input generation.
    for (final id in _openingPageOrder(opening)) {
      if (pages.containsKey(id)) continue;
      while (mounted && !pages.containsKey(id)) {
        if (!_openingCanRead) {
          await _pauseOpening(const Duration(milliseconds: 50));
          continue;
        }
        final generation = _window.inputGeneration;
        final page = await repo.readOpeningPage(
          opening,
          id,
          shouldContinue: () =>
              _openingCanRead && generation == _window.inputGeneration,
        );
        if (!mounted) return;
        if (page != null) pages[id] = page;
        // A waiting command needs the full page layout. Yield between pages
        // so pointer events can still pause decoding, without the idle delay.
        await _pauseOpening(
          _openingRequested ? Duration.zero : const Duration(milliseconds: 32),
        );
      }
      if (!mounted) return;
    }
    final full = await repo.finishNotebookOpening(opening, pages);
    while (mounted && !_openingCanRead) {
      await _pauseOpening(const Duration(milliseconds: 50));
    }
    if (!mounted) return;
    editor.completeOpening(full);
    _openingPages = null;
    if (_openingError != null) {
      setState(() => _openingError = null);
    }
  }

  Iterable<String> _openingPageOrder(NotebookOpening opening) sync* {
    final ids = opening.entry.pageIds;
    final target = ids.indexOf(opening.initialPageId);
    yield ids[target];
    for (
      var distance = 1;
      target - distance >= 0 || target + distance < ids.length;
      distance++
    ) {
      if (target - distance >= 0) yield ids[target - distance];
      if (target + distance < ids.length) yield ids[target + distance];
    }
  }

  Future<void> _pauseOpening(Duration duration) {
    final wait = Completer<void>();
    _openingWait = wait;
    _openingWaitTimer = Timer(duration, () {
      _openingWait = null;
      _openingWaitTimer = null;
      wait.complete();
    });
    return wait.future;
  }

  // NoteCanvas listens to every edit. The window depends on history edges,
  // paper and open controls, not the contents of every new stroke.
  Object? _builtControls;
  Object get _controlInputs => (
    editor.canUndo,
    editor.canRedo,
    editor.page.background,
    editor.page.folds,
    editor.notebook.scratchpadMode,
    editor.pageIndex,
    editor.notebookComplete,
    editor.hasSelection || _utilityVisible || _window.commandSession != null
        ? editor.revision
        : null,
    _searchHit,
    saveError,
  );

  void _refreshControls() {
    if (mounted && _builtControls != _controlInputs) setState(() {});
  }

  void _documentChanged() {
    _refreshControls();
    if (_rememberedPageId != editor.page.id) {
      _rememberedPageId = editor.page.id;
      _schedulePositionSave();
    }
    if (_dropPageId != null && editor.page.id != _dropPageId) {
      _dropGeneration++;
      _dropPageId = null;
    }
  }

  void _schedulePositionSave() {
    _positionTimer?.cancel();
    _positionPending = true;
    if (_window.held.isNotEmpty) return;
    _positionTimer = Timer(const Duration(milliseconds: 500), () {
      if (_window.held.isEmpty) _rememberPosition();
    });
  }

  void _rememberPosition() {
    _positionPending = false;
    _positionTimer?.cancel();
    _positionTimer = null;
    final id = editor.page.id;
    unawaited(
      repo.rememberNotebookPage(editor.notebook.id, id).catchError((Object _) {
        // Navigation is disposable; a failed position write cannot hide an edit error.
      }),
    );
  }

  void _doubleTap() {
    if (_readingFont != null || settings['pencilDoubleTap'] == false) return;
    final canvas = canvasKey.currentState;
    if (canvas == null) {
      coordinator.pencilDoubleTap();
    } else {
      canvas.handlePencilDoubleTap();
    }
  }

  Future<void> _showPencilToolSwitch(InputTool tool) async {
    if (!mounted || !_lifecycleActive) return;
    final generation = ++_toolSwitchGeneration;
    _toolSwitchTimer?.cancel();
    final icon = toolIcons[tool]!;
    final native = await pencil.showToolSwitch(
      codePoint: icon.codePoint,
      label: toolLabels[tool]!,
      dark: Theme.of(context).brightness == Brightness.dark,
    );
    if (!mounted || !_lifecycleActive || generation != _toolSwitchGeneration) {
      return;
    }
    setState(() => _toolSwitchTool = native ? null : tool);
    if (!native) {
      _toolSwitchTimer = Timer(const Duration(seconds: 1), () {
        if (mounted && generation == _toolSwitchGeneration) {
          setState(() => _toolSwitchTool = null);
        }
      });
    }
  }

  void _hidePencilToolSwitch() {
    _toolSwitchGeneration++;
    _toolSwitchTimer?.cancel();
    _toolSwitchTimer = null;
    if (_toolSwitchTool != null && mounted) {
      setState(() => _toolSwitchTool = null);
    }
    unawaited(pencil.hideToolSwitch());
  }

  bool _acceptDrop(Offset global) {
    if (!mounted || _dropBlocked || ModalRoute.of(context)?.isCurrent != true) {
      return false;
    }
    return _hitDropCanvas(global);
  }

  bool _hitDropCanvas(Offset global) {
    if (_workspace?.split == true &&
        _bounds(canvasKey)?.contains(global) != true) {
      return false;
    }
    final hits = HitTestResult();
    WidgetsBinding.instance.hitTestInView(
      hits,
      global,
      View.of(context).viewId,
    );
    return hits.path.any(
      (entry) =>
          entry.target is RenderMetaData &&
          (entry.target as RenderMetaData).metaData == 'external-drop-canvas',
    );
  }

  DragFileOffer? _selectionDragFile(NoteObject object) {
    if (object.type != ObjectType.image) return null;
    final asset = repo.assets[object.assetId];
    if (asset == null) return null;
    return DragFileOffer(
      asset.filename,
      asset.mimeType,
      asset.id,
      () => repo.readAsset(asset.id),
    );
  }

  BrowserNoteDragSource? _browserSelectionDragAt(Offset origin) {
    if (!_acceptDrop(origin)) return null;
    final object = editor.selectionView.objects.singleOrNull;
    final frame = canvasKey.currentState?.externalSelectionBounds(origin);
    if (object == null || frame == null) return null;
    final file = _selectionDragFile(object);
    final text = object.type == ObjectType.text ? object.text : null;
    if (file == null && (text?.isEmpty ?? true)) return null;
    return BrowserNoteDragSource(
      object.id,
      const Offset(18, 18),
      () {
        _window.drag = (pane: this, id: object.id, origin: origin);
        final pointer = _selectionDragPointer;
        if (pointer != null) GestureBinding.instance.cancelPointer(pointer);
        _cancel();
      },
      file: file,
      text: text,
      hold: _shareObjectHold,
    );
  }

  bool _placeDraggedSelection(
    String id,
    Offset origin,
    Offset? point,
    bool commit,
  ) {
    if (!mounted || point == null || !_acceptDrop(point)) return false;
    final object = editor.selectionView.objects.singleOrNull;
    if (object == null || object.id != id || object.locked) return false;
    if (!commit) return true;
    _cancel();
    return canvasKey.currentState?.placeExternalSelection(origin, point) ??
        false;
  }

  Widget _canvasDragSource(Widget canvas) {
    if (widget.relay != null) return canvas;
    if (kIsWeb) {
      return Listener(
        onPointerDown: (event) {
          _selectionDragPointer = event.pointer;
        },
        child: canvas,
      );
    }
    if (!NativeDragRegistry.supported) return canvas;
    final object = editor.selectionView.objects.singleOrNull;
    if (object == null) return canvas;
    final file = _selectionDragFile(object);
    final text = object.type == ObjectType.text ? object.text : null;
    if (file == null && (text?.isEmpty ?? true)) return canvas;
    return NativeDragSource(
      key: ValueKey('canvas-drag-${object.id}'),
      filename: file?.name,
      mimeType: file?.mime,
      prepareFile: file?.read,
      text: text,
      hold: _shareObjectHold,
      hitTest: (point) => _acceptDrop(point)
          ? canvasKey.currentState?.externalSelectionBounds(point)
          : null,
      onStarted: (_) => _cancel(),
      localTarget: (origin, point, commit) =>
          _placeDraggedSelection(object.id, origin, point, commit),
      child: canvas,
    );
  }

  bool _beginDrop(Offset global) {
    if (NoteCanvasState.hasPendingEditorInput(editor)) return false;
    final state = canvasKey.currentState;
    final box = state?.context.findRenderObject();
    if (state == null || box is! RenderBox) return false;
    final target = state.dropTarget(box.globalToLocal(global));
    if (target == null) return false;
    _cancel();
    editor.setPage(target.pageIndex);
    _dropPageId = editor.page.id;
    _dropPoint = target.point;
    _dropGeneration++;
    return true;
  }

  Future<void> _receiveDrop(
    List<ExternalDropPayload> values,
    List<String> rejectedItems,
  ) async {
    final token = _dropGeneration, pageId = _dropPageId, point = _dropPoint;
    bool valid() =>
        mounted &&
        !_dropBlocked &&
        token == _dropGeneration &&
        pageId == editor.page.id &&
        repo.restoreEpoch == _restoreEpoch &&
        ModalRoute.of(context)?.isCurrent == true;
    if (point == null || !valid()) return;
    final hasDocuments = values.any((value) => value.document);
    if (hasDocuments && (!await _completeForCommand() || !valid())) {
      return;
    }
    final pdfPages = <NotePage>[];
    final chapters = <NoteChapter>[];
    final outlineWarnings = <String>[];
    final objects = <NoteObject>[];
    final failures = List<String>.of(rejectedItems);
    for (final value in values) {
      if (!valid()) return;
      try {
        if (value.document) {
          final imported = await media.importDroppedPaper(
            value.bytes!,
            value.name!,
          );
          pdfPages.addAll(imported.pages);
          chapters.addAll(imported.chapters);
          if (imported.outlineWarning case final warning?) {
            outlineWarnings.add('${value.name}：$warning');
          }
          continue;
        }
        final offset =
            point + Offset(objects.length * 16.0, objects.length * 16.0);
        if (value.bytes != null) {
          final object = await media.importImage(
            value.bytes!,
            value.name!,
            dropPixelLimit: ExternalDropPayload.maxImagePixels,
          );
          objects.add(
            canvasKey.currentState?.placeInsertedImage(
                  object,
                  anchor: offset,
                ) ??
                object.copyWith(position: offset),
          );
        } else {
          objects.add(
            NoteObject(
              id: newId('text'),
              type: ObjectType.text,
              text: ExternalDropPayload.validateText(value.text!),
              position: offset,
              width: 330,
              height: 240,
            ),
          );
        }
      } on MediaContentFormatException catch (error) {
        failures.add('${value.name ?? '拖入内容'}：${error.message}');
      }
    }
    if (!valid()) return;
    if (objects.isEmpty && pdfPages.isEmpty) {
      if (failures.isNotEmpty) throw FormatException(failures.join('\n'));
      return;
    }
    _cancel();
    editor.insertDroppedContent(objects, pdfPages, chapters: chapters);
    final notices = [
      if (failures.isNotEmpty) '部分内容未导入：${failures.join('\n')}',
      ...outlineWarnings,
    ];
    if (mounted && notices.isNotEmpty) showNotice(context, notices.join('\n'));
  }

  Future<void> _loadRecognizer() async {
    if (_loadingRecognizer ||
        recognizer != null ||
        !featureEnabled(settings, 'smartErase')) {
      return;
    }
    if (_recognizerModel case final model?) {
      // Enabling intent after mount must also update the existing canvas.
      setState(() => recognizer = model.newSession());
      return;
    }
    _loadingRecognizer = true;
    try {
      // Mount the usable paper and tools first. Do not wait for the entrance
      // animation or an idle timeout: the first completed stroke needs intent.
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted ||
          repo.restoreEpoch != _restoreEpoch ||
          !featureEnabled(settings, 'smartErase')) {
        return;
      }
      final loaded = await (_recognizerModelLoading ??= _readRecognizerModel());
      if (mounted &&
          repo.restoreEpoch == _restoreEpoch &&
          featureEnabled(settings, 'smartErase')) {
        setState(() => recognizer = loaded.newSession());
      }
    } catch (_) {
      if (mounted) {
        setState(() => recognizer = ScribbleEraseRecognizer.disabled());
      }
    } finally {
      _loadingRecognizer = false;
    }
  }

  void _preferencesChanged() => setState(_applySettings);

  void _applySettings() {
    unawaited(_loadRecognizer());
    // The settings drawer edits the same persisted preset as the pen panel.
    // Do not replace an in-flight local brush edit with its previous snapshot.
    final values = settings;
    if (values['currentBrush'] case final Map saved
        when _activePane &&
            !_window.draft.hasPending &&
            !(_settingsVisible && _settingsBusy)) {
      final current = BrushPreset.fromJson(Map<String, dynamic>.from(saved));
      _window.brush = brush.copyWith(
        pressureEnabled: current.pressureEnabled,
        speedEnabled: current.speedEnabled,
        tiltEnabled: current.tiltEnabled,
      );
    }
    if (_activePane) _applyFingerPreference(values);
    coordinator.twoFingerUndoEnabled = values['twoFingerUndo'] != false;
    coordinator.threeFingerRedoEnabled = values['threeFingerRedo'] != false;
    coordinator.temporaryEraser.enabled = values['pencilDoubleTap'] != false;
    viewport.snap.enabled = values['angleSnap'] != false;
    viewport.snap.step = (values['snapStep'] as num? ?? 15) * math.pi / 180;
  }

  void _lifecycleChanged(AppLifecycleState state) {
    if (_lifecycleActive) {
      _schedulePanelWarmup();
    } else {
      _panelWarmup?.cancel();
      _panelWarmup = null;
    }
    // A split-screen sender or clipboard permission dialog can take focus
    // while the editor is visible. Invalidate transfers only when it is hidden.
    if (!_lifecycleVisible) _invalidateDrop();
    if (state != AppLifecycleState.resumed) {
      _hidePencilToolSwitch();
      unawaited(_saveInBackground());
    }
  }

  Future<void> _finishLiveEdit() async {
    final session = _liveEdit;
    session?.close();
    await session?.result;
  }

  void _cancel() {
    _invalidateDrop();
    _cancelCanvasInput();
  }

  void _cancelCanvasInput() {
    _liveEdit?.close();
    canvasKey.currentState?.cancel();
  }

  @override
  void dispose() {
    if (widget.relay case final relay? when relay.request.active) {
      relay.request.cancel();
    }
    _entryBackTimer?.cancel();
    _entryBackLayout.dispose();
    _removeLibraryEditor?.call();
    _panelWarmup?.cancel();
    _settingsWarm.dispose();
    _workspaceWarm.dispose();
    _paperWarm.dispose();
    _hydrationTimer?.cancel();
    if (_activePane) _finishPropertyExit(false);
    _positionTimer?.cancel();
    _openingWaitTimer?.cancel();
    _openingWait?.complete();
    _openingPages = null;
    _editorFocus.dispose();
    _pasteGeneration++;
    _toolSwitchGeneration++;
    _toolSwitchTimer?.cancel();
    _navigationDeletionTimer?.cancel();
    _navigationScroll.dispose();
    _liftedPage.dispose();
    unawaited(_textDrafts.flush());
    if (_activePane) unawaited(_finishToolEdit());
    unawaited(_autosave.settle());
    repo.preferences.removeListener(_preferencesChanged);
    editor.removeListener(_documentChanged);
    _dropGeneration++;
    if (_window.drag?.pane == this) _window.drag = null;
    if (_workspace == null) _window.dispose();
    coordinator.dispose();
    viewport.dispose();
    editor.dispose();
    if (widget.openingMedia == null) media.dispose();
    super.dispose();
  }

  bool get _inputInFlight =>
      coordinator.hasActiveTransaction ||
      NoteCanvasState.hasPendingEditorInput(editor);

  bool get _hasPendingChanges =>
      (widget.relay?.request.active ?? false) ||
      busy ||
      _copyPending != null ||
      _textDrafts.hasPending ||
      _autosave.hasPendingChanges ||
      editor.hasTransaction ||
      _inputInFlight;

  Future<void> _settleDocumentInput() async {
    await NoteCanvasState.settleEditorInput(editor);
    await _finishLiveEdit();
    _cancel();
  }

  Future<void> _drainDocumentWrites() async {
    if (!await _textDrafts.flush()) throw StateError('文字草稿未保存，请重试后退出');
    await _autosave.flush();
    await repo.flushOrThrow(notebookId: editor.notebook.id);
  }

  Future<void> _saveInBackground() async {
    try {
      await _withPencilInput(() async {
        if (_lifecycleActive) return;
        await _finishLiveEdit();
        if (!mounted || _lifecycleActive) return;
        _cancel();
        if (_activePane) await _finishToolEdit();
        await _drainDocumentWrites();
      });
    } catch (_) {
      // The autosave/draft retains its failure and the editor remains open.
    }
  }

  Future<void> _saveForClose() async {
    if (widget.relay != null) {
      _cancelImageRelay();
      return;
    }
    if (_libraryApplying case final applying?) await applying;
    if (busy) throw StateError('正在导入或导出，请等待完成后再关闭。');
    await _settleDocumentInput();
    // Let the platform finish recording the internal copy before disposing it.
    try {
      await _copyPending;
    } catch (_) {
      // Copy reports its own failure and does not determine save success.
    }
    final toolsSaved = !_activePane || await _finishToolEdit();
    await _drainDocumentWrites();
    if (!toolsSaved) throw StateError('工具属性未保存，请重试后关闭。');
  }

  void _applyFingerPreference(Map<String, dynamic> values) {
    final tool = InputTool.values.firstWhere(
      (tool) => tool.name == values['fingerTool'],
      orElse: () => InputTool.lasso,
    );
    if (coordinator.fingerTool != tool) coordinator.selectFingerTool(tool);
  }

  void _beforeInput() {
    _workspace?.focusPane(this);
    _liveEdit?.close();
  }

  Future<void> leave() async {
    if (!mounted || ModalRoute.isCurrentOf(context) == false) return;
    if (widget.relay != null) {
      _cancelImageRelay();
      return;
    }
    await _window.close(
      () async {
        _hidePencilToolSwitch();
        await _window.save();
        if (mounted && ModalRoute.isCurrentOf(context) != false) {
          await _closeEditorView();
        }
      },
      (_) {
        if (mounted) showNotice(context, '仍有未保存修改，请重试保存后再退出。');
      },
    );
  }

  Future<void> _closeEditorView() async {
    if (widget.relay != null) {
      _cancelImageRelay();
      return;
    }
    _window.canLeave.value = true;
    final workspace = _workspace;
    if (workspace == null || workspace.host == null || workspace.viewId == 0) {
      Navigator.pop(context);
      return;
    }
    if (!await workspace.host!.close(workspace.viewId) && mounted) {
      _window.canLeave.value = false;
      showNotice(context, '拖放结束后再关闭笔记');
    }
  }

  Future<void> openSettings() => _withPencilInput(() async {
    if (!mounted || widget.relay != null) return;
    _cancel();
    if (!await _finishToolEdit() || !mounted) return;
    // The drawer reads persisted tool settings, but not persisted notebook
    // content. Backup/restore keep their own latest-content barrier below.
    _dismissCommandPopover();
    if (_toolsOpening || _utilityVisible || _window.propertyTool != null) {
      setState(() {
        _toolsOpening = false;
        _utilityVisible = false;
        _window.propertyTool = null;
      });
    }
    // A drawer-only transition does not change the underlying canvas.
    _settingsWarm.value = true;
    _settingsVisible = true;
  });

  void _checkLibraryIdle() {
    if (!mounted ||
        busy ||
        _settingsVisible ||
        _settingsBusy ||
        _liveEdit != null ||
        _window.closing.value ||
        ModalRoute.isCurrentOf(context) == false ||
        _activeEditorCommands > 0 ||
        _window.propertyTool != null ||
        _window.commandSession != null ||
        _window.held.isNotEmpty ||
        editor.hasTransaction ||
        _inputInFlight) {
      throw const NotebookEditorBusyException();
    }
  }

  // Only the last storage write can replace this canvas. Set the existing
  // hit-test gate synchronously: a frame callback would leave a down-event race.
  void _setPublishingLibrary(bool value) {
    _publishingLibrary = value;
    if (_documentInput.currentContext?.findRenderObject()
        case final RenderAbsorbPointer input) {
      input.absorbing = busy;
    }
  }

  Future<void> _withLibraryUpdate(Future<void> Function() apply) async {
    _checkLibraryIdle();
    final completion = Completer<void>();
    _libraryApplying = completion.future;
    final repository = repo;
    VoidCallback? stopWatching;
    try {
      await _ensureNotebookComplete();
      _checkLibraryIdle();
      await _drainDocumentWrites();
      if (!mounted || repository.restoreEpoch != _restoreEpoch) {
        throw const NotebookEditorBusyException();
      }
      final before = editor.notebook;
      final revision = editor.committedRevision;
      final savedBefore =
          repository.notebook(before.id) ??
          await repository.loadNotebook(before.id);
      // The user owns input throughout preparation. If they started editing,
      // retry the original incoming batch against the newly saved revision.
      stopWatching = NotebookEditorGuard.forRepository(repository)
          .watchPublication(before.id, () {
            _checkLibraryIdle();
            if (repository.restoreEpoch != _restoreEpoch ||
                editor.committedRevision != revision ||
                _autosave.hasPendingChanges) {
              throw const NotebookEditorBusyException();
            }
            _setPublishingLibrary(true);
          });
      await apply();
      if (!mounted || !_publishingLibrary) return;
      if (repo.restoreEpoch != _restoreEpoch) {
        await _closeEditorView();
        return;
      }
      final entry = repo.catalogEntry(before.id);
      if (entry == null || entry.deletedAt != null) {
        if (_workspace?.split == true) {
          await _workspace!.removePane(before.id);
          return;
        }
        await _closeEditorView();
        return;
      }
      final after =
          repo.notebook(before.id) ?? await repo.loadNotebook(before.id);
      if (!mounted || identical(savedBefore, after)) return;
      // Catalog-only mutations keep every persisted page instance. Changes
      // from a received snapshot or a restore replace those instances.
      if (listEquals(savedBefore.pages, after.pages) &&
          (savedBefore.title != after.title ||
              savedBefore.folderId != after.folderId ||
              savedBefore.pinned != after.pinned ||
              savedBefore.favorite != after.favorite)) {
        editor.refreshLibraryMetadata(after);
        return;
      }
      if (!identical(before, after)) {
        // A page turn or pan during preparation must not be undone.
        final pageId = editor.page.id;
        final canvas = canvasKey.currentState;
        final center = canvas?.viewportSize.center(Offset.zero);
        final anchor = center == null ? null : canvas!.screenToPage(center);
        _searchGeneration++;
        _searchNotebook = null;
        _searchHits = const [];
        _searchIndex = -1;
        editor.replaceNotebook(after);
        final index = after.pages.indexWhere((page) => page.id == pageId);
        if (index >= 0) {
          editor.setPage(index);
          if (canvas != null && center != null && anchor != null) {
            final correction = center - canvas.pageToScreen(anchor);
            if (correction.distance > .001) {
              viewport.setTransform(
                translation: viewport.translation + correction,
              );
            }
          }
        }
      }
    } finally {
      stopWatching?.call();
      if (_publishingLibrary && mounted) _setPublishingLibrary(false);
      _libraryApplying = null;
      completion.complete();
    }
  }

  Future<void> _prepareLibraryOperation() => _withPencilInput(() async {
    if (!mounted) throw StateError('编辑器已关闭。');
    await _ensureNotebookComplete();
    await _window.save();
    await repo.flushOrThrow();
  });

  Future<void> _closeSettings() async {
    if (!mounted) return;
    if (_settingsBusy && repo.restoreEpoch == _restoreEpoch) return;
    _settingsVisible = false;
    if (_settingsBusy) setState(() => _settingsBusy = false);
    if (!mounted || repo.restoreEpoch == _restoreEpoch) return;
    _cancel();
    _window.canLeave.value = true;
    await WidgetsBinding.instance.endOfFrame;
    if (mounted) await _closeEditorView();
  }

  void setPencil(InputTool tool) => unawaited(_selectTool(tool, pencil: true));

  Future<void> setFinger(InputTool tool) => _selectTool(tool, pencil: false);

  Future<void> _selectTool(InputTool tool, {required bool pencil}) =>
      _withPencilInput(() {
        if (_window.propertyTool != null && _window.propertyTool != tool) {
          unawaited(_finishToolEdit());
          setState(() => _window.propertyTool = null);
        }
        final current = coordinator.temporaryEraser;
        if (pencil &&
            current.tool == tool &&
            !current.isTemporary &&
            !current.hasPendingDoubleTap) {
          return;
        }
        _applyProperties({(pencil ? 'pencilTool' : 'fingerTool'): tool.name});
      });

  final _selectionSurfaceKey = GlobalKey();
  final _selectionCommands = GlobalKey<SelectionCommandLayerState>();
  Rect? _selectionExitAnchor;
  List<NoteObject> _selectionExitObjects = const [];
  int _selectionExitRevision = 0;
  final _arrangeSource = GlobalKey();
  final _strokeColorSource = GlobalKey();
  GlobalKey _commandKey(String name) =>
      _window.commandAnchors.putIfAbsent(name, GlobalKey.new);
  Rect? _bounds(GlobalKey? key) {
    final box = key?.currentContext?.findRenderObject();
    return box is RenderBox && box.attached && box.hasSize
        ? MatrixUtils.transformRect(
            box.getTransformTo(null),
            Offset.zero & box.size,
          )
        : null;
  }

  Rect? _commandAnchor(String name) => _bounds(_window.commandAnchors[name]);
  final _toolbarHostContextKey = GlobalKey();
  BuildContext get _popoverContext =>
      _toolbarHostContextKey.currentContext ?? context;
  BuildContext? get _selectionPopoverContext =>
      _selectionSurfaceKey.currentContext;

  bool _toggleSelectionPopover(String source) {
    final host = _selectionCommands.currentState;
    if (host?.activeAnchor != _window.commandAnchors[source]) return false;
    return host?.dismiss() ?? false;
  }

  bool _selectionStillTargets(NoteObject object, int revision) {
    if (!mounted || editor.selectionRevision != revision) return false;
    final selected = editor.selectionView.objects.singleOrNull;
    return selected?.id == object.id && selected?.locked == false;
  }

  GlobalKey? _resolvePopoverAnchor(Rect rect) {
    final toolbar = _popoverToolbar;
    if (toolbar == null || !toolbar.contains(rect.center)) return null;
    for (final key in _window.commandAnchors.values.followedBy(
      _window.toolAnchors.values,
    )) {
      final bounds = _bounds(key);
      if (bounds != null && (bounds.center - rect.center).distance < 1) {
        return key;
      }
    }
    return null;
  }

  Future<Object?> _openCommandPopover(
    GlobalKey anchor,
    WidgetBuilder builder,
  ) async {
    if (widget.relay != null && (!_imageRelayActive || _relayWorking)) {
      return null;
    }
    if (_window.commandSession?.anchor == anchor) {
      final old = _window.commandSession!;
      old.close();
      return old.result;
    }
    final generation = ++_window.commandGeneration;
    if (!await _finishToolEdit() ||
        !mounted ||
        generation != _window.commandGeneration) {
      return null;
    }
    _window.commandSession?.close();
    late final ToolbarPopoverSession session;
    session = ToolbarPopoverSession(
      anchor: anchor,
      builder: builder,
      onClose: () {
        if (mounted && identical(_window.commandSession, session)) {
          setState(() => _window.commandSession = null);
        }
      },
    );
    setState(() {
      _window.propertyTool = null;
      _window.commandSession = session;
    });
    return session.result;
  }

  void _dismissCommandPopover() {
    _window.commandGeneration++;
    _window.commandSession?.close();
  }

  Axis get _popoverAxis =>
      settings['toolbarDock'] == 'left' || settings['toolbarDock'] == 'right'
      ? Axis.vertical
      : Axis.horizontal;

  Rect? get _popoverToolbar => _bounds(_window.geometry.surfaceKey);
  Future<bool> _finishToolEdit() {
    if (_window.propertyTool == InputTool.pen &&
        _window.propertyInitialBrush?.color != brush.color) {
      _window.propertyInitialBrush = brush;
      _window.rememberColor();
    }
    return _window.draft.flush();
  }

  Future<void> _closeProperties() async {
    if (_window.commandSession != null) {
      _dismissCommandPopover();
      return;
    }
    if (_window.propertyTool == null) return;
    final tool = _window.propertyTool;
    if (!await _finishToolEdit() || !mounted || _window.propertyTool != tool) {
      return;
    }
    setState(() => _window.propertyTool = null);
  }

  void _finishPropertyExit(bool closed) {
    final pending = _window.propertyExit;
    _window.propertyExit = null;
    if (pending != null && !pending.isCompleted) pending.complete(closed);
  }

  Future<bool> _closePropertiesForCommand() async {
    if (_window.propertyExit != null) return false;
    if (_window.propertyTool == null) return true;
    final exit = Completer<bool>();
    _window.propertyExit = exit;
    await _closeProperties();
    if (!mounted || _window.propertyTool != null) _finishPropertyExit(false);
    final closed = await exit.future;
    return closed && mounted && !_settingsVisible && _window.toolbarVisible;
  }

  Future<void> _toggleProperties(InputTool tool) => _withPencilInput(() async {
    if (_window.propertyTool == tool) {
      await _closeProperties();
      return;
    }
    if (!await _finishToolEdit() || !mounted) return;
    Tooltip.dismissAllToolTips();
    _cancel();
    _finishPropertyExit(false);
    setState(() {
      _dismissCommandPopover();
      _window.propertyTool = tool;
      if (_window.propertyTool == InputTool.pen) {
        _window.propertyInitialBrush = brush;
      }
      _utilityVisible = false;
      _window.toolbarVisible = true;
    });
  });

  void _applyProperties(Map<String, dynamic> patch) {
    _cancel();
    _window.draft.edit(patch);
    if (patch['fingerTool'] != null) {
      _applyFingerPreference(settings);
      _dismissCommandPopover();
    }
    if (patch['pencilTool'] != null) {
      coordinator.selectPencilTool(
        InputTool.values.byName(patch['pencilTool']),
      );
    } else {
      setState(() {});
    }
  }

  void _updateBrush(BrushPreset value) {
    setState(() => _window.brush = value);
    for (final other in _workspace?.editors ?? const <_EditorScreenState>[]) {
      if (other != this) other.setState(() {});
    }
  }

  Future<void> changeBrush([BrushPreset? value]) {
    if (value == null) return _toggleProperties(InputTool.pen);
    return _withPencilInput(() {
      _cancel();
      _updateBrush(value);
      _window.draft.edit({'currentBrush': value.toJson()});
    });
  }

  Future<void> changeEraser() async => _toggleProperties(InputTool.eraser);

  Widget? _toolProperties() {
    if (_window.commandSession != null) {
      return _window.commandSession!.content();
    }
    final tool = _window.propertyTool;
    if (tool == null) return null;
    if (tool == InputTool.pen) {
      return BrushProperties(
        key: const ValueKey('inline-pen-properties'),
        inline: true,
        initial: _window.propertyInitialBrush ?? brush,
        current: brush,
        recentColors: List.of(_window.recentColors),
        presetsMenu: _brushPresetsMenu(),
        onChanged: (value) => changeBrush(value),
        onClose: _closeProperties,
      );
    }
    return ToolProperties(
      key: ValueKey('inline-${tool.name}-properties'),
      tool: tool,
      settings: settings,
      pencil: coordinator.pencilTool,
      finger: coordinator.fingerTool,
      onChanged: (patch) => _afterPencilInput(() => _applyProperties(patch)),
      onClose: _closeProperties,
    );
  }

  Future<void> savePreset() async {
    if (!await _closePropertiesForCommand()) return;
    if (!mounted || _window.draft.failed) return;
    final name = await requestText(
      _popoverContext,
      '保存常用笔刷',
      value: brushNames[brush.kind]!,
      anchor: _bounds(_window.toolAnchors[InputTool.pen]),
      axis: _popoverAxis,
      toolbar: _popoverToolbar,
    );
    if (name == null || !mounted) return;
    final presets = List<Map<String, dynamic>>.from(
      (settings['brushPresets'] as List? ?? []).map(
        (e) => Map<String, dynamic>.from(e as Map),
      ),
    );
    if (presets.length >= 64) {
      showNotice(context, '最多保存 64 个笔刷预设，请先在管理面板中删除不需要的预设。');
      return;
    }
    presets.add({...brush.toJson(), 'name': name});
    await guarded(context, () => repo.saveSettings({'brushPresets': presets}));
  }

  Future<void> managePresets() => _withPencilInput(() async {
    _cancel();
    if (!await _closePropertiesForCommand()) return;
    if (!mounted || _window.draft.failed) return;
    final result = await showBrushPresetsDialog(
      _popoverContext,
      settings,
      anchor: _bounds(_window.toolAnchors[InputTool.pen]),
      axis: _popoverAxis,
      toolbar: _popoverToolbar,
    );
    if (result != null && mounted) {
      await guarded(context, () => repo.saveSettings(result));
    }
  });

  late final _textDrafts = _TextDrafts(repo, widget.notebook.id, _restoreEpoch);

  Future<void> addText({NoteObject? existing}) => _withPencilInput(() async {
    if (existing != null && _toggleSelectionPopover('edit-text')) return;
    _cancel();
    if (existing == null &&
        _window.commandSession?.anchor ==
            _window.commandAnchors['insert-text']) {
      _dismissCommandPopover();
      return;
    }
    final origin = existing == null
        ? _popoverContext
        : _selectionPopoverContext;
    final revision = editor.selectionRevision;
    if (origin == null) return;
    final key = (editor.page.id, existing?.id);
    final generation = _window.commandGeneration;
    try {
      await _textDrafts.load(() => editor.notebook);
    } catch (_) {
      if (mounted) showNotice(context, '无法读取文字草稿，请重试');
      return;
    }
    if (!mounted ||
        !_textDrafts.loaded ||
        editor.page.id != key.$1 ||
        generation != _window.commandGeneration) {
      return;
    }
    if (!origin.mounted) return;
    final draft = _textDrafts.values.putIfAbsent(
      key,
      () => TextDialogDraft(existing)..onChanged = _textDrafts.changed,
    );
    final value = await showTextDialog(
      origin,
      draft: draft,
      object: existing,
      anchor: _commandAnchor(existing == null ? 'insert-text' : 'edit-text'),
      axis: existing == null ? _popoverAxis : Axis.horizontal,
      toolbar: existing == null
          ? _popoverToolbar
          : _bounds(_selectionSurfaceKey),
    );
    if (draft.discarded ||
        (value == null && draft.value.text.isEmpty && existing == null)) {
      _textDrafts.values.remove(key);
    }
    if (value == null) {
      _textDrafts.changed();
      await _textDrafts.flush();
      return;
    }
    if (!mounted || editor.page.id != key.$1) return;
    if (existing == null) {
      editor.addObject(value, select: true);
    } else if (_selectionStillTargets(existing, revision)) {
      editor.updateObject(value, label: '编辑文字');
    } else {
      return;
    }
    _textDrafts.values.remove(key);
    _textDrafts.changed();
    await _textDrafts.flush();
    if (!mounted) return;
    setPencil(InputTool.move);
  });

  void addShape(ShapeKind kind) => _afterPencilInput(() {
    _cancel();
    final screen =
        canvasKey.currentState?.viewportSize.center(Offset.zero) ??
        const Offset(300, 300);
    final pagePoint =
        canvasKey.currentState?.screenToPage(screen) ??
        editor.page.size.center(Offset.zero);
    final center = Offset(
      pagePoint.dx.clamp(90.0, math.max(90.0, editor.page.width - 90)),
      pagePoint.dy.clamp(70.0, math.max(70.0, editor.page.height - 70)),
    );
    final w = kind == ShapeKind.circle ? 140.0 : 180.0,
        h = kind == ShapeKind.line || kind == ShapeKind.arrow ? 0.01 : 140.0;
    editor.addObject(
      NoteObject(
        id: newId('shape'),
        type: ObjectType.shape,
        shape: kind,
        position: center - Offset(w / 2, h / 2),
        width: w,
        height: h,
        color: brush.color,
        strokeWidth: brush.width,
      ),
      select: true,
    );
    setPencil(InputTool.move);
  });

  Future<void> _insertImages(
    List<IncomingFile> files,
    String pageId, {
    NoteObject? replace,
    String source = 'media',
  }) async {
    final replacementTarget = replace == null
        ? null
        : editor.resolveSelectionObject(replace.id);
    void checkTarget() {
      final currentTarget = replace == null
          ? null
          : editor.resolveSelectionObject(replace.id);
      if (editor.page.id != pageId ||
          (replace != null &&
              (replacementTarget == null ||
                  currentTarget == null ||
                  currentTarget.pageId != replacementTarget.pageId ||
                  currentTarget.objectId != replacementTarget.objectId ||
                  !identical(currentTarget.object, replacementTarget.object) ||
                  currentTarget.object.type != ObjectType.image ||
                  currentTarget.object.locked))) {
        throw StateError('页面或替换目标已改变，已取消图片导入');
      }
    }

    final objects = <NoteObject>[];
    for (final file in files) {
      if (!mounted) return;
      checkTarget();
      final prepared = await prepareImageImport(file.bytes, file.name);
      if (!mounted) return;
      checkTarget();
      final origin = replace == null
          ? _popoverContext
          : _selectionPopoverContext;
      if (origin == null || !origin.mounted) return;
      final crop = await showCropDialog(
        origin,
        prepared.bytes,
        anchor: _commandAnchor(source),
        axis: replace == null ? _popoverAxis : Axis.horizontal,
        toolbar: replace == null
            ? _popoverToolbar
            : _bounds(_selectionSurfaceKey),
      );
      if (!mounted) return;
      checkTarget();
      if (crop == null) continue;
      final object = await media.importPreparedImage(prepared, crop: crop);
      if (!mounted) return;
      checkTarget();
      objects.add(object);
    }
    if (!mounted || objects.isEmpty) return;
    checkTarget();
    if (replace == null) {
      editor.addObjects(
        canvasKey.currentState?.placeInsertedImages(objects) ?? objects,
        select: true,
      );
    } else {
      final object = objects.first;
      final replacement = replace.copyWith(
        assetId: object.assetId,
        crop: object.crop,
        height: replace.width * object.height / object.width,
      );
      final targetPageId = replacementTarget!.pageId;
      final extra = objects.sublist(1);
      final sourceBounds = objectBounds(
        replacementTarget.object.copyWith(height: replacement.height),
      );
      final arranged =
          canvasKey.currentState?.placeInsertedImages(
            extra,
            pageId: targetPageId,
            replacement: sourceBounds,
          ) ??
          extra;
      editor.beginTransaction('替换图片');
      try {
        editor.updateObject(replacement, label: '替换图片');
        editor.addObjectsToPage(targetPageId, arranged);
        editor.commitTransaction();
      } catch (_) {
        editor.cancelTransaction();
        rethrow;
      }
    }
    setPencil(InputTool.move);
  }

  Future<void> pickImages({bool photos = false, NoteObject? replace}) =>
      _withPencilInput(() async {
        _cancel();
        final pageId = editor.page.id;
        await guarded(context, () async {
          final List<IncomingFile> images;
          if (photos) {
            final files = await ImagePicker().pickMultiImage();
            images = [
              for (final file in files)
                IncomingFile(bytes: await file.readAsBytes(), name: file.name),
            ];
          } else {
            images = await pickNoteFiles('image');
          }
          if (images.isEmpty) return;
          await _insertImages(
            images,
            pageId,
            replace: replace,
            source: replace == null ? 'media' : 'replace-image',
          );
        });
      });

  void copySelection({bool cut = false}) => _afterOpeningSelection(() {
    if (!editor.hasSelection) return;
    _cancel();
    cut ? editor.cutSelection() : editor.copySelection();
    if (widget.relay != null) {
      showNotice(context, cut ? '已剪切' : '已复制');
      return;
    }
    final objects = editor.clipboard.objects;
    final revision = editor.clipboard.revision;
    final text = objects.every((o) => o.type == ObjectType.text)
        ? objects.map((o) => o.text).join('\n')
        : null;
    final plain = text != null && text.isNotEmpty && text.length <= 100000
        ? text
        : null;
    final pending = _clipboardAccess.captureCopy(
      editor.clipboard,
      text: plain,
      renderPng: plain != null ? null : () => _clipboardPreview(objects),
    );
    _copyPending = pending;
    unawaited(() async {
      try {
        await pending;
        if (mounted && editor.clipboard.revision == revision) {
          showNotice(context, cut ? '已剪切' : '已复制');
        }
      } catch (error) {
        if (mounted && editor.clipboard.revision == revision) {
          showNotice(context, '系统复制未完成：$error');
        }
      } finally {
        if (identical(_copyPending, pending)) _copyPending = null;
      }
    }());
  });

  Future<Uint8List> _clipboardPreview(List<NoteObject> objects) async {
    final bounds = unionBounds(objects)?.inflate(2);
    if (bounds == null || bounds.isEmpty) throw const FormatException('选区为空');
    final previewMedia = MediaService(repo);
    try {
      final page = NotePage(
        id: 'clipboard-preview',
        width: bounds.width,
        height: bounds.height,
        objects: [
          for (final object in objects)
            object.copyWith(position: object.position - bounds.topLeft),
        ],
      );
      return await ExportService(previewMedia).renderImage(
        page,
        ExportOptions(
          format: ExportFormat.png,
          includeBackground: false,
          scale: math.min(1, 2048 / math.max(bounds.width, bounds.height)),
        ),
      );
    } finally {
      previewMedia.dispose();
    }
  }

  Future<void> pasteLatest() => _withPencilInput(() async {
    if (_pastePending || busy || _settingsVisible) return;
    _cancel();
    if (widget.relay != null) {
      editor.paste();
      return;
    }
    final pageId = editor.page.id;
    final generation = _pasteGeneration;
    var revision = editor.revision;
    final committedRevision = editor.committedRevision;
    final clipboardRevision = editor.clipboard.revision;
    final route = ModalRoute.of(context);
    final canvas = canvasKey.currentState;
    final center = canvas?.viewportSize.center(Offset.zero);
    final anchor = center == null ? null : canvas?.screenToPage(center);
    bool valid() =>
        mounted &&
        repo.restoreEpoch == _restoreEpoch &&
        (route == null || route.isCurrent) &&
        editor.page.id == pageId &&
        editor.revision == revision &&
        editor.clipboard.revision == clipboardRevision &&
        _pasteGeneration == generation &&
        !editor.hasTransaction &&
        !_inputInFlight;
    // Start the browser permission request in this gesture, before any await.
    final pending = _clipboardAccess.latest(editor.clipboard);
    setState(() => _pastePending = true);
    try {
      await guarded(context, () async {
        final choice = await pending;
        if (!valid()) return;
        if (choice.objects) {
          if (!editor.notebookComplete &&
              editor.clipboard.objects.any(
                (object) => object.crossPageId != null,
              )) {
            if (!await _completeForCommand() ||
                !mounted ||
                editor.committedRevision != committedRevision) {
              return;
            }
            revision = editor.revision;
            if (!valid()) return;
          }
          _dismissCommandPopover();
          editor.paste();
        } else if (choice.content.image case final image?) {
          final prepared = await prepareImageImport(image.bytes, image.name);
          if (!valid()) return;
          final object = await media.importPreparedImage(prepared);
          if (!valid()) return;
          _dismissCommandPopover();
          editor.addObjectsToPage(
            pageId,
            [
              canvasKey.currentState?.placeInsertedImage(
                    object,
                    anchor: anchor,
                    pageId: pageId,
                  ) ??
                  object,
            ],
            select: true,
            label: '粘贴图片',
          );
        } else if (choice.content.text?.isNotEmpty ?? false) {
          _dismissCommandPopover();
          editor.addObject(
            NoteObject(
              id: newId('text'),
              type: ObjectType.text,
              text: choice.content.text!,
              position: const Offset(60, 80),
              width: 330,
              height: 240,
            ),
            select: true,
          );
        } else if (mounted) {
          showNotice(context, '没有可粘贴的内容。');
        }
      });
    } finally {
      if (mounted) setState(() => _pastePending = false);
    }
  });

  bool _appendPending = false;
  Future<void> append(String type, {String source = 'files'}) {
    if (!mounted || widget.relay != null) return Future.value();
    final sourcePageId = editor.page.id;
    final restoreEpoch = repo.restoreEpoch;
    return _withPencilInput(() async {
      if (_appendPending) return;
      _appendPending = true;
      bool valid() =>
          mounted &&
          repo.restoreEpoch == restoreEpoch &&
          restoreEpoch == _restoreEpoch &&
          editor.page.id == sourcePageId;
      try {
        _cancel();
        if (!await _completeForCommand() || !mounted || !valid()) return;
        await guarded(context, () async {
          final files = await pickNoteFiles(type);
          if (files.isEmpty || !valid()) return;
          setState(() => busy = true);
          try {
            final paper = await importPaperFiles(
              media,
              files,
              images: type == 'image',
              valid: valid,
              crop: (bytes) async {
                setState(() => busy = false);
                final crop = await showCropDialog(
                  _popoverContext,
                  bytes,
                  anchor: _commandAnchor(source),
                  axis: _popoverAxis,
                  toolbar: _popoverToolbar,
                );
                if (valid()) setState(() => busy = true);
                return crop;
              },
            );
            if (paper == null || !valid()) return;
            editor.insertPages(
              paper.pages,
              at: editor.pageIndex + 1,
              chapters: paper.chapters,
            );
            if (mounted && paper.outlineWarning != null) {
              showNotice(context, paper.outlineWarning!);
            }
          } finally {
            if (mounted) setState(() => busy = false);
          }
        });
      } finally {
        _appendPending = false;
      }
    });
  }

  Future<void> cropImage(NoteObject object) async {
    if (_toggleSelectionPopover('crop-image')) return;
    final revision = editor.selectionRevision;
    await guarded(context, () async {
      final bytes = await media.bytes(object.assetId!);
      if (!_selectionStillTargets(object, revision)) return;
      final origin = _selectionPopoverContext;
      if (origin == null || !origin.mounted) return;
      final crop = await showCropDialog(
        origin,
        bytes,
        initial: object.crop,
        anchor: _commandAnchor('crop-image'),
        toolbar: _bounds(_selectionSurfaceKey),
      );
      if (crop == null || !_selectionStillTargets(object, revision)) return;
      final image = await media.loadImage(object.assetId!);
      if (!_selectionStillTargets(object, revision)) return;
      final current = editor.selectionView.objects.single;
      if (current.assetId != object.assetId) return;
      editor.updateObject(
        current.copyWith(
          crop: crop,
          height:
              current.width *
              image.height *
              crop.height /
              (image.width * crop.width),
        ),
        label: '裁剪图片',
      );
    });
  }

  Future<void> _openSelectionProperties([NoteObject? object]) async {
    final source = object == null
        ? _strokeColorSource
        : _commandKey('object-properties');
    final host = _selectionCommands.currentState;
    if (host?.activeAnchor == source) {
      host?.dismiss();
      return;
    }
    final origin = _selectionPopoverContext;
    final anchor = _bounds(source);
    if (origin == null || anchor == null) return;
    final toolbar = _bounds(_selectionSurfaceKey);
    if (object == null) {
      _cancel();
      await showStrokeColorProperties(
        origin,
        editor,
        anchor: anchor,
        toolbar: toolbar,
      );
    } else if (object.type == ObjectType.image) {
      _invalidateDrop();
      await showImageProperties(
        origin,
        editor,
        object,
        anchor: anchor,
        toolbar: toolbar,
      );
    } else {
      final revision = editor.selectionRevision;
      final value = await showPropertiesDialog(
        origin,
        object,
        anchor: anchor,
        toolbar: toolbar,
      );
      if (value != null && _selectionStillTargets(object, revision)) {
        editor.updateObject(value);
      }
    }
  }

  Future<void> cropBackground() async {
    if (!mounted) return;
    final page = editor.page;
    final bg = page.background;
    final restoreEpoch = repo.restoreEpoch;
    bool valid() =>
        mounted &&
        repo.restoreEpoch == restoreEpoch &&
        restoreEpoch == _restoreEpoch &&
        editor.page.id == page.id &&
        identical(editor.page.background, bg);
    if (bg.assetId == null) return;
    await guarded(context, () async {
      Uint8List bytes;
      if (bg.kind == BackgroundKind.pdf) {
        final image = await media.loadBackground(page);
        if (!valid()) return;
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        if (!valid()) return;
        bytes = data!.buffer.asUint8List();
      } else {
        bytes = await media.bytes(bg.assetId!);
        if (!valid()) return;
      }
      if (!mounted || !valid()) return;
      final crop = await showCropDialog(
        _popoverContext,
        bytes,
        initial: bg.crop,
        paperAspect: bg.kind == BackgroundKind.image
            ? page.width / page.sourceHeight
            : null,
        anchor: _commandAnchor('pages'),
        axis: _popoverAxis,
        toolbar: _popoverToolbar,
      );
      if (!valid()) return;
      if (crop != null) editor.updateBackground(bg.copyWith(crop: crop));
    });
  }

  Future<void> export({bool native = false}) => _withPencilInput(() async {
    if (!mounted || widget.relay != null) return;
    _cancel();
    if (!await _completeForCommand() || !mounted) return;
    final anchor = _commandAnchor('files');
    if (native) {
      await showFileDeliveryDialog(
        _popoverContext,
        title: '导出可编辑笔记',
        anchor: anchor,
        toolbar: _popoverToolbar,
        axis: _popoverAxis,
        prepare: (_) async {
          await _settleDocumentInput();
          if (!mounted) return null;
          setState(() => busy = true);
          try {
            await _drainDocumentWrites();
            if (!mounted || repo.restoreEpoch != _restoreEpoch) return null;
            final note = editor.notebook;
            final bytes = await repo.exportNotebookSnapshot(note);
            if (!mounted || repo.restoreEpoch != _restoreEpoch) return null;
            return PreparedNoteFile(
              filename: '${note.title}.dlnote',
              bytes: bytes,
              mimeType: 'application/octet-stream',
            );
          } finally {
            if (mounted) setState(() => busy = false);
          }
        },
      );
      return;
    }
    await showNotebookExport(
      _popoverContext,
      repo: repo,
      media: media,
      notebook: editor.notebook,
      currentPage: editor.pageIndex,
      anchor: anchor,
      axis: _popoverAxis,
      toolbar: _popoverToolbar,
      settleInput: () async {
        await _settleDocumentInput();
        if (!mounted || repo.restoreEpoch != _restoreEpoch) return null;
        return editor.notebook;
      },
    );
  });

  Future<void> exportCurrentEdits() => _withPencilInput(() async {
    if (widget.relay != null) return;
    _cancel();
    if (!mounted) return;
    await showFileDeliveryDialog(
      context,
      title: '导出当前编辑',
      prepare: (_) async {
        await _settleDocumentInput();
        if (!mounted || repo.restoreEpoch != _restoreEpoch) return null;
        final recovery = !editor.notebookComplete;
        final snapshot = recovery
            ? editor.recoverableNotebook.copyWith(
                id: newId('note'),
                title: '${editor.notebook.title}-当前页编辑恢复副本',
              )
            : editor.notebook;
        // Recovery deliberately exports memory without requiring a successful
        // save; a failing store must not prevent rescuing the current edits.
        final bytes = await repo.exportNotebookSnapshot(snapshot);
        if (!mounted || repo.restoreEpoch != _restoreEpoch) return null;
        return PreparedNoteFile(
          filename: recovery
              ? '${snapshot.title}.dlnote'
              : '${snapshot.title}-当前编辑.dlnote',
          bytes: bytes,
          mimeType: 'application/octet-stream',
        );
      },
    );
  });

  List<NoteSearchHit> _searchHits = const [];
  bool _reusablePending = false;
  NotebookKind _reusableKind = NotebookKind.template;
  Future<void> _saveReusableContent({
    required bool selection,
  }) => _withPencilInput(() async {
    if (widget.relay != null) return;
    if (_reusablePending || busy || _settingsBusy || !mounted) return;
    setState(() => _reusablePending = true);
    try {
      await guarded(context, () async {
        _cancel();
        if (selection && editor.hasOpeningProtectedSelection) {
          if (!await _completeForCommand()) return;
        }
        if (!mounted || repo.restoreEpoch != _restoreEpoch) return;
        if (selection && !editor.hasSelection) return;
        final source = editor.recoverableNotebook;
        final page = selection
            ? captureMaterialPage(editor.selectionView.objects)
            : source.pages.firstWhere((p) => p.id == editor.page.id);
        final kind = selection ? NotebookKind.material : NotebookKind.template;
        final title = await requestText(
          context,
          selection ? '保存为素材' : '保存为模板',
          value: selection
              ? '新素材'
              : '${source.title} · 第 ${editor.pageIndex + 1} 页',
        );
        if (title == null || !mounted || repo.restoreEpoch != _restoreEpoch) {
          return;
        }
        await repo.createReusableContent(
          source: source,
          page: page,
          kind: kind,
          title: title,
          expectedRestoreEpoch: _restoreEpoch,
        );
        if (!mounted) return;
        _reusableKind = kind;
        showNotice(context, selection ? '已保存素材' : '已保存模板');
      });
    } finally {
      if (mounted) setState(() => _reusablePending = false);
    }
  });

  Future<void> _insertReusableContent({
    NotebookKind? initialKind,
  }) => _withPencilInput(() async {
    if (_reusablePending || busy || _settingsBusy || !mounted) return;
    _cancel();
    final pageId = editor.page.id;
    final revision = editor.committedRevision;
    setState(() => _reusablePending = true);
    try {
      await guarded(context, () async {
        final content = await showReusableContentLibrary(
          context,
          repository: repo,
          initialKind: initialKind ?? _reusableKind,
          picking: true,
        );
        if (content == null || !mounted || repo.restoreEpoch != _restoreEpoch) {
          return;
        }
        if (!await _completeForCommand() ||
            !mounted ||
            repo.restoreEpoch != _restoreEpoch ||
            editor.page.id != pageId ||
            editor.committedRevision != revision) {
          return;
        }
        _reusableKind = content.kind;
        setState(() {
          _utilityVisible = false;
          _window.pagesVisible = false;
          _dismissCommandPopover();
          _window.propertyTool = null;
        });
        if (content.kind == NotebookKind.template) {
          editor.insertPages([
            instantiatePageTemplate(
              content,
              destinationNoteId: editor.notebook.id,
            ),
          ]);
        } else if (content.kind == NotebookKind.material) {
          final canvas = canvasKey.currentState;
          final center =
              canvas?.screenToPage(canvas.viewportSize.center(Offset.zero)) ??
              editor.page.size.center(Offset.zero);
          editor.insertMaterial(
            content.pages.single.objects,
            center: Offset(
              center.dx.clamp(0, editor.page.width),
              center.dy.clamp(0, editor.page.height),
            ),
          );
          setPencil(InputTool.move);
        }
      });
    } finally {
      if (mounted) setState(() => _reusablePending = false);
    }
  });

  final _editorFocus = FocusNode(debugLabel: 'Editor shortcuts');
  int _searchIndex = -1;
  Notebook? _searchNotebook;
  String _searchQuery = '';
  int _searchGeneration = 0;
  NoteSearchHit? get _searchHit =>
      identical(_searchNotebook, editor.notebook) &&
          _searchIndex >= 0 &&
          _searchIndex < _searchHits.length
      ? _searchHits[_searchIndex]
      : null;

  void _revealSearchHit(int index) {
    if (!mounted ||
        index < 0 ||
        index >= _searchHits.length ||
        !identical(_searchNotebook, editor.notebook)) {
      return;
    }
    final hit = _searchHits[index];
    final page = editor.notebook.pages.indexWhere((p) => p.id == hit.pageId);
    if (page < 0) return;
    _cancel();
    editor.setPage(page);
    setState(() => _searchIndex = index);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _searchHit != hit) return;
      final bounds = hit.bounds;
      if (bounds != null) canvasKey.currentState?.revealPageRect(bounds);
    });
  }

  Future<void> _completeSearch(String query, NoteSearchHit selected) async {
    final generation = ++_searchGeneration;
    if (!await _completeForCommand() || !mounted) return;
    final snapshot = editor.notebook;
    bool active() =>
        mounted &&
        generation == _searchGeneration &&
        identical(editor.notebook, snapshot);
    final hits = <NoteSearchHit>[];
    var located = false;
    await for (final update in NoteSearch(
      repo,
      media,
    ).notebook(snapshot, query, shouldContinue: active)) {
      if (!active()) return;
      hits.addAll(update.hits);
      final currentHit = _searchQuery == query ? _searchHit : null;
      final preferred = currentHit ?? selected;
      final index = hits.indexWhere((hit) => hit.sameLocation(preferred));
      if (index < 0) continue;
      setState(() {
        _searchQuery = query;
        _searchHits = List.unmodifiable(hits);
        _searchNotebook = snapshot;
        _searchIndex = index;
      });
      if (!located && currentHit == null) _revealSearchHit(index);
      located = true;
    }
    if (!active()) return;
    if (!located) {
      if (selected.source != NoteSearchSource.title) {
        showNotice(context, '匹配内容已更改，请重新搜索');
      }
      return;
    }
  }

  Future<void> search() async {
    if (!mounted) return;
    final query = await requestText(
      _popoverContext,
      '查找内容',
      value: _searchQuery,
      hint: '文字或 PDF 关键词',
      anchor: _commandAnchor('pages'),
      axis: _popoverAxis,
      toolbar: _popoverToolbar,
    );
    if (query == null ||
        query.trim().isEmpty ||
        !mounted ||
        !await _completeForCommand()) {
      return;
    }
    if (!mounted) return;
    final snapshot = editor.notebook;
    final result = await showNoteDialog<(List<NoteSearchHit>, int)>(
      context: _popoverContext,
      anchor: _commandAnchor('pages'),
      axis: _popoverAxis,
      toolbar: _popoverToolbar,
      builder: (dialogContext) => NoteDialog(
        title: '查找结果',
        width: 520,
        scrollContent: false,
        content: SizedBox(
          height: math.min(420, MediaQuery.sizeOf(dialogContext).height * .58),
          child: NoteSearchResults(
            query: query,
            identity: snapshot,
            showNotebook: false,
            search: (active) => NoteSearch(repo, media).notebook(
              snapshot,
              query,
              shouldContinue: () =>
                  active() && mounted && identical(editor.notebook, snapshot),
            ),
            onSelected: (hits, index) =>
                closeToolbarPopover(dialogContext, (hits, index)),
          ),
        ),
      ),
    );
    if (!mounted || result == null || !identical(editor.notebook, snapshot)) {
      return;
    }
    setState(() {
      _searchHits = result.$1;
      _searchNotebook = snapshot;
      _searchQuery = query;
    });
    _revealSearchHit(result.$2);
    // A result may be chosen while later pages are still streaming. Finish the
    // same snapshot so previous/next includes those later matches as well.
    unawaited(_completeSearch(query, result.$1[result.$2]));
  }

  Widget _searchNavigation() => ConstrainedBox(
    constraints: const BoxConstraints(maxWidth: 320),
    child: _panel(
      Material(
        color: Colors.transparent,
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                tooltip: '重新搜索',
                onPressed: search,
                icon: const Icon(LucideIcons.search),
              ),
              Text('${_searchIndex + 1} / ${_searchHits.length}'),
              IconButton(
                tooltip: '上一个匹配',
                onPressed: _searchIndex > 0
                    ? () => _revealSearchHit(_searchIndex - 1)
                    : null,
                icon: const Icon(LucideIcons.chevronUp),
              ),
              IconButton(
                tooltip: '下一个匹配',
                onPressed: _searchIndex + 1 < _searchHits.length
                    ? () => _revealSearchHit(_searchIndex + 1)
                    : null,
                icon: const Icon(LucideIcons.chevronDown),
              ),
              IconButton(
                tooltip: '关闭搜索定位',
                onPressed: () => setState(() {
                  _searchGeneration++;
                  _searchHits = const [];
                  _searchIndex = -1;
                }),
                icon: const Icon(LucideIcons.x),
              ),
            ],
          ),
        ),
      ),
    ),
  );
  Future<void> pageAction(String action) {
    if (!mounted || widget.relay != null) return Future.value();
    final pageId = editor.page.id;
    final restoreEpoch = repo.restoreEpoch;
    bool valid() =>
        mounted &&
        repo.restoreEpoch == restoreEpoch &&
        restoreEpoch == _restoreEpoch &&
        editor.page.id == pageId;
    return _withPencilInput(() async {
      if (!mounted || !valid()) return;
      _cancel();
      const structuralActions = {'new', 'duplicate'};
      if (structuralActions.contains(action) && !await _completeForCommand()) {
        return;
      }
      if (!mounted || !valid()) return;
      switch (action) {
        case 'actual':
          canvasKey.currentState?.animateActualSize();
        case 'upright':
          viewport.resetRotation(
            canvasKey.currentState?.viewportSize.center(Offset.zero) ??
                Offset.zero,
          );
        case 'new':
          editor.addPage();
        case 'template':
          await _insertReusableContent(initialKind: NotebookKind.template);
        case 'duplicate':
          editor.duplicatePage();
        case 'label':
          final label = await requestText(
            context,
            '页面名称',
            value: editor.page.label,
          );
          if (!mounted || !valid()) return;
          if (label != null) {
            editor.updatePage(editor.page.copyWith(label: label));
          }
        case 'bookmark':
          editor.toggleBookmark();
        case 'pdf':
        case 'image':
          await append(action, source: 'pages');
        case 'crop':
          await cropBackground();
      }
    });
  }

  void selectionAction(String action) => _afterPencilInput(() {
    _cancel();
    switch (action) {
      case 'cut':
        copySelection(cut: true);
      case 'front':
        editor.bringToFront();
      case 'back':
        editor.sendToBack();
      case 'group':
        editor.groupSelection();
      case 'ungroup':
        editor.ungroupSelection();
      case 'left':
      case 'right':
      case 'centerX':
      case 'top':
      case 'bottom':
      case 'centerY':
        editor.alignSelection(action);
      case 'horizontal':
        editor.distributeSelection(horizontal: true);
      case 'vertical':
        editor.distributeSelection(horizontal: false);
      case 'all':
        editor.selectAll();
      case 'clear':
        editor.clearSelection();
    }
  });

  Future<void> _withPencilInput(FutureOr<void> Function() command) async {
    if (widget.relay != null && (!_imageRelayActive || _relayWorking)) return;
    if (_publishingLibrary) await _libraryApplying;
    if (!mounted) return;
    _activeEditorCommands++;
    try {
      if (NoteCanvasState.hasPendingEditorInput(editor)) {
        await NoteCanvasState.settleEditorInput(editor);
      }
      if (!mounted || repo.restoreEpoch != _restoreEpoch) return;
      final result = command();
      if (result is Future<void>) await result;
    } finally {
      _activeEditorCommands--;
    }
  }

  void _afterPencilInput(VoidCallback command) =>
      unawaited(_withPencilInput(command));

  void _afterOpeningSelection(VoidCallback command) {
    if (!editor.hasOpeningProtectedSelection) {
      _afterPencilInput(command);
      return;
    }
    final revision = editor.selectionRevision, pageId = editor.page.id;
    unawaited(
      _withPencilInput(() async {
        if (await _completeForCommand() &&
            mounted &&
            editor.selectionRevision == revision &&
            editor.page.id == pageId) {
          command();
        }
      }),
    );
  }

  bool _dismissEditorPanel() {
    if (_placingFold) {
      setState(() => _placingFold = false);
      return true;
    }
    // A selected font starts reading immediately. Its outgoing menu is no
    // longer interactive and must not swallow Escape during that transition.
    if (NoteCardMenuAnchorState.dismissActive(
      context,
      includeClosing: _readingFont == null,
    )) {
      return true;
    }
    if (_curtainVisible && !_utilityVisible && !_settingsVisible) {
      setState(() => _curtainVisible = false);
      return true;
    }
    if (_readingFont != null) {
      _exitReading();
      return true;
    }
    if (_window.propertyTool != null || _window.commandSession != null) {
      unawaited(_closeProperties());
      return true;
    }
    if (_selectionCommands.currentState?.dismiss() ?? false) return true;
    if (_settingsVisible) {
      if (!_settingsBusy) _closeSettings();
      return true;
    }
    if (_utilityVisible) {
      setState(() {
        if (_selectingPages) {
          _clearPageSelection();
        } else {
          _utilityVisible = false;
        }
      });
      return true;
    }
    if (_toolsOpening) {
      _closeTools();
      return true;
    }
    return false;
  }

  // A hovered tooltip must not consume the Escape meant for an editor panel.
  // Only the editor route itself claims the key; native/modal dialogs retain
  // their own keyboard handling.
  KeyEventResult _escape(KeyEvent event) {
    if (!_activeWindow || !_activePane || _window.closing.value) {
      return KeyEventResult.ignored;
    }
    if (!mounted ||
        event is! KeyDownEvent ||
        event.logicalKey != LogicalKeyboardKey.escape ||
        ModalRoute.of(context)?.isCurrent != true) {
      return KeyEventResult.ignored;
    }
    if (_workspace?.swap.isCompleted == false ||
        _settingsBusy ||
        busy ||
        _dismissEditorPanel()) {
      return KeyEventResult.handled;
    }
    if (editor.hasSelection ||
        coordinator.isPencilDown ||
        NoteCanvasState.hasPendingEditorInput(editor)) {
      _afterPencilInput(() {
        _cancel();
        editor.clearSelection();
      });
    } else {
      unawaited(leave());
    }
    return KeyEventResult.handled;
  }

  // Web accessibility can leave focus at the root when a command disappears.
  // Handle only otherwise-unclaimed keys on this route; text fields and other
  // focused controls retain their normal keyboard routing.
  KeyEventResult _unfocusedKey(KeyEvent event) {
    if (!mounted ||
        ModalRoute.isCurrentOf(context) != true ||
        FocusManager.instance.primaryFocus != FocusManager.instance.rootScope) {
      return KeyEventResult.ignored;
    }
    return _key(_editorFocus, event);
  }

  KeyEventResult _key(FocusNode node, KeyEvent event) {
    if (_readingFont != null ||
        _placingFold ||
        !_activeWindow ||
        !_activePane ||
        _window.closing.value) {
      return KeyEventResult.ignored;
    }
    if (event is! KeyDownEvent || ModalRoute.isCurrentOf(context) == false) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (_workspace?.swap.isCompleted == false || _settingsBusy || busy) {
      return KeyEventResult.handled;
    }
    final focusContext = FocusManager.instance.primaryFocus?.context;
    if (focusContext?.widget is EditableText ||
        focusContext?.findAncestorWidgetOfExactType<EditableText>() != null) {
      return KeyEventResult.ignored;
    }
    final control =
        HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isMetaPressed;
    VoidCallback? command;
    if (control) {
      if (key == LogicalKeyboardKey.keyZ) {
        command = HardwareKeyboard.instance.isShiftPressed
            ? editor.redo
            : editor.undo;
      } else if (key == LogicalKeyboardKey.keyY) {
        command = editor.redo;
      } else if (key == LogicalKeyboardKey.keyC) {
        command = () => copySelection();
      } else if (key == LogicalKeyboardKey.keyX) {
        command = () => copySelection(cut: true);
      } else if (key == LogicalKeyboardKey.keyV) {
        command = () => pasteLatest();
      } else if (key == LogicalKeyboardKey.keyA) {
        command = editor.selectAll;
      }
    }
    if (key == LogicalKeyboardKey.delete ||
        key == LogicalKeyboardKey.backspace) {
      command = editor.deleteSelection;
    }
    if (command != null) {
      final captured = command;
      _afterPencilInput(() {
        _cancel();
        captured();
      });
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  Future<void> _retrySave() => guarded<void>(context, () async {
    await _settleDocumentInput();
    await _ensureNotebookComplete();
    _autosave.schedule(editor.notebook);
    await _autosave.settle();
    if (mounted && saveError != null) {
      showNotice(context, '保存失败，可先导出当前编辑');
    }
  });

  Future<void> _retryOpening() =>
      guarded<void>(context, () => _ensureNotebookComplete());

  Future<void> _saveLayout(Map<String, dynamic> values) =>
      guarded<void>(context, () => repo.saveSettings(values));

  Offset? get _toolbarPosition {
    final x = settings['toolbarX'], y = settings['toolbarY'];
    if (x is! num || y is! num || !x.isFinite || !y.isFinite) return null;
    return Offset(x.toDouble().clamp(0, 1), y.toDouble().clamp(0, 1));
  }

  Future<void> _showTools() => _withPencilInput(() async {
    if (_settingsBusy) return;
    if (!await _finishToolEdit() || !mounted) return;
    _cancel();
    setState(() {
      _settingsVisible = false;
      _utilityVisible = false;
      _dismissCommandPopover();
      _window.propertyTool = null;
      _toolsOpening = !_toolsOpening;
    });
  });

  void _closeTools() {
    if (_toolsOpening) setState(() => _toolsOpening = false);
  }

  Widget _primaryToolbar() => ToolbarPopoverHost(
    resolveAnchor: _resolvePopoverAnchor,
    open: _openCommandPopover,
    activeAnchor: _window.commandSession?.anchor,
    dismiss: _dismissCommandPopover,
    child: Builder(
      key: _toolbarHostContextKey,
      builder: (context) {
        return FloatingToolbar(
          key: _window.toolbarKey,
          geometry: _window.geometry,
          collapsed: !_window.toolbarVisible,
          properties: _toolProperties(),
          editingText:
              _window.commandSession != null &&
              _window.commandSession!.anchor ==
                  _window.commandAnchors['insert-text'],
          propertyAnchorKey:
              _window.commandSession?.anchor ??
              _window.toolAnchors[_window.propertyTool],
          propertiesMaxWidth: notePanelWidth(
            context,
            _window.commandSession == null
                ? (LibraryControls.phone(context) &&
                          (_window.propertyTool == InputTool.lasso ||
                              _window.propertyTool == InputTool.move)
                      ? 300
                      : 340)
                : 680,
          ),
          propertiesMaxHeight: _window.commandSession == null
              ? (_window.propertyTool == InputTool.pen &&
                        _window.recentColors.isNotEmpty
                    ? 596
                    : 520)
              : double.infinity,
          onDismissProperties: _closeProperties,
          onPropertiesDismissed: () => _finishPropertyExit(true),
          onExpand: () => setState(() => _window.toolbarVisible = true),
          secondaryChildren: _toolsOpening ? _secondaryTools() : const [],
          position: _toolbarPosition,
          dock: settings['toolbarDock'] as String? ?? 'top',
          compact: settings['compactToolbar'] != false,
          scale: LibraryControls.phone(context)
              ? 1
              : (MediaQuery.sizeOf(context).shortestSide < 600 ? 2 / 3 : 1),
          reversed: settings['leftHanded'] == true,
          onPlacementChanged: (value) => _saveLayout({
            'toolbarX': value.position.dx,
            'toolbarY': value.position.dy,
            'toolbarDock': value.dock,
          }),
          children: [
            if (widget.relay != null) ..._imageRelayPrimaryTools(),
            ToolButton(
              compact: true,
              icon: LucideIcons.undo2,
              label: '撤销',
              onPressed: (widget.relay == null || !busy) && editor.canUndo
                  ? () => _afterPencilInput(() {
                      _cancel();
                      editor.undo();
                    })
                  : null,
            ),
            ToolButton(
              compact: true,
              icon: LucideIcons.redo2,
              label: '重做',
              onPressed: (widget.relay == null || !busy) && editor.canRedo
                  ? () => _afterPencilInput(() {
                      _cancel();
                      editor.redo();
                    })
                  : null,
            ),
            for (final tool in [
              InputTool.pen,
              InputTool.eraser,
              InputTool.lasso,
              InputTool.move,
            ])
              InputToolButton(
                key: _window.toolAnchors[tool],
                propertiesActive: tool == _window.propertyTool,
                icon: toolIcons[tool]!,
                label: toolLabels[tool]!,
                fingerSelected: coordinator.fingerTool == tool,
                pencilSelected: coordinator.pencilTool == tool,
                onSelected: (kind) {
                  if (kind == ui.PointerDeviceKind.touch) {
                    setFinger(tool);
                  } else {
                    setPencil(tool);
                  }
                },
                onLongPress: () => _toggleProperties(tool),
              ),
            IconButton(
              key: _window.brushAnchor,
              tooltip: '调笔',
              onPressed: changeBrush,
              icon: Builder(
                builder: (context) {
                  final foreground = NoteGlassSurface.foregroundOf(context);
                  return Container(
                    width: 22,
                    height: 22,
                    padding: const EdgeInsets.all(2),
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: foreground.withValues(alpha: .46),
                        width: 1.35,
                      ),
                    ),
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: Color(brush.color),
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: foreground.withValues(alpha: .28),
                          width: 0.75,
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
            if (widget.relay == null && editor.notebook.scratchpadMode)
              for (final previous in [true, false])
                ToolButton(
                  key: ValueKey(previous ? 'toolbar-previous' : 'toolbar-next'),
                  compact: true,
                  icon: previous
                      ? LucideIcons.arrowLeft
                      : LucideIcons.arrowRight,
                  label: previous ? '上一页' : '下一页',
                  onPressed: previous && _workspacePageNumber <= 1
                      ? null
                      : () => _afterPencilInput(() {
                          if (previous) {
                            _jumpWorkspacePage(
                              _workspacePageNumber - 1,
                              fromToolbar: true,
                            );
                          } else {
                            _nextPage(fromToolbar: true);
                          }
                        }),
                ),
            if (kIsWeb) const BrowserFullscreenButton(),
            ToolButton(
              compact: true,
              icon: LucideIcons.ellipsis,
              key: const ValueKey('toolbar-more'),
              label: '更多工具',
              onPressed: _showTools,
            ),
          ],
        );
      },
    ),
  );

  SelectionToolbarLayout _selectionLayout(Rect anchor) =>
      SelectionToolbarLayout(
        anchor: anchor,
        safeInsets: MediaQuery.paddingOf(context),
        geometry: _window.geometry,
        overlay: () =>
            _overlayKey.currentContext?.findRenderObject() as RenderBox?,
      );

  Widget _selectionMenu() => LayoutBuilder(
    builder: (context, constraints) {
      final objects = editor.selectionView.objects;
      final bounds = editor.selectionBounds;
      final state = canvasKey.currentState;
      if (state == null) return const SizedBox.shrink();
      if (bounds != null) {
        _selectionExitObjects = objects;
        _selectionExitRevision = editor.selectionRevision;
        _selectionExitAnchor = state.pageRectToScreen(bounds);
      }
      final anchor = _selectionExitAnchor;
      if (anchor == null) return const SizedBox.shrink();
      return SelectionCommandLayer(
        key: _selectionCommands,
        selectionRevision: editor.selectionRevision,
        sources: [
          _arrangeSource,
          _strokeColorSource,
          _commandKey('edit-text'),
          _commandKey('crop-image'),
          _commandKey('replace-image'),
          _commandKey('object-properties'),
        ],
        textSource: _commandKey('edit-text'),
        wideSources: {
          _commandKey('edit-text'),
          _commandKey('crop-image'),
          _commandKey('replace-image'),
        },
        delegate: _selectionLayout(anchor),
        bar: _selectionBar,
      );
    },
  );

  Widget _panel(Widget child, {double? reveal}) =>
      NoteGlassSurface(radius: 18, reveal: reveal, child: child);

  Widget _editorErrorContent() {
    final canRescue = _openingDirty || saveError != null;
    if (!canRescue) {
      return Wrap(
        spacing: 12,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          const Text('其余页面读取失败'),
          TextButton(onPressed: _retryOpening, child: const Text('重试读取')),
        ],
      );
    }
    final minimumInlineWidth =
        80 + 22 * MediaQuery.textScalerOf(context).scale(14);
    final error = _openingError ?? saveError!;
    // Keep native file paths and OS diagnostics available on demand.
    final detail = switch (error) {
      String text => text,
      FormatException(:final message) => message,
      StateError(:final message) => message,
      _ => null,
    };
    final message = detail == null
        ? Tooltip(message: error.toString(), child: const Text('当前修改尚未保存'))
        : Text('当前修改尚未保存\n$detail');
    final actions = <Widget>[
      TextButton(onPressed: _retrySave, child: const Text('重试保存')),
      TextButton(
        onPressed: busy ? null : exportCurrentEdits,
        child: const Text('导出当前编辑'),
      ),
    ];
    return LayoutBuilder(
      builder: (context, constraints) =>
          constraints.maxWidth >= minimumInlineWidth
          ? Row(
              children: [
                Expanded(child: message),
                ...actions,
              ],
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                message,
                const SizedBox(height: 8),
                Wrap(
                  alignment: WrapAlignment.end,
                  spacing: 8,
                  runSpacing: 4,
                  children: actions,
                ),
              ],
            ),
    );
  }

  Widget _avoidToolbarForEditorError({
    required Widget child,
  }) => Positioned.fill(
    child: AnimatedBuilder(
      animation: _window.geometry.widgetChanges,
      child: child,
      builder: (context, child) => LayoutBuilder(
        builder: (context, constraints) {
          final overlay = _safeOverlayKey.currentContext?.findRenderObject();
          final bar = overlay is RenderBox
              ? _window.geometry.boundsIn(overlay)
              : null;
          var left = 12.0, right = 12.0, top = 12.0, bottom = 12.0;
          var alignment = Alignment.topCenter;
          // During rotation the toolbar can still report its previous
          // frame. Only reserve space for its currently visible portion.
          if (bar != null && bar.overlaps(Offset.zero & constraints.biggest)) {
            if (bar.height > bar.width &&
                bar.height > constraints.maxHeight / 2) {
              if (bar.center.dx < constraints.maxWidth / 2) {
                left = bar.right + 8;
              } else {
                right = constraints.maxWidth - bar.left + 8;
              }
            } else if (bar.center.dy < constraints.maxHeight / 2) {
              top = bar.bottom + 8;
            } else {
              bottom = constraints.maxHeight - bar.top + 8;
              alignment = Alignment.bottomCenter;
            }
          }
          return Padding(
            padding: EdgeInsets.fromLTRB(
              left.clamp(0, math.max(0, constraints.maxWidth - 12)),
              top.clamp(0, math.max(0, constraints.maxHeight - 12)),
              right.clamp(0, math.max(0, constraints.maxWidth - 12)),
              bottom.clamp(0, math.max(0, constraints.maxHeight - 12)),
            ),
            child: Align(
              alignment: alignment,
              child: SingleChildScrollView(child: child),
            ),
          );
        },
      ),
    ),
  );

  Widget _tabletEntryBack() {
    if (_entryBackDismissed || _toolsOpening) {
      return const SizedBox.shrink();
    }
    // Sibling controls finish their layout after this build. Recheck once,
    // without rebuilding the editor or restarting the entry deadline.
    final obstacles = (
      editor.hasSelection ? editor.notebook : null,
      editor.hasSelection,
      saveError,
      _openingError,
      _searchHit,
      _utilityVisible,
      _window.propertyTool,
      _window.commandSession,
    );
    if (_entryBackVisible && _entryBackObstacles != obstacles) {
      _entryBackObstacles = obstacles;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _entryBackVisible) _entryBackLayout.value++;
      });
    }
    return Positioned.fill(
      child: AnimatedBuilder(
        animation: _entryBackVisible
            ? Listenable.merge([
                _window.geometry.widgetChanges,
                _entryBackLayout,
                if (editor.hasSelection) viewport,
              ])
            : kAlwaysDismissedAnimation,
        builder: (context, _) => LayoutBuilder(
          builder: (context, constraints) {
            const side = 48.0;
            var left = _entryBackPosition.dx, top = _entryBackPosition.dy;
            if (_entryBackVisible) {
              left = 12;
              top = 12;
              final overlay = _safeOverlayKey.currentContext
                  ?.findRenderObject();
              final toolbar = overlay is RenderBox
                  ? _window.geometry.boundsIn(overlay)
                  : null;
              Rect? localBounds(GlobalKey key) {
                final rect = _bounds(key);
                return rect != null && overlay is RenderBox
                    ? Rect.fromPoints(
                        overlay.globalToLocal(rect.topLeft),
                        overlay.globalToLocal(rect.bottomRight),
                      )
                    : null;
              }

              final obstacles = <Rect>[
                ?toolbar,
                if (editor.hasSelection) ?localBounds(_selectionSurfaceKey),
                if (saveError != null ||
                    _openingError != null ||
                    _searchHit != null)
                  ?localBounds(_entryBackStatusKey),
                if (_utilityVisible) ?localBounds(_entryBackUtilityKey),
              ];
              final xs = [12.0, ...obstacles.map((rect) => rect.right + 8)]
                ..sort();
              final ys = [12.0, ...obstacles.map((rect) => rect.bottom + 8)]
                ..sort();
              placement:
              for (final y in ys) {
                for (final x in xs) {
                  final candidate = Rect.fromLTWH(x, y, side, side);
                  if (candidate.right <= constraints.maxWidth &&
                      candidate.bottom <= constraints.maxHeight &&
                      obstacles.every(
                        (rect) => !rect.inflate(4).overlaps(candidate),
                      )) {
                    left = x;
                    top = y;
                    break placement;
                  }
                }
              }
              _entryBackPosition = Offset(left, top);
            }
            return Stack(
              children: [
                Positioned(
                  left: left,
                  top: top,
                  child: NotePresence(
                    visible: _entryBackVisible,
                    child: NoteGlassSurface(
                      key: _entryBackSurfaceKey,
                      radius: 14,
                      child: SizedBox.square(
                        dimension: side,
                        child: ToolButton(
                          key: const ValueKey('tablet-entry-back'),
                          icon: LucideIcons.arrowLeft,
                          label: '返回笔记库',
                          onPressed: () => unawaited(leave()),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  SettingsScreen _settingsContent() {
    final current = _settingsBody;
    if (current != null && current.capabilities == pencil.capabilities) {
      return current;
    }
    return _settingsBody = SettingsScreen(
      repository: repo,
      editorVisibility: _window.settingsVisibility,
      capabilities: pencil.capabilities,
      closeOnReplace: true,
      beforeLibraryOperation: _prepareLibraryOperation,
      onClose: _closeSettings,
      onBrushResponseChanged: (patch) {
        _updateBrush(
          brush.copyWith(
            pressureEnabled: patch['pressureEnabled'] as bool?,
            speedEnabled: patch['speedEnabled'] as bool?,
            tiltEnabled: patch['tiltEnabled'] as bool?,
          ),
        );
      },
      onBusyChanged: (value) {
        if (mounted) {
          setState(() => _settingsBusy = value);
        }
      },
    );
  }

  Widget _editorBody(Widget body) {
    final paper = Color(paperDisplayColor(editor.page.background));
    return NoteGlassBackdrop(
      color: paper,
      child: noteStatusBar(
        ThemeData.estimateBrightnessForColor(paper),
        _workspace == null ? _EditorScaffold(body: body) : body,
      ),
    );
  }

  Animation<double> get _chrome =>
      _workspace?.chrome ?? kAlwaysCompleteAnimation;

  Widget _documentArea(Widget child) {
    final font = _readingFont;
    final document = ClipRect(
      child: AbsorbPointer(
        key: _documentInput,
        absorbing: busy || (widget.relay != null && !_imageRelayActive),
        child: Stack(
          fit: StackFit.expand,
          children: [
            NotePresence(
              visible: font == null,
              maintainState: true,
              child: child,
            ),
            NotePresence(
              visible: font != null,
              child: font == null
                  ? const SizedBox.shrink()
                  : Listener(
                      onPointerDown: (_) => _beforeInput(),
                      child: MarkdownReadingView(
                        key: const ValueKey('markdown-reading-view'),
                        note: editor.notebook,
                        page: editor.page,
                        read: media.bytes,
                        font: font,
                        onFont: (value) => setState(() => _readingFont = value),
                        onCurtain: _showCurtain,
                        onClose: _exitReading,
                      ),
                    ),
            ),
            if (_workspace?.showPair == true)
              Positioned.fill(
                child: NotePresence(
                  key: const ValueKey('answer-curtain-presence'),
                  visible: _curtainVisible,
                  child: Builder(
                    builder: (context) => AnswerCurtain(
                      toolbar: _window.geometry,
                      safeInsets: _paperControlInsets(context),
                      onClose: () => setState(() => _curtainVisible = false),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
    final workspace = _workspace;
    if (workspace == null) return document;
    final pane = FadeTransition(
      opacity: workspace.swapOpacity,
      child: document,
    );
    return Builder(
      builder: (context) => Stack(
        children: [
          Positioned.fromRect(
            rect: _PaneLayout.of(context).areas[widget.notebook.id]!,
            child: pane,
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    _builtControls = _controlInputs;
    final body = _editorBody(
      Focus(
        focusNode: _editorFocus,
        autofocus: _activePane,
        onKeyEvent: _key,
        child: Stack(
          fit: StackFit.expand,
          children: [
            _documentArea(
              Stack(
                key: _overlayKey,
                fit: StackFit.expand,
                children: [
                  Positioned.fill(
                    child: MetaData(
                      metaData: 'external-drop-canvas',
                      child: _canvasDragSource(
                        NoteCanvas(
                          key: canvasKey,
                          fitBounds: widget.relay == null
                              ? null
                              : _imageFitBounds,
                          magnifierObstacles: () => [
                            ?_popoverToolbar,
                            ?_bounds(_selectionSurfaceKey),
                            ?_bounds(_entryBackSurfaceKey),
                          ],
                          transparentBackdrop:
                              _workspace != null &&
                              repo.settings[editorWindowBackgroundSettingKey]
                                  is String,
                          controlOpacity: _chrome,
                          beforeInput: _beforeInput,
                          editor: editor,
                          media: media,
                          viewport: viewport,
                          coordinator: coordinator,
                          brush: brush,
                          settings: settings,
                          recognizer: recognizer,
                          searchHit: _searchHit,
                          tracing: _tracing,
                        ),
                      ),
                    ),
                  ),
                  if (_placingFold && _activePane)
                    Positioned.fill(
                      child: _OpenPaperGesture(
                        canvasKey: canvasKey,
                        onEnd: () => setState(() => _placingFold = false),
                      ),
                    )
                  else if (editor.page.folds.isNotEmpty && _activePane)
                    _foldEdges(),
                  if (_activePane && !_placingFold)
                    Positioned.fill(
                      child: FadeTransition(
                        opacity: _chrome,
                        child: IgnorePointer(
                          ignoring:
                              !editor.hasSelection ||
                              (widget.relay != null && busy),
                          child: NotePresence(
                            visible: editor.hasSelection,
                            onDismissed: () {
                              _selectionExitAnchor = null;
                              _selectionExitObjects = const [];
                            },
                            child: AnimatedBuilder(
                              animation: viewport,
                              builder: (_, _) => _selectionMenu(),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            if (_activePane && _workspace != null)
              Positioned.fill(
                child: Builder(
                  builder: (context) => _PaneLayout.of(context).divider,
                ),
              ),
            if (_activePane)
              Positioned.fill(
                child: NotePresence(
                  visible: _readingFont == null && !_placingFold,
                  child: FadeTransition(
                    key: const ValueKey('editor-controls-fade'),
                    opacity: _chrome,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        SafeArea(
                          child: Stack(
                            key: _safeOverlayKey,
                            children: [
                              _tabletEntryBack(),
                              _avoidToolbarForEditorError(
                                child: NoteContentTransition(
                                  key: _entryBackStatusKey,
                                  duration: const Duration(milliseconds: 180),
                                  reverseDuration: const Duration(
                                    milliseconds: 120,
                                  ),
                                  curve: Curves.easeOutCubic,
                                  child:
                                      saveError == null && _openingError == null
                                      ? (_searchHit == null
                                            ? const SizedBox.shrink()
                                            : _searchNavigation())
                                      : _panel(
                                          Material(
                                            color: Colors.transparent,
                                            child: Padding(
                                              padding: const EdgeInsets.all(12),
                                              child: _editorErrorContent(),
                                            ),
                                          ),
                                        ),
                                ),
                              ),
                              if (widget.relay == null)
                                Positioned.fill(
                                  child: ValueListenableBuilder<bool>(
                                    valueListenable: _workspaceWarm,
                                    builder: (_, _, _) => _utilityPanels(),
                                  ),
                                ),
                            ],
                          ),
                        ),
                        // The toolbar uses the whole editor, including system insets.
                        _primaryToolbar(),
                        Positioned.fill(
                          child: AbsorbPointer(
                            absorbing: _settingsBusy,
                            child: NotePresence(
                              visible: _settingsBusy,
                              child: const ColoredBox(color: Color(0x22000000)),
                            ),
                          ),
                        ),
                        if (widget.relay == null)
                          Positioned.fill(
                            key: const ValueKey('settings-panel-container'),
                            child: Align(
                              alignment: Alignment.centerLeft,
                              child: ListenableBuilder(
                                listenable: Listenable.merge([
                                  _settingsWarm,
                                  _window.settingsVisibility,
                                ]),
                                builder: (_, child) => _EditorSettingsDrawer(
                                  visible: _settingsVisible,
                                  prebuilt: _settingsWarm.value,
                                  child: child!,
                                ),
                                child: SizedBox(
                                  key: const ValueKey('editor-settings-panel'),
                                  width: math.min(
                                    settingsContentMaxWidth,
                                    math.max(
                                      0,
                                      MediaQuery.sizeOf(context).width - 48,
                                    ),
                                  ),
                                  height: double.infinity,
                                  child: TapRegion(
                                    groupId: _window.settingsVisibility,
                                    onTapOutside: (_) {
                                      if (_settingsVisible &&
                                          !_settingsBusy &&
                                          ModalRoute.isCurrentOf(context) !=
                                              false) {
                                        _closeSettings();
                                      }
                                    },
                                    child: NoteGlassSurface(
                                      backgroundBlurSigma: 60,
                                      borderRadius: const BorderRadius.only(
                                        topRight: Radius.circular(24),
                                        bottomRight: Radius.circular(24),
                                      ),
                                      child: _settingsContent(),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        Positioned.fill(
                          child: AbsorbPointer(
                            absorbing: _busyValue,
                            child: NotePresence(
                              visible: _busyValue,
                              child: ColoredBox(
                                color: const Color(0x66000000),
                                child: Center(
                                  child: NoteGlassSurface(
                                    radius: 14,
                                    child: Padding(
                                      padding: const EdgeInsets.all(28),
                                      child: Column(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          CircularProgressIndicator(
                                            value: progress > 0
                                                ? progress
                                                : null,
                                          ),
                                          const SizedBox(height: 12),
                                          const Text('整理中…'),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                        Positioned.fill(
                          child: ToolSwitchNotice(
                            icon: _toolSwitchTool == null
                                ? null
                                : toolIcons[_toolSwitchTool],
                            label: _toolSwitchTool == null
                                ? ''
                                : toolLabels[_toolSwitchTool]!,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
    if (widget.relay != null) return _imageRelayGuard(body);
    return _workspace == null ? _window.guard(body) : body;
  }

  // Collapse the secondary row synchronously. Clipboard permission requests
  // must still originate inside this user gesture, not after an animation wait.
  void _runTool(VoidCallback action, {bool collapse = true}) {
    if (!_toolsOpening) return;
    if (collapse) _closeTools();
    _runPanelAction(action);
  }

  void _runUtility(VoidCallback action) {
    if (_utilityVisible) _runPanelAction(action);
  }

  void _runPanelAction(VoidCallback action) {
    final route = ModalRoute.of(context);
    _afterPencilInput(() {
      if (_activePane && (route == null || route.isCurrent)) action();
    });
  }

  Widget _brushPresetsMenu() {
    final presets = settings['brushPresets'] as List? ?? [];
    return NoteMenuButton<int>(
      key: _commandKey('presets'),
      tooltip: '常用笔刷',
      icon: const Icon(LucideIcons.bookmark),
      onSelected: (i) {
        if (i == -2) {
          managePresets();
        } else if (i == -1) {
          savePreset();
        } else {
          changeBrush(
            BrushPreset.fromJson(Map<String, dynamic>.from(presets[i] as Map)),
          );
        }
      },
      itemBuilder: (_) => [
        for (var i = 0; i < presets.length; i++)
          PopupMenuItem(
            value: i,
            child: Text(
              (presets[i] as Map)['name']?.toString() ?? '预设 ${i + 1}',
            ),
          ),
        if (widget.relay == null) ...[
          const PopupMenuItem(value: -1, child: Text('保存笔刷')),
          const PopupMenuItem(value: -2, child: Text('管理常用笔刷')),
        ],
      ],
    );
  }

  List<Widget> _secondaryTools() => [
    if (widget.relay != null) _imageRelaySaveTool(),
    if (widget.relay == null)
      ToolButton(
        icon: LucideIcons.arrowLeft,
        label: '返回笔记库',
        onPressed: () => _runTool(leave),
      ),
    NoteMenuButton<Object>(
      key: _commandKey('shape'),
      connected: true,
      axis: _popoverAxis,
      toolbarBounds: () => _popoverToolbar,
      tooltip: '插入几何图形',
      icon: const Icon(LucideIcons.triangle),
      onSelected: (value) => _runTool(
        () => value is ShapeKind ? addShape(value) : _openStudio(),
        collapse: false,
      ),
      itemBuilder: (menuContext) => [
        for (final kind in ShapeKind.values)
          PopupMenuItem(
            value: kind,
            child: noteMenuRow(
              menuContext,
              switch (kind) {
                ShapeKind.line => LucideIcons.minus,
                ShapeKind.arrow => LucideIcons.arrowUpRight,
                ShapeKind.rectangle => LucideIcons.square,
                ShapeKind.circle => LucideIcons.circle,
                ShapeKind.ellipse => LucideIcons.circleDot,
                ShapeKind.triangle => LucideIcons.triangle,
                ShapeKind.parallelogram ||
                ShapeKind.trapezoid => LucideIcons.rectangleHorizontal,
              },
              shapeNames[kind]!,
              iconTransform: switch (kind) {
                ShapeKind.parallelogram =>
                  Matrix4.identity()..setEntry(0, 1, -.35),
                ShapeKind.trapezoid =>
                  Matrix4.identity()
                    ..setEntry(3, 1, -.035)
                    ..setEntry(0, 0, .85),
                _ => null,
              },
            ),
          ),
        PopupMenuItem(
          value: 'studio',
          child: noteMenuRow(menuContext, LucideIcons.chartSpline, '动态几何'),
        ),
      ],
    ),
    ToolButton(
      label: '粘贴',
      icon: LucideIcons.clipboardPaste,
      onPressed: _pastePending
          ? null
          : () => _runTool(pasteLatest, collapse: false),
    ),
    ToolButton(
      icon: LucideIcons.type,
      key: _commandKey('insert-text'),
      label: '插入文字',
      propertiesActive:
          _window.commandSession?.anchor ==
          _window.commandAnchors['insert-text'],
      onLongPress: () => _runTool(addText, collapse: false),
      onPressed: () => _runTool(addText, collapse: false),
    ),
    NoteMenuButton<String>(
      key: _commandKey('media'),
      connected: true,
      axis: _popoverAxis,
      toolbarBounds: () => _popoverToolbar,
      tooltip: '插入媒体',
      icon: const Icon(LucideIcons.imagePlus),
      onSelected: (value) => _runTool(
        () => pickImages(photos: value == 'photos'),
        collapse: false,
      ),
      itemBuilder: (menuContext) => [
        menuContext.menuAction('file', LucideIcons.fileImage, '从文件插入图片'),
        menuContext.menuAction('photos', LucideIcons.images, '从相册插入图片'),
      ],
    ),
    if (widget.relay == null)
      NoteMenuButton<String>(
        key: _commandKey('files'),
        connected: true,
        axis: _popoverAxis,
        toolbarBounds: () => _popoverToolbar,
        tooltip: '文件',
        icon: const Icon(LucideIcons.folder),
        onSelected: (value) => _runTool(() {
          switch (value) {
            case 'pdf':
              append('pdf');
            case 'image':
              append('image');
            case 'export':
              export();
            case 'native':
              export(native: true);
          }
        }, collapse: false),
        itemBuilder: (menuContext) => [
          menuContext.menuAction('pdf', LucideIcons.fileText, '导入 PDF'),
          menuContext.menuAction('image', LucideIcons.imagePlus, '导入图片页'),
          menuContext.menuAction('export', LucideIcons.share2, '导出 PDF / 图片'),
          menuContext.menuAction('native', LucideIcons.download, '导出可编辑笔记'),
        ],
      ),
    if (widget.relay == null && NoteScreenshotHost.available(context))
      ToolButton(
        key: _commandKey('screenshot'),
        icon: LucideIcons.camera,
        label: '框选截图',
        onPressed: () => _runTool(
          () => _workspace?.capture() ?? NoteScreenshotHost.capture(context),
          collapse: false,
        ),
      ),
    if (widget.relay == null)
      ToolButton(
        icon: LucideIcons.squareMenu,
        key: _commandKey('pages'),
        label: '笔记与页面',
        onLongPress: _togglePageWorkspace,
        onPressed: _togglePageWorkspace,
      ),
    if (widget.relay == null && editor.notebook.scratchpadMode)
      ToolButton(
        key: _commandKey('new-page'),
        icon: LucideIcons.filePlus2,
        label: '新建页',
        onPressed: () => _runTool(() => pageAction('new'), collapse: false),
      ),
    ToolButton(
      icon: LucideIcons.eyeOff,
      label: '收起工具栏',
      onPressed: _hideToolbar,
    ),
    if (widget.relay == null)
      ToolButton(
        icon: LucideIcons.settings,
        label: '设置',
        onLongPress: () => _runTool(openSettings),
        onPressed: () => _runTool(openSettings),
      ),
  ];

  void _togglePageWorkspace() => _runTool(() {
    _dismissCommandPopover();
    setState(() => _utilityVisible = !_utilityVisible);
  }, collapse: false);

  Future<void> _setScratchpadMode(bool enabled) => _withPencilInput(() async {
    if (!await _completeForCommand() ||
        !mounted ||
        _restoreEpoch != repo.restoreEpoch) {
      return;
    }
    _cancel();
    editor.setScratchpadMode(enabled);
  });

  int _jumpRequest = 0;
  int get _workspacePageCount => editor.notebookComplete
      ? editor.notebook.pages.length
      : widget.opening!.entry.pageIds.length;
  int get _workspacePageNumber => editor.notebookComplete
      ? editor.pageIndex + 1
      : widget.opening!.entry.pageIds.indexOf(editor.page.id) + 1;

  Future<void> _nextPage({bool fromToolbar = false}) async {
    if (!editor.notebookComplete &&
        _workspacePageNumber == _workspacePageCount) {
      final current = editor.page.id;
      final request = ++_jumpRequest;
      if (!await _completeForCommand() ||
          !mounted ||
          request != _jumpRequest ||
          editor.page.id != current ||
          (!fromToolbar && !_utilityVisible) ||
          _restoreEpoch != repo.restoreEpoch) {
        return;
      }
    }
    if (_workspacePageNumber < _workspacePageCount) {
      await _jumpWorkspacePage(
        _workspacePageNumber + 1,
        fromToolbar: fromToolbar,
      );
    } else {
      await pageAction('new');
    }
  }

  Future<void> _jumpWorkspacePage(int page, {bool fromToolbar = false}) async {
    if (page < 1 || page > _workspacePageCount) return;
    final request = ++_jumpRequest;
    if (page == _workspacePageNumber) return;
    final target = editor.notebookComplete
        ? editor.notebook.pages[page - 1].id
        : widget.opening!.entry.pageIds[page - 1];
    if (!editor.notebookComplete && !await _completeForCommand()) return;
    if (!mounted ||
        (!fromToolbar && !_utilityVisible) ||
        request != _jumpRequest ||
        _restoreEpoch != repo.restoreEpoch) {
      return;
    }
    final index = editor.notebook.pages.indexWhere((p) => p.id == target);
    if (index < 0) return;
    _cancel();
    editor.setPage(index);
  }

  void _renameNotebook() => _runUtility(() async {
    final name = await requestText(
      context,
      '重命名笔记',
      value: editor.notebook.title,
    );
    if (name != null && mounted) editor.rename(name);
  });

  Future<void> _hideToolbar() => _withPencilInput(() async {
    if (!await _finishToolEdit() || !mounted) return;
    _cancel();
    setState(() {
      _dismissCommandPopover();
      _window.toolbarVisible = false;
      _toolsOpening = false;
      _utilityVisible = false;
      _window.pagesVisible = false;
      _window.propertyTool = null;
    });
  });

  Widget _bookmarkControls() => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _UtilityAction(
        icon: editor.page.bookmarked
            ? LucideIcons.bookmarkMinus
            : LucideIcons.bookmarkPlus,
        label: editor.page.bookmarked ? '移除当前页书签' : '添加当前页书签',
        selected: editor.page.bookmarked,
        onPressed: () => _runUtility(() => pageAction('bookmark')),
      ),
      if (editor.notebookComplete)
        for (var i = 0; i < editor.notebook.pages.length; i++)
          if (editor.notebook.pages[i].bookmarked)
            _UtilityAction(
              icon: LucideIcons.bookmark,
              label:
                  '${i + 1} · ${editor.notebook.pages[i].label.isEmpty ? '第 ${i + 1} 页' : editor.notebook.pages[i].label}',
              selected: editor.pageIndex == i,
              onPressed: () => _runUtility(() {
                _cancel();
                editor.setPage(i);
              }),
            ),
    ],
  );

  Future<void> _choosePaperImage(String source) => _withPencilInput(() async {
    _cancel();
    final scope = _paperScope;
    final id = editor.page.id;
    final revision = editor.committedRevision;
    bool valid() =>
        mounted &&
        _activePane &&
        repo.restoreEpoch == _restoreEpoch &&
        editor.page.id == id &&
        editor.committedRevision == revision &&
        scope == _paperScope;
    if (scope == PaperStyleScope.newPages ||
        !await _completeForCommand() ||
        !mounted ||
        !valid()) {
      return;
    }
    await guarded(context, () async {
      final all = scope == PaperStyleScope.allPages;
      final targets = all ? editor.notebook.pages : [editor.page];
      if (targets.any((p) => p.background.assetId != null)) {
        if (!await confirmAction(
              context,
              '替换页面底稿？',
              '替换所选页面的底稿，保留笔迹和图片对象。可通过撤销恢复。',
            ) ||
            !valid()) {
          return;
        }
      }
      Uint8List bytes;
      String name;
      if (source == 'photos') {
        final photo = await ImagePicker().pickImage(
          source: ImageSource.gallery,
        );
        if (photo == null || !valid()) return;
        bytes = await photo.readAsBytes();
        name = photo.name;
      } else {
        final files = await pickNoteFiles('image', multiple: false);
        if (files.isEmpty || !valid()) return;
        bytes = files.single.bytes;
        name = files.single.name;
      }
      final prepared = await prepareImageImport(bytes, name);
      if (!mounted || !valid()) return;
      final crop = await showCropDialog(
        _popoverContext,
        prepared.bytes,
        paperAspect: editor.page.width / editor.page.sourceHeight,
        anchor: _commandAnchor('pages'),
        axis: _popoverAxis,
        toolbar: _popoverToolbar,
      );
      if (crop == null || !valid()) return;
      final image = await media.importPreparedImage(prepared);
      if (!valid()) return;
      editor.setPaperImage(image, crop, allPages: all);
    });
  });

  Widget _paperSection() {
    // Only the disclosure changes. Keep the lazily mounted fields and palette
    // intact, and leave canvas and toolbar layout out of the animation.
    final controls = Builder(builder: (_) => _paperControls());
    return ValueListenableBuilder<bool>(
      key: const ValueKey('page-paper-section'),
      valueListenable: _paperWarm,
      child: controls,
      builder: (_, warm, fields) => StatefulBuilder(
        builder: (_, updateSection) => UtilitySection(
          icon: LucideIcons.fileSliders,
          label: '纸张样式',
          expanded: _paperExpanded,
          prebuild: warm,
          onPressed: () =>
              updateSection(() => _paperExpanded = !_paperExpanded),
          child: fields!,
        ),
      ),
    );
  }

  Widget _paperControls() => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      SettingChoice<PaperStyleScope>(
        label: '应用到',
        currentValue: _paperScope,
        valueLabel: switch (_paperScope) {
          PaperStyleScope.currentPage => '本页',
          PaperStyleScope.allPages => '整本',
          PaperStyleScope.newPages => '新页',
        },
        padding: EdgeInsets.zero,
        itemBuilder: (_) => const [
          PopupMenuItem(value: PaperStyleScope.currentPage, child: Text('当前页')),
          PopupMenuItem(value: PaperStyleScope.allPages, child: Text('整本笔记')),
          PopupMenuItem(value: PaperStyleScope.newPages, child: Text('后续新页')),
        ],
        onSelected: (scope) => setState(() => _paperScope = scope),
      ),
      if (_paperScope != PaperStyleScope.newPages) ...[
        SettingChoice<String>(
          label: '图片背景',
          isChoice: false,
          valueLabel: editor.page.background.kind == BackgroundKind.image
              ? '更换'
              : '选择',
          padding: EdgeInsets.zero,
          itemBuilder: (_) => const [
            PopupMenuItem(value: 'file', child: Text('从文件选择')),
            PopupMenuItem(value: 'photos', child: Text('从相册选择')),
          ],
          onSelected: _choosePaperImage,
        ),
        if (editor.page.background.kind == BackgroundKind.image)
          _UtilityAction(
            icon: LucideIcons.crop,
            label: '裁剪当前页背景',
            onPressed: () => _runUtility(cropBackground),
          ),
      ],
      PaperStyleControls(
        sourceKind: _paperScope == PaperStyleScope.newPages
            ? null
            : editor.page.background.kind,
        onAppearanceChanged: (style) =>
            _applyPaperStyle(style, appearanceOnly: true),
        onResize: (style) => _applyPaperStyle(style, resizeOnly: true),
        value: _paperScope == PaperStyleScope.newPages
            ? editor.notebook.newPageStyle ?? PaperStyle.fromPage(editor.page)
            : PaperStyle.fromPage(editor.page),
        onChanged: _applyPaperStyle,
      ),
    ],
  );

  Future<void> _enterReading(int font) async {
    final id = editor.page.id;
    if (!await _completeForCommand() ||
        !mounted ||
        !_activePane ||
        _workspace?.showPair != true ||
        editor.page.id != id ||
        !_utilityVisible) {
      return;
    }
    _cancel();
    setState(() {
      _utilityVisible = false;
      _readingFont = font;
    });
  }

  void _showCurtain() {
    _cancel();
    setState(() {
      _utilityVisible = false;
      _curtainVisible = true;
    });
  }

  void _exitReading() {
    setState(() => _readingFont = null);
    _editorFocus.requestFocus();
  }

  Future<void> _setPageGap(double? gap) async {
    if (!await _completeForCommand() || !mounted || !_activePane) return;
    _cancel();
    editor.setPageGap(gap);
  }

  Widget _paperBrightness() {
    final bg = editor.page.background;
    final dark = paperLightness(paperDisplayColor(bg)) < .5;
    if (!bg.kind.isDocument) {
      return _UtilityAction(
        icon: LucideIcons.sunMoon,
        label: dark ? '纸张主题 · 暗色' : '纸张主题 · 亮色',
        onPressed: () => _runUtility(editor.togglePageTheme),
      );
    }
    final pdf = bg.kind == BackgroundKind.pdf;
    return SettingChoice<bool>(
      key: ValueKey(pdf ? 'pdf-theme-choice' : 'markdown-theme-choice'),
      label: pdf ? 'PDF 亮暗' : '文稿亮暗',
      isChoice: false,
      valueLabel: pdf
          ? (bg.pdfBrightnessInverted ? '反转' : '原样')
          : (dark ? '暗色' : '亮色'),
      padding: EdgeInsets.zero,
      itemBuilder: (_) => const [
        PopupMenuItem(value: false, child: Text('翻转本页')),
        PopupMenuItem(value: true, child: Text('翻转所有页')),
      ],
      onSelected: (all) => _runUtility(() => _changeDocument(all)),
    );
  }

  Widget _pdfNotesChoice() {
    final hidden = editor.page.background.pdfNotesHidden;
    return SettingChoice<_PdfNotesAction>(
      label: 'PDF 原笔记',
      isChoice: false,
      valueLabel: hidden ? '隐藏' : '显示',
      padding: EdgeInsets.zero,
      itemBuilder: (_) => [
        PopupMenuItem(
          value: _PdfNotesAction.togglePage,
          child: Text(hidden ? '显示本页' : '隐藏本页'),
        ),
        const PopupMenuItem(
          value: _PdfNotesAction.hideAll,
          child: Text('隐藏所有页'),
        ),
        const PopupMenuItem(
          value: _PdfNotesAction.showAll,
          child: Text('显示所有页'),
        ),
        if (!hidden)
          const PopupMenuItem(
            value: _PdfNotesAction.extract,
            child: Text('提取本页笔迹'),
          ),
      ],
      onSelected: (action) => _runUtility(
        () => _changeDocument(
          action == _PdfNotesAction.hideAll ||
              action == _PdfNotesAction.showAll,
          notes: action,
        ),
      ),
    );
  }

  Future<void> _changeDocument(bool all, {_PdfNotesAction? notes}) async {
    _cancel();
    final pageId = editor.page.id;
    final bg = editor.page.background;
    bool current() =>
        mounted &&
        _activePane &&
        editor.page.id == pageId &&
        editor.page.background.assetId == bg.assetId &&
        repo.restoreEpoch == _restoreEpoch;
    if (all && !await _completeForCommand()) return;
    if (!current()) return;
    if (notes == null) {
      editor.togglePageTheme(wholeDocument: all);
      return;
    }
    if (bg.kind != BackgroundKind.pdf || bg.assetId == null) return;
    if (notes == _PdfNotesAction.showAll ||
        notes == _PdfNotesAction.togglePage && bg.pdfNotesHidden) {
      editor.setPdfNotesHidden(false, wholePdf: all);
      return;
    }

    final page = editor.page;
    final revision = editor.revision;
    void notice(String text) {
      if (current()) showNotice(context, text);
    }

    try {
      if (notes == _PdfNotesAction.extract) {
        final strokes = await compute(extractPdfInk, (
          await media.bytes(bg.assetId!),
          page.copyWith(objects: const []),
        ));
        if (!current() || editor.revision != revision) return;
        if (strokes.isEmpty) {
          notice('本页没有可单独提取的手写笔迹');
          return;
        }
        editor.updatePage(
          page.copyWith(
            background: bg.copyWith(pdfNotesHidden: true),
            objects: [...strokes, ...page.objects],
          ),
          label: '提取 PDF 笔迹',
        );
        return;
      }
      final result = await media.pdfNotes(bg.assetId!);
      if (!current() || editor.revision != revision) return;
      if (all ? result.pages.isEmpty : !result.pages.contains(bg.sourcePage)) {
        notice(all ? '这份 PDF 没有可分离的原笔记' : '本页没有可分离的原笔记');
        return;
      }
      editor.setPdfNotesHidden(true, wholePdf: all, pages: result.pages);
    } on FormatException {
      notice('无法分离这份 PDF 的笔记');
    } catch (error) {
      notice('操作未完成：$error');
    }
  }

  Future<bool> _applyPaperStyle(
    PaperStyle style, {
    bool resizeOnly = false,
    bool appearanceOnly = false,
  }) async {
    var applied = false;
    await _withPencilInput(() async {
      _cancel();
      final pageId = editor.page.id, scope = _paperScope;
      if ((resizeOnly || scope != PaperStyleScope.currentPage) &&
          !await _completeForCommand()) {
        return;
      }
      bool valid() =>
          mounted &&
          _activePane &&
          editor.page.id == pageId &&
          repo.restoreEpoch == _restoreEpoch &&
          _paperScope == scope;
      if (!mounted || !valid()) return;
      final before = editor.notebook;
      final targets = scope == PaperStyleScope.allPages
          ? before.pages
          : scope == PaperStyleScope.currentPage
          ? [editor.page]
          : <NotePage>[];
      final markdown = targets.any(
        (p) => p.background.kind == BackgroundKind.markdown,
      );
      final keepSource = appearanceOnly && markdown;
      Notebook? reflowed;
      if (resizeOnly && markdown) {
        reflowed = await guarded(
          context,
          () => media.markdown.reflow(
            before,
            Size(style.width, style.height),
            pageId: scope == PaperStyleScope.currentPage ? pageId : null,
            read: media.bytes,
          ),
        );
        if (reflowed == null || !mounted || !valid()) return;
        // Keep showing the old paper while the visible replacement glyphs are
        // drawn. The crossfade should never start from a loading placeholder.
        final visible = {pageId, ...?canvasKey.currentState?.visiblePaperIds};
        for (final page in reflowed.pages) {
          if (!visible.contains(page.id) ||
              page.background.kind != BackgroundKind.markdown) {
            continue;
          }
          try {
            await media.loadMarkdown(page);
          } catch (_) {
            // loadMarkdown records the error and the canvas can retry.
          }
          if (!mounted || !valid()) return;
        }
        if (!mounted) return;
        if (!identical(editor.notebook, before) ||
            editor.hasTransaction ||
            NoteCanvasState.hasPendingEditorInput(editor)) {
          showNotice(context, '笔记有新修改，请重新调整纸张');
          return;
        }
      } else if (!resizeOnly &&
          !keepSource &&
          targets.any((p) => p.background.assetId != null)) {
        if (!await confirmAction(
              context,
              '替换页面底稿？',
              '纸张样式将替换所选页面的底稿，保留笔迹和图片对象。可通过撤销恢复。',
            ) ||
            !valid()) {
          return;
        }
      }
      editor.applyPaperStyle(
        style,
        scope: scope,
        resizeOnly: resizeOnly,
        appearanceOnly: keepSource,
        reflowed: reflowed,
      );
      applied = true;
    });
    return applied;
  }

  Widget _utilityPanels() {
    if (_utilityVisible || _workspaceBody == null) {
      _workspaceBody = KeyedSubtree(
        key: _entryBackUtilityKey,
        child: _utilityPanel(),
      );
    }
    final content = _workspaceBody!;
    return EditorUtilityPanels(
      toolbarDock: settings['toolbarDock'] as String? ?? 'top',
      toolbarPosition: _toolbarPosition,
      toolbarGeometry: _window.geometry,
      toolbarBounds: () {
        final overlay = _safeOverlayKey.currentContext?.findRenderObject();
        return overlay is RenderBox ? _window.geometry.boundsIn(overlay) : null;
      },
      utilityVisible: _utilityVisible,
      prebuilt: _workspaceWarm.value,
      utilityBuilder: (contentInsets, reveal) => KeyedSubtree(
        key: const ValueKey('editor-utility-panel'),
        child: _panel(
          Padding(
            key: const ValueKey('page-workspace-content-inset'),
            padding: contentInsets,
            child: content,
          ),
          reveal: reveal,
        ),
      ),
    );
  }

  Widget _utilityPanel() => LayoutBuilder(
    key: const ValueKey('page-workspace-viewport'),
    builder: (context, constraints) {
      final padding = MediaQuery.sizeOf(context).shortestSide < 600
          ? 8.0
          : 12.0;
      final navigationHeight = math.max(
        0.0,
        constraints.maxHeight - 2 * padding,
      );
      return SingleChildScrollView(
        key: const ValueKey('page-workspace-scroll'),
        controller: _window.scroll,
        primary: false,
        padding: EdgeInsets.all(padding),
        child: Builder(
          builder: (context) {
            // A retained panel can rebuild without another layout pass. Read
            // the navigation numbers and their rows from the same revision.
            final numbers = editor.notebookComplete
                ? _navigationPageNumbers()
                : null;
            final foreground = NoteGlassSurface.foregroundOf(context);
            final jump = PageJumpControl(
              page: _workspacePageNumber,
              count: numbers?.last ?? _workspacePageCount,
              pageNumbers: numbers,
              onNextAtEnd: () => _runUtility(_nextPage),
              onJump: (page) => _runUtility(() => _jumpWorkspacePage(page)),
            );
            // With both toolbar columns docked, a phone may have less than
            // one row left for the page field, both arrows and navigation.
            final wrapNavigation = constraints.maxWidth - 2 * padding < 236;
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  key: const ValueKey('page-workspace-heading'),
                  children: [
                    Expanded(
                      child: Tooltip(
                        message: '重命名笔记',
                        child: TextButton(
                          key: const ValueKey('page-workspace-rename'),
                          onPressed: _renameNotebook,
                          style: TextButton.styleFrom(
                            visualDensity: VisualDensity.standard,
                            alignment: Alignment.centerLeft,
                            minimumSize: const Size(44, 44),
                            padding: EdgeInsets.zero,
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            foregroundColor: foreground,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                          child: Text(
                            editor.notebook.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.titleMedium
                                ?.copyWith(
                                  fontWeight: FontWeight.w600,
                                  color: foreground,
                                ),
                          ),
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: '关闭笔记与页面',
                      style: IconButton.styleFrom(
                        visualDensity: VisualDensity.standard,
                        minimumSize: const Size.square(44),
                        maximumSize: const Size.square(44),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      icon: const Icon(LucideIcons.x, size: 19),
                      onPressed: () => setState(() => _utilityVisible = false),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                IntrinsicHeight(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 8,
                    children: [
                      Expanded(
                        flex: 10,
                        child: PageWorkspaceButton(
                          viewportAction: true,
                          icon: LucideIcons.maximize,
                          label: '适合页面',
                          onPressed: () =>
                              _runUtility(() => canvasKey.currentState?.fit()),
                        ),
                      ),
                      Expanded(
                        flex: 12,
                        child: PageWorkspaceButton(
                          viewportAction: true,
                          icon: LucideIcons.zoomIn,
                          label: '缩放 100%',
                          tooltip: '视口 100%',
                          onPressed: () =>
                              _runUtility(() => pageAction('actual')),
                        ),
                      ),
                      Expanded(
                        flex: 10,
                        child: PageWorkspaceButton(
                          viewportAction: true,
                          icon: LucideIcons.rotateCcw,
                          label: '旋转归零',
                          tooltip: '画布归正 0°',
                          onPressed: () =>
                              _runUtility(() => pageAction('upright')),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                Divider(
                  height: MediaQuery.sizeOf(context).shortestSide < 600
                      ? 8
                      : 12,
                  indent: 4,
                  endIndent: 4,
                ),
                Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Flex(
                      key: const ValueKey('page-navigation-controls'),
                      direction: wrapNavigation
                          ? Axis.vertical
                          : Axis.horizontal,
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: wrapNavigation
                          ? CrossAxisAlignment.stretch
                          : CrossAxisAlignment.center,
                      spacing: wrapNavigation ? 8 : 0,
                      children: [
                        if (wrapNavigation) jump else Expanded(child: jump),
                        PageWorkspaceButton(
                          key: const ValueKey('page-navigation-toggle'),
                          icon: LucideIcons.panelsLeftBottom,
                          label: '页面导航',
                          selected: _window.pagesVisible,
                          onPressed: () async {
                            setState(() {
                              _window.pagesVisible = !_window.pagesVisible;
                              if (!_window.pagesVisible) _clearPageSelection();
                            });
                            if (_window.pagesVisible &&
                                !editor.notebookComplete &&
                                !await _completeForCommand() &&
                                mounted) {
                              setState(() => _window.pagesVisible = false);
                            }
                          },
                        ),
                      ],
                    ),
                    RetainedUtilityContent(
                      key: const ValueKey('page-navigation-section'),
                      expanded: _window.pagesVisible,
                      child: NoteContentTransition(
                        child: editor.notebookComplete
                            ? Column(
                                key: const ValueKey('navigation-ready'),
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  RetainedUtilityContent(
                                    expanded: _selectingPages,
                                    child: _pageSelectionActions(),
                                  ),
                                  _pages(navigationHeight, numbers!),
                                ],
                              )
                            : const Center(
                                key: ValueKey('navigation-loading'),
                                child: CircularProgressIndicator(),
                              ),
                      ),
                    ),
                    ..._paperCommands(wrapActions: wrapNavigation),
                    UtilitySection(
                      key: const ValueKey('page-bookmarks-section'),
                      icon: LucideIcons.bookmark,
                      label: '书签',
                      expanded: _bookmarksExpanded,
                      onPressed: () => setState(
                        () => _bookmarksExpanded = !_bookmarksExpanded,
                      ),
                      child: Builder(builder: (_) => _bookmarkControls()),
                    ),
                    UtilitySection(
                      key: const ValueKey('page-chapters-section'),
                      icon: LucideIcons.listTree,
                      label: '章节目录',
                      expanded: _chaptersExpanded,
                      onPressed: _toggleChapters,
                      child: ChapterOutline(
                        editor: editor,
                        pageIds: editor.notebookComplete
                            ? editor.notebook.pages
                                  .map((page) => page.id)
                                  .toList()
                            : widget.opening!.entry.pageIds,
                        beforeEdit: () async {
                          await _withPencilInput(() async {
                            _cancel();
                          });
                          return mounted && await _completeForCommand();
                        },
                        onOpen: (id) {
                          final ids = editor.notebookComplete
                              ? editor.notebook.pages
                                    .map((page) => page.id)
                                    .toList()
                              : widget.opening!.entry.pageIds;
                          final index = ids.indexOf(id);
                          if (index >= 0) {
                            _runUtility(() => _jumpWorkspacePage(index + 1));
                          }
                        },
                      ),
                    ),
                    if (_workspace != null)
                      _workspace.paneControl(
                        context,
                        () => _runUtility(
                          () => guarded(context, _workspace.openSecond),
                        ),
                      ),
                    if (_workspace?.showPair == true)
                      _UtilityAction(
                        icon: LucideIcons.blinds,
                        label: _curtainVisible ? '关闭答案幕布' : '答案幕布',
                        selected: _curtainVisible,
                        onPressed: () => _runUtility(
                          _curtainVisible
                              ? () => setState(() => _curtainVisible = false)
                              : _showCurtain,
                        ),
                      ),
                    if (_workspace?.showPair == true &&
                        editor.page.background.kind == BackgroundKind.markdown)
                      SettingChoice<int>(
                        menuKey: const ValueKey('markdown-reading-size'),
                        label: '阅读字号',
                        valueLabel: '原排版',
                        padding: EdgeInsets.zero,
                        itemBuilder: MarkdownReadingView.sizes,
                        onSelected: (value) =>
                            _runUtility(() => _enterReading(value)),
                      ),
                    _UtilityAction(
                      icon: LucideIcons.bookCopy,
                      label: '模板与素材',
                      onPressed: () => _runUtility(_insertReusableContent),
                    ),
                    _UtilityAction(
                      icon: LucideIcons.filePlus2,
                      label: '保存为模板',
                      onPressed: () => _runUtility(
                        () => _saveReusableContent(selection: false),
                      ),
                    ),
                    NotePresence(
                      visible:
                          editor.page.background.kind != BackgroundKind.image,
                      axis: Axis.vertical,
                      child: _paperBrightness(),
                    ),
                    NotePresence(
                      visible:
                          editor.page.background.kind == BackgroundKind.pdf,
                      axis: Axis.vertical,
                      child: _pdfNotesChoice(),
                    ),
                    PageGapControl(
                      gap: editor.notebook.pageGap,
                      automaticGap:
                          editor.pageLayout.joinsNext(editor.pageIndex) ||
                              (editor.pageIndex ==
                                      editor.notebook.pages.length - 1 &&
                                  editor.pageLayout.joinsNext(
                                    editor.pageIndex - 1,
                                  ))
                          ? 0
                          : 24,
                      onChanged: (gap) => _runUtility(() => _setPageGap(gap)),
                    ),
                    _paperSection(),
                    _UtilityAction(
                      icon: LucideIcons.penLine,
                      label: '重命名笔记',
                      onPressed: _renameNotebook,
                    ),
                    _UtilityAction(
                      icon: LucideIcons.search,
                      label: '搜索文字 / PDF',
                      onPressed: () => _runUtility(search),
                    ),
                    _UtilityAction(
                      icon: LucideIcons.fileText,
                      label: '导出可编辑笔记',
                      onPressed: () => _runUtility(() => export(native: true)),
                    ),
                    SwitchListTile(
                      key: const ValueKey('scratchpad-mode'),
                      title: const Text('草稿本模式'),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 10,
                      ),
                      value: editor.notebook.scratchpadMode,
                      onChanged: (enabled) =>
                          _runUtility(() => _setScratchpadMode(enabled)),
                    ),
                    _UtilityAction(
                      icon: LucideIcons.settings,
                      label: '设置',
                      onPressed: () => _runUtility(openSettings),
                    ),
                  ],
                ),
              ],
            );
          },
        ),
      );
    },
  );

  Widget _selectionPanelButton({
    required IconData icon,
    required String source,
    required String label,
    required VoidCallback? onPressed,
  }) {
    final key = _commandKey(source);
    return ToolButton(
      key: key,
      compact: true,
      icon: icon,
      label: label,
      propertiesActive:
          _selectionCommands.currentState?.highlightedAnchor == key,
      onPressed: onPressed,
      onLongPress: onPressed,
    );
  }

  Widget _selectionActionSlot(Widget child) =>
      SizedBox(width: 44, height: 48, child: Center(child: child));

  Widget _selectionActionPresence({
    required bool visible,
    required Widget child,
  }) => NotePresence(
    visible: visible,
    axis: Axis.horizontal,
    child: _selectionActionSlot(child),
  );

  Widget _selectionLockAction({required bool lock, required bool visible}) =>
      _selectionActionPresence(
        visible: visible,
        child: ToolButton(
          compact: true,
          icon: lock ? LucideIcons.lockKeyhole : LucideIcons.lockOpen,
          label: lock ? '锁定' : '解锁',
          onPressed: () => _afterOpeningSelection(() {
            _liveEdit?.close();
            editor.setSelectionLocked(lock);
          }),
        ),
      );

  Widget _selectionBar(bool sharedGlass) {
    final objects = editor.hasSelection
        ? editor.selectionView.objects
        : _selectionExitObjects;
    final revision = editor.hasSelection
        ? editor.selectionRevision
        : _selectionExitRevision;
    final one = objects.length == 1 ? objects.single : null;
    final locked = objects.every((o) => o.locked);
    final sourceLink = objects.map((o) => o.link).nonNulls.singleOrNull;
    return KeyedSubtree(
      key: _selectionSurfaceKey,
      child: NoteGlassSurface(
        key: const ValueKey('selection-toolbar-surface'),
        paintBackground: !sharedGlass,
        borderColor: sharedGlass ? Colors.transparent : null,
        child: Builder(
          builder: (context) {
            final foreground = NoteGlassSurface.foregroundOf(context);
            return IconButtonTheme(
              data: IconButtonThemeData(
                style: IconButton.styleFrom(
                  iconSize: 20,
                  minimumSize: const Size.square(32),
                  maximumSize: const Size.square(32),
                  padding: const EdgeInsets.all(6),
                  tapTargetSize: MaterialTapTargetSize.padded,
                  shape: const CircleBorder(),
                  hoverColor: foreground.withValues(alpha: .12),
                  highlightColor: foreground.withValues(alpha: .16),
                ),
              ),
              child: SizedBox(
                height: 48,
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const SizedBox(width: 28),
                      Text(
                        '已选 ${objects.length}',
                        style: Theme.of(context).textTheme.labelMedium
                            ?.copyWith(color: foreground),
                      ),
                      const SizedBox(width: 8),
                      ...<Widget>[
                        if (sourceLink != null && _workspace != null)
                          ToolButton(
                            compact: true,
                            icon: LucideIcons.bookOpen,
                            label: '查看出处',
                            onPressed: () => _followExcerpt(sourceLink),
                          ),
                        ToolButton(
                          compact: true,
                          icon: LucideIcons.copyPlus,
                          label: '创建副本',
                          onPressed: () => _afterOpeningSelection(() {
                            _cancel();
                            editor.cloneSelection();
                          }),
                        ),
                        ToolButton(
                          compact: true,
                          icon: LucideIcons.clipboardCopy,
                          label: '复制到笔记内剪贴板',
                          onPressed: copySelection,
                        ),
                        if (widget.relay == null)
                          ToolButton(
                            compact: true,
                            icon: LucideIcons.bookmarkPlus,
                            label: '保存为素材',
                            onPressed: _reusablePending
                                ? null
                                : () => _saveReusableContent(selection: true),
                          ),
                        if (widget.relay == null &&
                            objects.any((o) => o.type == ObjectType.ink))
                          ToolButton(
                            compact: true,
                            icon: LucideIcons.history,
                            label: '笔迹时光机',
                            onPressed: () => _openInkReplay(selection: true),
                          ),
                        _selectionActionPresence(
                          visible: objects.any(
                            (object) =>
                                object.type == ObjectType.ink && !object.locked,
                          ),
                          child: ToolButton(
                            key: _strokeColorSource,
                            compact: true,
                            icon: LucideIcons.palette,
                            label: '笔画改色',
                            propertiesActive:
                                _selectionCommands
                                    .currentState
                                    ?.highlightedAnchor ==
                                _strokeColorSource,
                            onPressed: () =>
                                _afterPencilInput(_openSelectionProperties),
                          ),
                        ),
                        _selectionLockAction(
                          lock: false,
                          visible: objects.any((o) => o.locked),
                        ),
                        _selectionLockAction(lock: true, visible: !locked),
                        ToolButton(
                          compact: true,
                          icon: LucideIcons.trash2,
                          label: '删除选区',
                          destructive: true,
                          onPressed: locked
                              ? null
                              : () {
                                  _liveEdit?.close();
                                  editor.deleteSelection();
                                },
                        ),
                        _selectionActionPresence(
                          visible: one?.type == ObjectType.text,
                          child: _selectionPanelButton(
                            icon: LucideIcons.notebookPen,
                            source: 'edit-text',
                            label: '编辑文字',
                            onPressed: locked
                                ? null
                                : () => addText(existing: one),
                          ),
                        ),
                        _selectionActionPresence(
                          visible: one?.type == ObjectType.image,
                          child: _selectionPanelButton(
                            icon: LucideIcons.crop,
                            source: 'crop-image',
                            label: '再次裁剪图片',
                            onPressed: locked ? null : () => cropImage(one!),
                          ),
                        ),
                        _selectionActionPresence(
                          visible: one?.type == ObjectType.image,
                          child: _selectionPanelButton(
                            icon: LucideIcons.replace,
                            source: 'replace-image',
                            label: '替换图片',
                            onPressed: locked
                                ? null
                                : () {
                                    if (!_toggleSelectionPopover(
                                      'replace-image',
                                    )) {
                                      pickImages(replace: one!);
                                    }
                                  },
                          ),
                        ),
                        _selectionActionPresence(
                          visible: one != null,
                          child: _selectionPanelButton(
                            icon: LucideIcons.slidersHorizontal,
                            source: 'object-properties',
                            label: '对象属性',
                            onPressed: locked
                                ? null
                                : () => _openSelectionProperties(one!),
                          ),
                        ),
                        _selectionActionPresence(
                          visible: objects.length > 1,
                          child: SelectionArrangeMenu(
                            controlKey: _arrangeSource,
                            toolbarBounds: () => _bounds(_selectionSurfaceKey),
                            objects: objects,
                            onSelected: (action) {
                              if (editor.selectionRevision == revision) {
                                selectionAction(action);
                              }
                            },
                          ),
                        ),
                        ToolButton(
                          compact: true,
                          icon: LucideIcons.x,
                          label: '取消选择',
                          onPressed: () {
                            _liveEdit?.close();
                            editor.clearSelection();
                          },
                        ),
                      ].map(
                        (child) => child is NotePresence
                            ? child
                            : _selectionActionSlot(child),
                      ),
                      const SizedBox(width: 6),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Future<void> _showPageMenu(
    String pageId,
    Rect bounds, {
    NoteCardMenuAnchorState? card,
  }) async {
    final pages = editor.notebook.pages;
    final sourceIndex = pages.indexWhere((page) => page.id == pageId);
    if (sourceIndex < 0) return;
    final page = pages[sourceIndex];
    final pageNumber = editor.notebookComplete
        ? sourceIndex + 1
        : widget.opening!.entry.pageIds.indexOf(pageId) + 1;
    final action = context.menuAction;
    if (card != null) _liftedPage.value = pageId;
    final value =
        await showNoteCommandMenu<String>(
          context: context,
          anchor: bounds,
          anchorIsRegion: true,
          card: card,
          label: '页面操作',
          entries: [
            action('new', LucideIcons.filePlus2, '新增页面'),
            action('template', LucideIcons.layoutGrid, '从模板新增'),
            action('duplicate', LucideIcons.copyPlus, '复制第 $pageNumber 页'),
            const PopupMenuDivider(),
            action('pdf', LucideIcons.fileText, '插入 PDF'),
            action('image', LucideIcons.fileImage, '插入图片页'),
            if (page.background.assetId != null &&
                page.background.kind != BackgroundKind.markdown)
              action('crop', LucideIcons.crop, '裁剪底稿'),
            const PopupMenuDivider(),
            action('label', LucideIcons.penLine, '重命名'),
            action('select', LucideIcons.listChecks, '多选'),
            const PopupMenuDivider(),
            action(
              'delete',
              LucideIcons.trash2,
              '删除第 $pageNumber 页',
              destructive: true,
            ),
          ],
        ).whenComplete(() {
          if (mounted && _liftedPage.value == pageId) _liftedPage.value = null;
        });
    if (value == null || !mounted) return;
    _runUtility(() async {
      final index = editor.notebook.pages.indexWhere(
        (page) => page.id == pageId,
      );
      if (index < 0) return;
      if (value == 'select') {
        setState(() {
          _selectingPages = true;
          _selectedPages = {pageId};
        });
        return;
      }
      if (value == 'delete') {
        await _deleteNotebookPages({pageId});
        return;
      }
      _cancel();
      editor.setPage(index);
      await pageAction(value);
    });
  }

  void _clearPageSelection() {
    _selectingPages = false;
    _selectedPages = const {};
  }

  void _togglePageSelection(String id) => setState(() {
    final next = {..._selectedPages};
    if (!next.remove(id)) next.add(id);
    _selectedPages = next;
  });

  Future<void> _deleteNotebookPages(Set<String> pageIds) => _withPencilInput(
    () async {
      final epoch = _restoreEpoch;
      if (!mounted || epoch != repo.restoreEpoch) return;
      _cancel();
      if (!await _completeForCommand() ||
          !mounted ||
          epoch != _restoreEpoch ||
          epoch != repo.restoreEpoch) {
        return;
      }
      final rowsBefore = _navigationRows(_navigationPageNumbers());
      final removed = editor.notebook.pages
          .where((page) => pageIds.contains(page.id))
          .toList();
      if (!editor.deletePages(pageIds)) {
        showNotice(context, '笔记至少保留一页。');
        return;
      }
      setState(() {
        _navigationDeletionOrder = rowsBefore.map((page) => page.id).toList();
        for (final page in removed) {
          _departingNavigationPages[page.id] = page;
        }
        if (_selectingPages) _clearPageSelection();
      });
      _navigationDeletionTimer?.cancel();
      // Offstage navigation may stop ticking; do not retain removed models
      // until the user reopens the panel. Visible rows remove themselves onEnd.
      _navigationDeletionTimer = Timer(const Duration(milliseconds: 252), () {
        if (mounted && _departingNavigationPages.isNotEmpty) {
          setState(() {
            _departingNavigationPages.clear();
            _navigationDeletionOrder = const [];
          });
        }
      });
    },
  );

  Widget _pageSelectionActions() => Wrap(
    spacing: 8,
    crossAxisAlignment: WrapCrossAlignment.center,
    children: [
      Text('已选 ${_selectedPages.length} 页'),
      PageWorkspaceButton(
        icon: LucideIcons.trash2,
        label: '删除',
        destructive: true,
        onPressed: _selectedPages.isEmpty
            ? null
            : () => _deleteNotebookPages(_selectedPages),
      ),
      PageWorkspaceButton(
        icon: LucideIcons.check,
        label: '完成',
        onPressed: () => setState(_clearPageSelection),
      ),
    ],
  );

  List<int> _navigationPageNumbers() {
    final numbers = <int>[
      for (final (index, page) in editor.notebook.pages.indexed)
        if (!page.isBlank) index + 1,
    ];
    return numbers.isEmpty ? [editor.pageIndex + 1] : numbers;
  }

  List<NotePage> _navigationRows(List<int> numbers) {
    final current = [
      for (final number in numbers) editor.notebook.pages[number - 1],
    ];
    if (_departingNavigationPages.isEmpty) return current;
    final liveIds = current.map((page) => page.id).toSet();
    final before = <String?, List<NotePage>>{};
    String? next;
    for (final id in _navigationDeletionOrder.reversed) {
      if (liveIds.contains(id)) {
        next = id;
      } else if (_departingNavigationPages[id] case final page?) {
        (before[next] ??= []).add(page);
      }
    }
    return [
      for (final page in current) ...[...?before[page.id]?.reversed, page],
      ...?before[null]?.reversed,
    ];
  }

  void _finishNavigationDeparture(String id) {
    if (!mounted || !_departingNavigationPages.containsKey(id)) return;
    setState(() {
      _departingNavigationPages.remove(id);
      if (_departingNavigationPages.isEmpty) {
        _navigationDeletionOrder = const [];
        _navigationDeletionTimer?.cancel();
      }
    });
  }

  Widget _pages(double navigationHeight, List<int> numbers) {
    final rows = _navigationRows(numbers);
    // Match the departing rows' animation, but size to live pages only.
    // The viewport is a ceiling, not reserved space below the last page.
    const rowPadding = 4.0;
    final rowHeight = math.min(246.0, navigationHeight);
    return AnimatedContainer(
      key: const ValueKey('page-navigation-rail'),
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeInOutCubic,
      height: math.min(navigationHeight, numbers.length * rowHeight),
      child: NotificationListener<OverscrollNotification>(
        onNotification: (notification) {
          if (notification.depth == 0 && _window.scroll.hasClients) {
            final position = _window.scroll.position;
            _window.scroll.jumpTo(
              (position.pixels + notification.overscroll).clamp(
                position.minScrollExtent,
                position.maxScrollExtent,
              ),
            );
          }
          return false;
        },
        child: ReorderableListView.builder(
          key: const ValueKey('page-navigation-list'),
          scrollController: _navigationScroll,
          primary: false,
          physics: const ClampingScrollPhysics(),
          scrollDirection: Axis.vertical,
          buildDefaultDragHandles: false,
          proxyDecorator: (child, index, animation) => Material(
            key: const ValueKey('page-drag-preview'),
            type: MaterialType.transparency,
            child: child,
          ),
          itemCount: rows.length,
          onReorderItem: (from, to) => _afterPencilInput(() {
            if (_departingNavigationPages.isNotEmpty) return;
            final pages = editor.notebook.pages;
            final fromIndex = pages.indexWhere(
              (page) => page.id == rows[from].id,
            );
            final toIndex = pages.indexWhere((page) => page.id == rows[to].id);
            if (fromIndex < 0 || toIndex < 0) return;
            _cancel();
            editor.reorderPage(fromIndex, toIndex);
          }),
          itemBuilder: (context, i) {
            final page = rows[i];
            final liveIndex = editor.notebook.pages.indexWhere(
              (p) => p.id == page.id,
            );
            final removing = liveIndex < 0;
            final number = removing ? i + 1 : liveIndex + 1;
            return TweenAnimationBuilder<double>(
              key: ValueKey(page.id),
              tween: Tween(end: removing ? 0 : 1),
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeInOutCubic,
              onEnd: () => _finishNavigationDeparture(page.id),
              builder: (_, amount, child) => ClipRect(
                child: Align(
                  alignment: Alignment.topCenter,
                  heightFactor: amount,
                  child: Opacity(
                    key: ValueKey('page-removal-opacity-${page.id}'),
                    opacity: amount,
                    child: IgnorePointer(
                      ignoring: removing || amount < 1,
                      child: ExcludeFocus(
                        excluding: removing || amount < 1,
                        child: ExcludeSemantics(
                          excluding: removing || amount < 1,
                          child: child!,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 8,
                  vertical: rowPadding,
                ),
                child: SizedBox(
                  height: math.max(0.0, rowHeight - 2 * rowPadding),
                  child: LayoutBuilder(
                    builder: (context, itemConstraints) {
                      final ratio = page.width / page.height;
                      final previewHeight = math.max(
                        0.0,
                        itemConstraints.maxHeight - 44,
                      );
                      final previewWidth = math.min(
                        itemConstraints.maxWidth,
                        previewHeight * ratio,
                      );
                      final selected = _selectingPages
                          ? _selectedPages.contains(page.id)
                          : liveIndex == editor.pageIndex;
                      final primary = Theme.of(context).colorScheme.primary;
                      final paperRadius = BorderRadius.circular(
                        math.min(6, previewWidth / 2),
                      );
                      const edge = 2.0;
                      final cornerWidth = math.min(
                        44.0,
                        math.max(0.0, previewWidth / 2 - edge),
                      );
                      final height = previewWidth / ratio;
                      final cornerHeight = math.min(
                        44.0,
                        math.max(0.0, height - edge),
                      );
                      final controlColor =
                          ThemeData.estimateBrightnessForColor(
                                Color(page.background.color),
                              ) ==
                              Brightness.dark
                          ? const Color(0xddffffff)
                          : const Color(0xdd203047);
                      final pageTitle = page.automaticBlank
                          ? '$number · 空白'
                          : '$number${page.label.isEmpty ? '' : ' · ${page.label}'}';
                      final showBookmark =
                          page.bookmarked && previewWidth >= 48;
                      return Center(
                        child: SizedBox(
                          width: previewWidth,
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              SizedBox(
                                height: height,
                                child: Stack(
                                  fit: StackFit.expand,
                                  children: [
                                    NoteCardMenuAnchor(
                                      radius: 6,
                                      child: Builder(
                                        builder: (menuContext) => PageThumbnailGesture(
                                          index: i,
                                          enabled:
                                              !_selectingPages &&
                                              _departingNavigationPages.isEmpty,
                                          onMenu: (bounds) => _showPageMenu(
                                            page.id,
                                            bounds,
                                            card: NoteCardMenuAnchor.maybeOf(
                                              menuContext,
                                            ),
                                          ),
                                          child: Semantics(
                                            key: ValueKey(
                                              'page-thumbnail-${page.id}',
                                            ),
                                            label:
                                                '第 $number 页${page.bookmarked ? '，书签' : ''}',
                                            selected: selected,
                                            button: true,
                                            child: InkWell(
                                              borderRadius: paperRadius,
                                              onTap: _selectingPages
                                                  ? () => _togglePageSelection(
                                                      page.id,
                                                    )
                                                  : () => _afterPencilInput(() {
                                                      _cancel();
                                                      editor.setPage(liveIndex);
                                                    }),
                                              child: ClipRRect(
                                                borderRadius: paperRadius,
                                                child: AnimatedContainer(
                                                  key: ValueKey(
                                                    'page-rim-${page.id}',
                                                  ),
                                                  duration: const Duration(
                                                    milliseconds: 180,
                                                  ),
                                                  curve: Curves.easeOutCubic,
                                                  foregroundDecoration:
                                                      BoxDecoration(
                                                        border: Border.all(
                                                          color: selected
                                                              ? primary
                                                              : primary
                                                                    .withValues(
                                                                      alpha:
                                                                          .44,
                                                                    ),
                                                          width: math.min(
                                                            selected
                                                                ? 2.0
                                                                : 1.0,
                                                            previewWidth / 3,
                                                          ),
                                                        ),
                                                        borderRadius:
                                                            paperRadius,
                                                      ),
                                                  child: PageThumbnail(
                                                    key: ValueKey(
                                                      'page-paper-preview-${page.id}',
                                                    ),
                                                    page: page,
                                                    media: media,
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                    Positioned(
                                      left: edge,
                                      top: edge,
                                      width: cornerWidth,
                                      height: cornerHeight,
                                      child: NotePresence(
                                        visible: _selectingPages,
                                        child: NoteSelectionCheckboxFace(
                                          key: ValueKey(
                                            'page-select-${page.id}',
                                          ),
                                          outline: controlColor,
                                          visualOffset: const Offset(-3, -6),
                                          child: Checkbox(
                                            value: selected,
                                            onChanged: (_) =>
                                                _togglePageSelection(page.id),
                                            semanticLabel: '选择第 $number 页',
                                          ),
                                        ),
                                      ),
                                    ),
                                    Positioned(
                                      right: edge,
                                      top: edge,
                                      width: cornerWidth,
                                      height: cornerHeight,
                                      child: ReorderableDragStartListener(
                                        key: ValueKey('page-grip-${page.id}'),
                                        index: i,
                                        enabled:
                                            _departingNavigationPages.isEmpty,
                                        child: MouseRegion(
                                          cursor: SystemMouseCursors.grab,
                                          child: Tooltip(
                                            message: '拖动页面',
                                            child: ColoredBox(
                                              color: Colors.transparent,
                                              child: Transform.translate(
                                                offset: const Offset(3, -6),
                                                transformHitTests: false,
                                                child: Center(
                                                  child: Icon(
                                                    LucideIcons.gripVertical,
                                                    size: 14,
                                                    color: controlColor,
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              // The lifted sheet grows into the caption area.
                              ValueListenableBuilder<String?>(
                                valueListenable: _liftedPage,
                                builder: (_, lifted, caption) =>
                                    AnimatedOpacity(
                                      opacity: lifted == page.id ? 0 : 1,
                                      duration: Duration(
                                        milliseconds: lifted == page.id
                                            ? 120
                                            : 280,
                                      ),
                                      curve: Curves.easeInCubic,
                                      child: caption,
                                    ),
                                child: ReorderableDragStartListener(
                                  key: ValueKey('page-title-drag-${page.id}'),
                                  index: i,
                                  enabled:
                                      !_selectingPages &&
                                      _departingNavigationPages.isEmpty,
                                  child: MouseRegion(
                                    cursor: _selectingPages
                                        ? MouseCursor.defer
                                        : SystemMouseCursors.grab,
                                    child: Tooltip(
                                      message: pageTitle,
                                      excludeFromSemantics: true,
                                      child: Semantics(
                                        key: ValueKey(
                                          'page-title-label-${page.id}',
                                        ),
                                        label: pageTitle,
                                        excludeSemantics: true,
                                        child: SizedBox(
                                          height: 44,
                                          child: ClipRect(
                                            child: ColoredBox(
                                              color: Colors.transparent,
                                              child: Stack(
                                                alignment: Alignment.center,
                                                children: [
                                                  Positioned(
                                                    left: 0,
                                                    child: NotePresence(
                                                      visible: showBookmark,
                                                      child: const Icon(
                                                        LucideIcons.bookmark,
                                                        size: 12,
                                                        color: accentColor,
                                                      ),
                                                    ),
                                                  ),
                                                  AnimatedPadding(
                                                    duration: const Duration(
                                                      milliseconds: 220,
                                                    ),
                                                    padding:
                                                        EdgeInsets.symmetric(
                                                          horizontal:
                                                              showBookmark
                                                              ? 14
                                                              : 0,
                                                        ),
                                                    child: Text(
                                                      pageTitle,
                                                      textAlign:
                                                          TextAlign.center,
                                                      maxLines: 1,
                                                      overflow:
                                                          TextOverflow.ellipsis,
                                                      style: const TextStyle(
                                                        fontSize: 14,
                                                      ),
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
