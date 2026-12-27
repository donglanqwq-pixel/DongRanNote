import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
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
import '../core/ink.dart' show selectionBoundsOf;
import '../core/interaction.dart';
import '../core/models.dart';
import '../core/reusable_content.dart';
import '../core/paper_appearance.dart';
import '../core/scribble.dart';
import '../core/viewport.dart';
import '../data/export_service.dart';
import 'notebook_export.dart';
import '../data/library_repository.dart';
import '../data/notebook_autosave.dart';
import '../platform/note_sync_controller.dart' show NoteSyncScope;
import '../data/note_sync_editor_guard.dart';
import '../data/media_service.dart';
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
import '../platform/browser_fullscreen.dart';
import 'app_theme.dart';
import 'common.dart';
import 'editor_clipboard_access.dart';
import 'browser_fullscreen_button.dart';
import 'note_menu.dart';
import 'note_sync_status.dart';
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
import 'settings_screen.dart';
import 'note_screenshot.dart';

part 'editor_workspace.dart';

bool _samePencilCapabilities(PencilCapabilities a, PencilCapabilities b) =>
    a.platformSupported == b.platformSupported &&
    a.doubleTap == b.doubleTap &&
    a.preferredAction == b.preferredAction &&
    a.reason == b.reason;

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
            foregroundColor: selected ? accent : foreground,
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
  });
  final LibraryRepository repository;
  final Notebook notebook;
  final NotebookOpening? opening;
  final NoteSearchHit? initialSearchHit;
  final String? initialSearchQuery;

  /// The library route owns this cache until that route is disposed.
  final MediaService? openingMedia;
  @override
  State<EditorScreen> createState() => _EditorScreenState();
}

class _EditorScreenState extends State<EditorScreen>
    with WidgetsBindingObserver {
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
  final viewport = ViewportController();
  late final InteractionCoordinator coordinator;
  late (InputTool, InputTool) _displayedTools;

  void _syncDisplayedTools() {
    final tools = (coordinator.pencilTool, coordinator.fingerTool);
    if (_displayedTools != tools) {
      _dismissCommandPopover();
      setState(() => _displayedTools = tools);
    }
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
  late final _toolbarGeometry =
      _workspace?.geometry ?? FloatingToolbarGeometry();
  Timer? _toolSwitchTimer;
  Timer? _entryBackTimer;
  bool _entryBackInitialized = false;
  bool _entryBackVisible = false, _entryBackDismissed = true;
  Offset _entryBackPosition = const Offset(12, 12);
  Object? _entryBackObstacles;
  InputTool? _toolSwitchTool;
  int _toolSwitchGeneration = 0;
  late final pencil = _workspace?.pencil ?? PencilBridge();
  StreamSubscription<void>? doubleTapSubscription;
  final nativeFiles = NativeFiles();
  late final _clipboardAccess = EditorClipboardAccess(
    read: nativeFiles.readClipboard,
    readRevision: nativeFiles.clipboardRevision,
    publish: publishClipboardSelection,
    web: kIsWeb,
    nativePublish: !kIsWeb && defaultTargetPlatform == TargetPlatform.windows,
    publishedRevision: publishedClipboardRevision,
  );
  bool _pastePending = false;
  int _pasteGeneration = 0;
  Future<void>? _copyPending;
  late final BrowserFullscreen _browserFullscreen;
  ExternalDropReceiver? _dropReceiver;
  late final BrowserNoteDragImplementation _selectionDrag;
  Offset? _browserDragOrigin;
  String? _browserDragObject;
  int? _selectionDragPointer;
  static const _shareObjectHold = Duration(seconds: 2);
  String? _dropPageId;
  Offset? _dropPoint;
  int _dropGeneration = 0;

  ScribbleEraseRecognizer? recognizer;
  bool _loadingRecognizer = false;
  BrushPreset brush = const BrushPreset();
  final _settingsVisibility = ValueNotifier(false);
  bool _settingsBusy = false;
  bool _busyValue = false, pagesVisible = false;
  final _canLeave = ValueNotifier(false);
  bool _leaving = false;
  AppLifecycleState _lifecycleState = AppLifecycleState.resumed;
  bool get _lifecycleActive => _lifecycleState == AppLifecycleState.resumed;
  bool get _lifecycleVisible =>
      _lifecycleActive || _lifecycleState == AppLifecycleState.inactive;
  VoidCallback? _dismissImageProperties;
  Future<void>? _imageProperties;
  Object? _imagePropertiesTicket;
  bool get _settingsVisible => _settingsVisibility.value;
  set _settingsVisible(bool value) {
    if (value != _settingsVisibility.value) _invalidateDrop();
    _settingsVisibility.value = value;
  }

  bool get busy => _busyValue || _publishingSync;
  set busy(bool value) {
    if (value != _busyValue) _invalidateDrop();
    _busyValue = value;
  }

  bool toolbarVisible = true;
  late final _workspaceScroll = _workspace?.scroll ?? ScrollController();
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
          !_leaving &&
          _workspace?._closing != true &&
          repo.restoreEpoch == _restoreEpoch &&
          identical(editor.notebook, source);
      final chapters = await media.recoverPdfChapters(source, active: active);
      if (!active() ||
          _syncApplying != null ||
          coordinator.hasActiveTransaction) {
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
  bool _utilityVisibleValue = false;
  bool get _utilityVisible => _utilityVisibleValue;
  set _utilityVisible(bool value) {
    if (value != _utilityVisibleValue) _invalidateDrop();
    if (!value) {
      _jumpRequest++;
      _clearPageSelection();
    }
    if (value) _workspaceWarm.value = true;
    _utilityVisibleValue = value;
  }

  Timer? _panelWarmup;
  final _settingsWarm = ValueNotifier(false);
  final _workspaceWarm = ValueNotifier(false);
  final _paperWarm = ValueNotifier(false);
  Widget? _workspaceBody;
  SettingsScreen? _settingsBody;
  Object? _workspaceBodyInputs;

  bool _toolsOpeningValue = false, _toolsActionPending = false;
  bool get _toolsOpening => _toolsOpeningValue;
  set _toolsOpening(bool value) {
    if (value != _toolsOpeningValue) {
      _invalidateDrop();
      if (!value) _dismissCommandPopover();
    }
    _toolsOpeningValue = value;
  }

  bool get _dropBlocked =>
      !_lifecycleVisible || _toolsOpening || _editorBusyOrCovered;

  bool get _editorOverlayBlocksInk => !_lifecycleActive || _editorBusyOrCovered;

  bool get _editorBusyOrCovered =>
      busy ||
      _settingsVisible ||
      _utilityVisible ||
      _settingsBusy ||
      _toolsActionPending;

  void _invalidateDrop() {
    _dropGeneration++;
    _dropPageId = null;
    _dropPoint = null;
    _pasteGeneration++;
  }

  double progress = 0;
  Object? saveError;
  String? _openingError;
  String? _appliedFingerPreference;
  late final int _restoreEpoch;
  late final NotebookAutosave _autosave;
  VoidCallback? _removeSyncEditor;
  Future<void>? _syncApplying;
  bool _publishingSync = false;
  final _documentInput = GlobalKey();
  int _activeEditorCommands = 0;
  Timer? _hydrationTimer, _positionTimer;
  Future<void>? _hydration;
  Timer? _openingWaitTimer;
  Completer<void>? _openingWait;
  Map<String, NotePage>? _openingPages;
  final _heldOpeningPointers = <int>{};
  final _openingClock = GestureBinding.instance.samplingClock.stopwatch()
    ..start();
  Duration _openingLastInput = Duration.zero;
  int _openingInputGeneration = 0;
  bool _openingDirty = false, _openingRequested = false;
  final _partialOpeningSnapshots = Expando<bool>('partial-opening-snapshot');
  String? _rememberedPageId;
  bool _positionPending = false;
  late final void Function() _removeCloseGuard;
  LibraryRepository get repo => widget.repository;
  late final Map<String, dynamic> _liveToolSettings =
      _workspace?.liveTools ?? {};
  Map<String, dynamic> get settings => {...repo.settings, ..._liveToolSettings};

  @override
  void initState() {
    super.initState();
    _workspace = context.findAncestorStateOfType<_EditorWorkspaceState>();
    _restoreEpoch = repo.restoreEpoch;
    final saveRepository = repo;
    _autosave = NotebookAutosave(
      save: (note) async {
        if (_partialOpeningSnapshots[note] ?? false) {
          await _ensureNotebookComplete();
          note = editor.materializeOpeningSnapshot(note);
        }
        await saveRepository.saveNotebook(
          note,
          expectedRestoreEpoch: _restoreEpoch,
        );
      },
      onErrorChanged: (error) {
        if (mounted && saveError != error) {
          setState(() => saveError = error);
        }
      },
    );
    _removeCloseGuard = appCloseGuards.add(
      _saveForClose,
      hasPendingChanges: () =>
          busy ||
          _copyPending != null ||
          _brushSaveTimer != null ||
          _brushSaveFuture != null ||
          _pendingBrushSettings != null ||
          _brushSaveFailed ||
          _textDraftRevision != _savedTextDraftRevision ||
          saveError != null ||
          _openingDirty ||
          _autosave.hasPendingChanges ||
          NoteCanvasState.hasPendingEditorInput(editor) ||
          editor.hasTransaction ||
          coordinator.hasActiveTransaction,
    );
    WidgetsBinding.instance.addObserver(this);
    _browserFullscreen = createBrowserFullscreen()
      ..addListener(_browserFullscreenChanged);
    editor = EditorController(
      widget.notebook,
      automaticBlankPages: 2,
      notebookComplete: widget.opening?.complete ?? true,
      onChanged: (note) {
        if (!editor.notebookComplete) {
          _partialOpeningSnapshots[note] = true;
          _openingDirty = true;
        }
        final sync = mounted
            ? context.getInheritedWidgetOfExactType<NoteSyncScope>()?.notifier
            : null;
        _autosave.schedule(
          note,
          syncing: sync != null && sync.registered && sync.targets.isNotEmpty,
        );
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
    if (settings['currentBrush'] case final Map saved) {
      try {
        brush = BrushPreset.fromJson(Map<String, dynamic>.from(saved));
      } catch (_) {}
    }
    _recentBrushColors.addAll(
      (settings['recentBrushColors'] as List? ?? [])
          .whereType<int>()
          .toSet()
          .take(8),
    );
    coordinator = InteractionCoordinator(
      pencilTool: InputTool.values.firstWhere(
        (tool) =>
            tool.name == settings['pencilTool'] && tool != InputTool.disabled,
        orElse: () => InputTool.pen,
      ),
      viewport: viewport,
      onAction: (action) => canvasKey.currentState?.handleAction(action),
      isSelectedHit: (p) =>
          canvasKey.currentState?.selectedHit(p) ?? editor.selectedHit(p),
    );
    // Contact ownership changes on every down/up, but the shell only draws
    // tool selection. Ink has its own repaint notifier on the live overlay.
    _displayedTools = (coordinator.pencilTool, coordinator.fingerTool);
    coordinator.addListener(_syncDisplayedTools);
    coordinator.temporaryEraser.onDoubleTapSwitch = (tool) =>
        unawaited(_showPencilToolSwitch(tool));
    // A warm model is part of the initial canvas, without scheduling a second
    // shell build. Later preference changes publish through setState below.
    if (featureEnabled(settings, 'smartErase')) {
      recognizer = _recognizerModel?.newSession();
    }
    _applySettings();
    repo.preferences.addListener(_applySettings);
    if (_workspace == null) {
      final previousCapabilities = pencil.capabilities;
      pencil.initialize().then((capabilities) {
        if (mounted &&
            !_samePencilCapabilities(previousCapabilities, capabilities)) {
          setState(() {});
        }
      });
    }
    editor.addListener(_dropPageChanged);
    _removeSyncEditor = NoteSyncEditorGuard.forRepository(repo)
        .register(editor.notebook.id, _withRemoteSync);
    if (widget.initialSearchHit case final hit?
        when hit.source != NoteSearchSource.title) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          unawaited(_completeSearch(widget.initialSearchQuery ?? '', hit));
        }
      });
    }
    _dropReceiver = ExternalDropReceiver(
      viewId: _workspace?.viewId ?? 0,
      pdf: true,
      accept: (point) => (_workspace?.current ?? this)._acceptDrop(point),
      onBegin: (point) => (_workspace?.current ?? this)._beginDrop(point),
      onDrop: (values, rejectedItems) =>
          (_workspace?.current ?? this)._receiveDrop(values, rejectedItems),
      onError: (message) {
        if (mounted) showNotice(context, message);
      },
    );
    _selectionDrag = BrowserNoteDragImplementation(
      sourceAt: _browserSelectionDragAt,
      targetAt: (id, point, commit) {
        final origin = _browserDragOrigin;
        if (origin == null || _browserDragObject != id) return false;
        return _placeDraggedSelection(id, origin, point, commit);
      },
      onEnd: () {
        _browserDragOrigin = null;
        _browserDragObject = null;
      },
    );
    doubleTapSubscription = pencil.doubleTaps.listen((_) {
      if (_activePane && settings['pencilDoubleTap'] != false) {
        final canvas = canvasKey.currentState;
        if (canvas == null) {
          coordinator.pencilDoubleTap();
        } else {
          canvas.handlePencilDoubleTap();
        }
      }
    });
    GestureBinding.instance.pointerRouter.addGlobalRoute(_openingPointer);
    HardwareKeyboard.instance.addHandler(_openingKey);
    FocusManager.instance.addEarlyKeyEventHandler(_escape);
    FocusManager.instance.addLateKeyEventHandler(_unfocusedKey);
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
    if (_entryBackInitialized) return;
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
    if (_panelWarmup != null ||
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

  void _openingPointer(PointerEvent event) {
    if (_workspace?.host != null && event.viewId != _workspace!.viewId) return;
    // Browsing or moving a mouse without a pressed button must not keep
    // cancelling neighbour-page reads. Wheel/trackpad navigation needs
    // those pages, too. Only contacts that can edit own this barrier.
    switch (event) {
      case PointerDownEvent():
        _heldOpeningPointers.add(event.pointer);
        _autosave.setTouching(true);
      case PointerUpEvent() || PointerCancelEvent() || PointerRemovedEvent():
        if (!_heldOpeningPointers.remove(event.pointer)) return;
        _autosave.setTouching(_heldOpeningPointers.isNotEmpty);
        if (_positionPending && _heldOpeningPointers.isEmpty) {
          _schedulePositionSave();
        }
      case PointerMoveEvent():
        if (!_heldOpeningPointers.contains(event.pointer)) return;
      default:
        return;
    }
    _openingInputGeneration++;
    _openingLastInput = _openingClock.elapsed;
  }

  bool _openingKey(KeyEvent event) {
    if (!_activeWindow) return false;
    _openingInputGeneration++;
    _openingLastInput = _openingClock.elapsed;
    return false;
  }

  bool get _openingCanRead =>
      mounted &&
      _heldOpeningPointers.isEmpty &&
      (_lifecycleActive || _openingRequested) &&
      !editor.hasTransaction &&
      !coordinator.hasActiveTransaction &&
      !NoteCanvasState.hasPendingEditorInput(editor) &&
      (_openingRequested ||
          _openingClock.elapsed - _openingLastInput >=
              const Duration(milliseconds: 400));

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
        final generation = _openingInputGeneration;
        final page = await repo.readOpeningPage(
          opening,
          id,
          shouldContinue: () =>
              _openingCanRead && generation == _openingInputGeneration,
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
    if (_openingDirty) {
      _openingDirty = false;
    }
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

  void _dropPageChanged() {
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
    if (_heldOpeningPointers.isNotEmpty) return;
    _positionTimer = Timer(const Duration(milliseconds: 500), () {
      if (_heldOpeningPointers.isEmpty) _rememberPosition();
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

  void _browserFullscreenChanged() {
    if (mounted) setState(() {});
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
    final object = editor.selectedObjects.singleOrNull;
    final frame = canvasKey.currentState?.externalSelectionBounds(origin);
    if (object == null || frame == null) return null;
    final file = _selectionDragFile(object);
    final text = object.type == ObjectType.text ? object.text : null;
    if (file == null && (text?.isEmpty ?? true)) return null;
    return BrowserNoteDragSource(
      object.id,
      const Offset(18, 18),
      () {
        _browserDragOrigin = origin;
        _browserDragObject = object.id;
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
    final object = editor.selectedObjects.singleOrNull;
    if (object == null || object.id != id || object.locked) return false;
    if (!commit) return true;
    _cancel();
    return canvasKey.currentState?.placeExternalSelection(origin, point) ??
        false;
  }

  Widget _canvasDragSource(Widget canvas) {
    if (kIsWeb) {
      return Listener(
        onPointerDown: (event) {
          _selectionDragPointer = event.pointer;
        },
        child: canvas,
      );
    }
    if (!NativeDragRegistry.supported) return canvas;
    final object = editor.selectedObjects.singleOrNull;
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
    if (!_acceptDrop(global)) return false;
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

  void _applySettings() {
    unawaited(_loadRecognizer());
    // The settings drawer edits the same persisted preset as the pen panel.
    // Do not replace an in-flight local brush edit with its previous snapshot.
    if (settings['currentBrush'] case final Map saved
        when _pendingBrushSettings == null &&
            _brushSaveFuture == null &&
            !(_settingsVisible && _settingsBusy)) {
      final current = BrushPreset.fromJson(Map<String, dynamic>.from(saved));
      brush = brush.copyWith(
        pressureEnabled: current.pressureEnabled,
        speedEnabled: current.speedEnabled,
        tiltEnabled: current.tiltEnabled,
      );
    }
    final finger = InputTool.values.firstWhere(
      (v) => v.name == settings['fingerTool'],
      orElse: () => InputTool.lasso,
    );
    final fingerPreferenceChanged = _appliedFingerPreference != finger.name;
    _appliedFingerPreference = finger.name;
    for (final c in [coordinator]) {
      if (fingerPreferenceChanged && c.fingerTool != finger) {
        c.selectFingerTool(finger);
      }
      c.twoFingerUndoEnabled = settings['twoFingerUndo'] != false;
      c.threeFingerRedoEnabled = settings['threeFingerRedo'] != false;
      c.temporaryEraser.enabled = settings['pencilDoubleTap'] != false;
    }
    for (final v in [viewport]) {
      v.snap.enabled = settings['angleSnap'] != false;
      v.snap.step = (settings['snapStep'] as num? ?? 15) * math.pi / 180;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _lifecycleState = state;
    if (_lifecycleActive) {
      _schedulePanelWarmup();
    } else {
      _heldOpeningPointers.clear();
      _autosave.setTouching(false);
      _panelWarmup?.cancel();
      _panelWarmup = null;
    }
    // A split-screen sender or clipboard permission dialog can take focus
    // while the editor is visible. Invalidate transfers only when it is hidden.
    if (!_lifecycleVisible) _invalidateDrop();
    if (state != AppLifecycleState.resumed) {
      _hidePencilToolSwitch();
      final repository = repo;
      unawaited(
        _withPencilInput(() async {
          if (!_lifecycleActive) {
            await _endImageProperties();
            if (!mounted || _lifecycleActive) return;
            _cancelCanvasInput();
          }
          await _flushBrushSettings();
          await _persistTextDraftsQuietly();
          if (_openingDirty) {
            try {
              await _ensureNotebookComplete();
            } catch (_) {
              // The editor retains the partial edits and the read error.
              return;
            }
          }
          await _autosave.settle();
          await repository.flush();
        }),
      );
    }
  }

  Future<void> _endImageProperties() async {
    final dismiss = _dismissImageProperties;
    if (dismiss == null) return;
    dismiss();
    await _imageProperties;
  }

  void _cancel() {
    _invalidateDrop();
    _cancelCanvasInput();
  }

  void _cancelCanvasInput() {
    _dismissImageProperties?.call();
    canvasKey.currentState?.cancel();
  }

  @override
  void dispose() {
    _entryBackTimer?.cancel();
    _entryBackLayout.dispose();
    _removeSyncEditor?.call();
    _panelWarmup?.cancel();
    _settingsWarm.dispose();
    _workspaceWarm.dispose();
    _paperWarm.dispose();
    _hydrationTimer?.cancel();
    _finishPropertyExit(false);
    _positionTimer?.cancel();
    _openingWaitTimer?.cancel();
    _openingWait?.complete();
    _openingPages = null;
    GestureBinding.instance.pointerRouter.removeGlobalRoute(_openingPointer);
    HardwareKeyboard.instance.removeHandler(_openingKey);
    FocusManager.instance.removeEarlyKeyEventHandler(_escape);
    FocusManager.instance.removeLateKeyEventHandler(_unfocusedKey);
    _editorFocus.dispose();
    _pasteGeneration++;
    _toolSwitchGeneration++;
    _toolSwitchTimer?.cancel();
    _settingsVisibility.dispose();
    _canLeave.dispose();
    if (_workspace == null) _workspaceScroll.dispose();
    _navigationDeletionTimer?.cancel();
    _navigationScroll.dispose();
    _liftedPage.dispose();
    if (_workspace == null) _toolbarGeometry.dispose();
    _brushSaveTimer?.cancel();
    _textDraftTimer?.cancel();
    unawaited(_persistTextDraftsQuietly());
    _commitRecentBrushColor();
    unawaited(_flushBrushSettings());
    unawaited(_autosave.settle());
    _removeCloseGuard();
    WidgetsBinding.instance.removeObserver(this);
    repo.preferences.removeListener(_applySettings);
    doubleTapSubscription?.cancel();
    editor.removeListener(_dropPageChanged);
    _dropGeneration++;
    _dropReceiver?.dispose();
    _selectionDrag.dispose();
    if (_workspace == null) pencil.dispose();
    nativeFiles.dispose();
    _browserFullscreen
      ..removeListener(_browserFullscreenChanged)
      ..dispose();
    coordinator.removeListener(_syncDisplayedTools);
    coordinator.dispose();
    viewport.dispose();
    editor.dispose();
    if (widget.openingMedia == null) media.dispose();
    super.dispose();
  }

  Future<void> _saveForClose() async {
    if (_syncApplying case final applying?) await applying;
    if (busy) throw StateError('正在导入或导出，请等待完成后再关闭。');
    await NoteCanvasState.settleEditorInput(editor);
    await _endImageProperties();
    _cancel();
    // Host close can await writes; beforeunload also sees this work below.
    try {
      await _copyPending;
    } catch (_) {
      // A failed system copy is already reported and is not a save error.
    }
    _commitRecentBrushColor();
    await _flushBrushSettings();
    if (_brushSaveFailed) throw StateError('工具属性未保存，请重试后关闭。');
    await _flushTextDrafts();
    if (_openingDirty) await _ensureNotebookComplete();
    await _autosave.flush();
    await repo.flushOrThrow(notebookId: editor.notebook.id);
    if (saveError != null) {
      throw StateError('仍有未保存修改，请重试保存后再关闭。');
    }
  }

  void _adoptTools(_EditorScreenState source) {
    brush = source.brush;
    _recentBrushColors
      ..clear()
      ..addAll(source._recentBrushColors);
    toolbarVisible = source.toolbarVisible;
    _toolsOpening = source._toolsOpening;
    if (coordinator.pencilTool != source.coordinator.pencilTool) {
      coordinator.selectPencilTool(source.coordinator.pencilTool);
    }
    if (coordinator.fingerTool != source.coordinator.fingerTool) {
      coordinator.selectFingerTool(source.coordinator.fingerTool);
    }
  }

  void _beforeInput() {
    _workspace?.focusPane(this);
    _dismissImageProperties?.call();
  }

  Future<void> leave() async {
    if (_leaving || _workspace?._closing == true) return;
    _leaving = true;
    _workspace?.setClosing(true);
    try {
      await _withPencilInput(_saveAndLeave);
    } finally {
      _leaving = false;
      _workspace?.setClosing(false);
    }
  }

  Future<void> _saveAndLeave() async {
    _hidePencilToolSwitch();
    if (!mounted || ModalRoute.isCurrentOf(context) == false) return;
    _cancel();
    // Keep a completed internal copy usable after changing notebooks; a native
    // metadata request must not be disposed halfway through recording it.
    try {
      await _copyPending;
    } catch (_) {
      // Copy reports its own failure and never determines note-save success.
    }
    _commitRecentBrushColor();
    await _flushBrushSettings();
    try {
      await _flushTextDrafts();
    } catch (_) {
      if (mounted) showNotice(context, '文字草稿未保存，请重试后退出');
      return;
    }
    if (_openingDirty && !await _completeForCommand()) return;
    await _autosave.settle();
    // Editor writes above are awaited; unrelated reads do not block return.
    if (!mounted || ModalRoute.isCurrentOf(context) == false) return;
    if (saveError != null || _brushSaveFailed) {
      showNotice(context, '仍有未保存修改，请重试保存后再退出。');
      return;
    }
    try {
      await _workspace?.saveOthers(this);
    } catch (error) {
      if (mounted) showNotice(context, '无法退出：$error');
      return;
    }
    if (!mounted || ModalRoute.isCurrentOf(context) == false) return;
    _canLeave.value = true;
    _rememberPosition();
    await _closeEditorView();
  }

  Future<void> _closeEditorView() async {
    final workspace = _workspace;
    if (workspace == null || workspace.host == null || workspace.viewId == 0) {
      Navigator.pop(context);
      return;
    }
    if (!await workspace.host!.close(workspace.viewId) && mounted) {
      _canLeave.value = false;
      showNotice(context, '拖放结束后再关闭笔记');
    }
  }

  Future<void> openSettings() => _withPencilInput(() async {
    if (!mounted) return;
    _cancel();
    await _flushBrushSettings();
    if (!mounted || _brushSaveFailed) return;
    // The drawer reads persisted tool settings, but not persisted notebook
    // content. Backup/restore keep their own latest-content barrier below.
    setState(() {
      _toolsOpening = false;
      _utilityVisible = false;
      _dismissCommandPopover();
      _propertyTool = null;
      _settingsWarm.value = true;
      _settingsVisible = true;
    });
  });

  void _checkSyncIdle() {
    if (!mounted ||
        busy ||
        _settingsVisible ||
        _settingsBusy ||
        _dismissImageProperties != null ||
        _leaving ||
        ModalRoute.isCurrentOf(context) == false ||
        _toolsActionPending ||
        _activeEditorCommands > 0 ||
        _propertyTool != null ||
        _commandSession != null ||
        _heldOpeningPointers.isNotEmpty ||
        NoteCanvasState.hasPendingEditorInput(editor) ||
        editor.hasTransaction ||
        coordinator.hasActiveTransaction) {
      throw const NoteSyncEditorBusyException();
    }
  }

  // Only the last storage write can replace this canvas. Set the existing
  // hit-test gate synchronously: a frame callback would leave a down-event race.
  void _setPublishingSync(bool value) {
    _publishingSync = value;
    if (_documentInput.currentContext?.findRenderObject()
        case final RenderAbsorbPointer input) {
      input.absorbing = busy;
    }
  }

  Future<void> _withRemoteSync(Future<void> Function() apply) async {
    _checkSyncIdle();
    final completion = Completer<void>();
    _syncApplying = completion.future;
    final repository = repo;
    VoidCallback? stopWatching;
    try {
      await _ensureNotebookComplete();
      _checkSyncIdle();
      await _autosave.flush();
      await repository.flushOrThrow(notebookId: editor.notebook.id);
      if (!mounted || repository.restoreEpoch != _restoreEpoch) {
        throw const NoteSyncEditorBusyException();
      }
      final before = editor.notebook;
      final revision = editor.committedRevision;
      final savedBefore =
          repository.notebook(before.id) ??
          await repository.loadNotebook(before.id);
      // The user owns input throughout preparation. If they started editing,
      // retry the original incoming batch against the newly saved revision.
      stopWatching = NoteSyncEditorGuard.forRepository(repository)
          .watchPublication(before.id, () {
            _checkSyncIdle();
            if (repository.restoreEpoch != _restoreEpoch ||
                editor.committedRevision != revision ||
                _autosave.hasPendingChanges ||
                _openingDirty) {
              throw const NoteSyncEditorBusyException();
            }
            _setPublishingSync(true);
          });
      await apply();
      if (!mounted || !_publishingSync) return;
      if (repo.restoreEpoch != _restoreEpoch) {
        _canLeave.value = true;
        await _closeEditorView();
        return;
      }
      final entry = repo.catalogEntry(before.id);
      if (entry == null || entry.deletedAt != null) {
        if (_workspace?.split == true) {
          await _workspace!.removePane(before.id);
          return;
        }
        _canLeave.value = true;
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
      if (_publishingSync && mounted) _setPublishingSync(false);
      _syncApplying = null;
      completion.complete();
    }
  }

  Future<void> _prepareLibraryOperation() => _withPencilInput(() async {
    await _workspace?.saveOthers(this);
    // Settings has already marked itself busy, blocking new pointer/keyboard
    // edits. Cancel any live preview before draining the latest committed one.
    if (!mounted) throw StateError('编辑器已关闭。');
    _cancel();
    _commitRecentBrushColor();
    await _flushBrushSettings();
    if (_brushSaveFailed) throw StateError('工具属性未保存，请重试。');
    await _ensureNotebookComplete();
    await _autosave.flush();
    await repo.flushOrThrow();
  });

  Future<void> _closeSettings() async {
    if (!mounted) return;
    if (_settingsBusy && repo.restoreEpoch == _restoreEpoch) return;
    setState(() {
      _settingsVisible = false;
      _settingsBusy = false;
    });
    if (!mounted || repo.restoreEpoch == _restoreEpoch) return;
    _cancel();
    _canLeave.value = true;
    await WidgetsBinding.instance.endOfFrame;
    if (mounted) await _closeEditorView();
  }

  void setPencil(InputTool tool) => _afterPencilInput(() {
    if (_propertyTool != null && _propertyTool != tool) {
      _commitRecentBrushColor();
      setState(() => _propertyTool = null);
      unawaited(_flushBrushSettings());
    }
    final pencilTool = coordinator.temporaryEraser;
    if (pencilTool.tool == tool &&
        !pencilTool.isTemporary &&
        !pencilTool.hasPendingDoubleTap) {
      return;
    }
    _applyProperties({'pencilTool': tool.name});
  });

  Future<void> setFinger(InputTool tool) => _withPencilInput(() async {
    if (_propertyTool != null && _propertyTool != tool) {
      _commitRecentBrushColor();
      setState(() => _propertyTool = null);
    }
    _applyProperties({'fingerTool': tool.name});
  });

  late final _brushAnchor = _workspace?.brushAnchor ?? GlobalKey();
  final _selectionSurfaceKey = GlobalKey();
  final _selectionCommands = GlobalKey<SelectionCommandLayerState>();
  Rect? _selectionExitAnchor;
  List<NoteObject> _selectionExitObjects = const [];
  int _selectionExitRevision = 0;
  final _arrangeSource = GlobalKey();
  final _strokeColorSource = GlobalKey();
  late final _commandAnchors =
      _workspace?.commandAnchors ?? <String, GlobalKey>{};
  GlobalKey _commandKey(String name) =>
      _commandAnchors.putIfAbsent(name, GlobalKey.new);
  Rect? _bounds(GlobalKey? key) {
    final box = key?.currentContext?.findRenderObject();
    return box is RenderBox && box.attached && box.hasSize
        ? MatrixUtils.transformRect(
            box.getTransformTo(null),
            Offset.zero & box.size,
          )
        : null;
  }

  Rect? _commandAnchor(String name) => _bounds(_commandAnchors[name]);
  final _toolbarHostContextKey = GlobalKey();
  BuildContext get _popoverContext =>
      _toolbarHostContextKey.currentContext ?? context;
  BuildContext? get _selectionPopoverContext =>
      _selectionSurfaceKey.currentContext;

  bool _toggleSelectionPopover(String source) {
    final host = _selectionCommands.currentState;
    if (host?.activeAnchor != _commandAnchors[source]) return false;
    return host?.dismiss() ?? false;
  }

  bool _selectionStillTargets(NoteObject object, int revision) {
    if (!mounted || editor.selectionRevision != revision) return false;
    final selected = editor.selectedObjects.singleOrNull;
    return selected?.id == object.id && selected?.locked == false;
  }

  ToolbarPopoverSession? _commandSession;
  int _commandGeneration = 0;
  GlobalKey? _resolvePopoverAnchor(Rect rect) {
    final toolbar = _popoverToolbar;
    if (toolbar == null || !toolbar.contains(rect.center)) return null;
    for (final key in [..._commandAnchors.values, ..._toolAnchors.values]) {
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
    if (_commandSession?.anchor == anchor) {
      final old = _commandSession!;
      old.close();
      return old.result;
    }
    final generation = ++_commandGeneration;
    _commitRecentBrushColor();
    await _flushBrushSettings();
    if (!mounted || _brushSaveFailed || generation != _commandGeneration) {
      return null;
    }
    _commandSession?.close();
    late final ToolbarPopoverSession session;
    session = ToolbarPopoverSession(
      anchor: anchor,
      builder: builder,
      onClose: () {
        if (mounted && identical(_commandSession, session)) {
          setState(() => _commandSession = null);
        }
      },
    );
    setState(() {
      _propertyTool = null;
      _commandSession = session;
    });
    return session.result;
  }

  void _dismissCommandPopover() {
    _commandGeneration++;
    _commandSession?.close();
  }

  Axis get _popoverAxis =>
      settings['toolbarDock'] == 'left' || settings['toolbarDock'] == 'right'
      ? Axis.vertical
      : Axis.horizontal;
  bool _inkOutsideGlass(Rect ink) {
    if (_editorOverlayBlocksInk ||
        saveError != null ||
        _openingError != null ||
        _brushSaveFailed ||
        _propertyTool != null ||
        _commandSession != null ||
        _toolSwitchTool != null ||
        editor.hasSelection ||
        ModalRoute.of(context)?.isCurrent != true) {
      return false;
    }
    final bar = _popoverToolbar;
    final entryBack = _bounds(_entryBackSurfaceKey);
    if (entryBack != null &&
        entryBack.inflate(3 * NoteGlassSurface.blurSigma).overlaps(ink)) {
      return false;
    }
    // A Gaussian backdrop samples to approximately three standard deviations.
    return bar != null &&
        !bar.inflate(3 * NoteGlassSurface.blurSigma).overlaps(ink);
  }

  Rect? get _popoverToolbar => _bounds(_toolbarGeometry.surfaceKey);
  late final _toolAnchors = {
    for (final tool in [
      InputTool.pen,
      InputTool.eraser,
      InputTool.lasso,
      InputTool.move,
    ])
      tool:
          _workspace?.toolAnchors.putIfAbsent(tool, GlobalKey.new) ??
          GlobalKey(),
  };
  bool _brushSaveFailed = false;
  InputTool? _propertyTool;
  Completer<bool>? _propertyExit;
  BrushPreset? _propertyInitialBrush;
  Future<void>? _brushSaveFuture;
  Timer? _brushSaveTimer;
  Map<String, dynamic>? _pendingBrushSettings;
  final List<int> _recentBrushColors = [];

  void _commitRecentBrushColor() {
    if (_propertyTool != InputTool.pen ||
        _propertyInitialBrush?.color == brush.color) {
      return;
    }
    _recentBrushColors.remove(brush.color);
    _recentBrushColors.insert(0, brush.color);
    if (_recentBrushColors.length > 8) {
      _recentBrushColors.removeRange(8, _recentBrushColors.length);
    }
    _propertyInitialBrush = brush;
    _pendingBrushSettings = {
      ...?_pendingBrushSettings,
      'recentBrushColors': List<int>.of(_recentBrushColors),
    };
  }

  Future<void> _saveCurrentBrush() async {
    _pendingBrushSettings = {
      ...?_pendingBrushSettings,
      'currentBrush': brush.toJson(),
    };
    _brushSaveTimer?.cancel();
    _brushSaveTimer = Timer(const Duration(milliseconds: 180), () {
      _brushSaveTimer = null;
      unawaited(_flushBrushSettings());
    });
  }

  Future<void> _flushBrushSettings() async {
    _brushSaveTimer?.cancel();
    _brushSaveTimer = null;
    if (_brushSaveFuture != null) await _brushSaveFuture;
    if (_pendingBrushSettings == null) return;
    final future = _drainBrushSettings();
    _brushSaveFuture = future;
    try {
      await future;
    } finally {
      if (identical(_brushSaveFuture, future)) _brushSaveFuture = null;
    }
  }

  Future<void> _drainBrushSettings() async {
    while (_pendingBrushSettings != null) {
      final next = _pendingBrushSettings!;
      _pendingBrushSettings = null;
      try {
        await repo.saveSettings(next);
        for (final entry in next.entries) {
          if (_liveToolSettings[entry.key] == entry.value) {
            _liveToolSettings.remove(entry.key);
          }
        }
        _brushSaveFailed = false;
      } catch (_) {
        _pendingBrushSettings = {...next, ...?_pendingBrushSettings};
        _brushSaveFailed = true;
        if (mounted) showNotice(context, '工具属性未保存，请重试');
        break;
      }
    }
  }

  Future<void> _closeProperties() async {
    if (_commandSession != null) {
      _dismissCommandPopover();
      return;
    }
    if (_propertyTool == null) return;
    final tool = _propertyTool;
    _commitRecentBrushColor();
    await _flushBrushSettings();
    if (!mounted || _brushSaveFailed || _propertyTool != tool) return;
    setState(() => _propertyTool = null);
  }

  void _finishPropertyExit(bool closed) {
    final pending = _propertyExit;
    _propertyExit = null;
    if (pending != null && !pending.isCompleted) pending.complete(closed);
  }

  Future<bool> _closePropertiesForCommand() async {
    if (_propertyExit != null) return false;
    if (_propertyTool == null) return true;
    final exit = Completer<bool>();
    _propertyExit = exit;
    await _closeProperties();
    if (!mounted || _propertyTool != null) _finishPropertyExit(false);
    final closed = await exit.future;
    return closed && mounted && !_settingsVisible && toolbarVisible;
  }

  Future<void> _toggleProperties(InputTool tool) => _withPencilInput(() async {
    if (_propertyTool == tool) {
      await _closeProperties();
      return;
    }
    _commitRecentBrushColor();
    await _flushBrushSettings();
    if (!mounted || _brushSaveFailed) return;
    Tooltip.dismissAllToolTips();
    _cancel();
    _finishPropertyExit(false);
    setState(() {
      _dismissCommandPopover();
      _propertyTool = tool;
      if (_propertyTool == InputTool.pen) _propertyInitialBrush = brush;
      _utilityVisible = false;
      toolbarVisible = true;
    });
  });

  void _applyProperties(Map<String, dynamic> patch) => _afterPencilInput(() {
    _cancel();
    setState(() {
      _liveToolSettings.addAll(patch);
      if (patch['fingerTool'] != null) {
        coordinator.selectFingerTool(
          InputTool.values.byName(patch['fingerTool']),
        );
      }
      if (patch['pencilTool'] != null) {
        coordinator.selectPencilTool(
          InputTool.values.byName(patch['pencilTool']),
        );
      }
    });
    for (final other in _workspace?.editors ?? const <_EditorScreenState>[]) {
      if (other != this) other.setState(() => other._adoptTools(this));
    }
    _pendingBrushSettings = {...?_pendingBrushSettings, ...patch};
    _brushSaveTimer?.cancel();
    _brushSaveTimer = Timer(const Duration(milliseconds: 180), () {
      _brushSaveTimer = null;
      unawaited(_flushBrushSettings());
    });
  });

  Future<void> changeBrush([BrushPreset? value]) => _withPencilInput(() async {
    if (value == null) {
      _toggleProperties(InputTool.pen);
      return;
    }
    _cancel();
    setState(() => brush = value);
    for (final other in _workspace?.editors ?? const <_EditorScreenState>[]) {
      if (other != this) other.setState(() => other.brush = value);
    }
    await _saveCurrentBrush();
  });

  Future<void> changeEraser() async => _toggleProperties(InputTool.eraser);
  Future<void> changeToolInput(InputTool tool) async => _toggleProperties(tool);

  Widget? _toolProperties() {
    if (_commandSession != null) return _commandSession!.content();
    final tool = _propertyTool;
    if (tool == null) return null;
    if (tool == InputTool.pen) {
      return BrushProperties(
        key: const ValueKey('inline-pen-properties'),
        inline: true,
        initial: _propertyInitialBrush ?? brush,
        current: brush,
        recentColors: List.of(_recentBrushColors),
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
      onChanged: _applyProperties,
      onClose: _closeProperties,
    );
  }

  Future<void> savePreset() async {
    if (!await _closePropertiesForCommand()) return;
    if (!mounted || _brushSaveFailed) return;
    final name = await requestText(
      _popoverContext,
      '保存常用笔刷',
      value: brushNames[brush.kind]!,
      anchor: _bounds(_toolAnchors[InputTool.pen]),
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
    if (!mounted || _brushSaveFailed) return;
    final result = await showBrushPresetsDialog(
      _popoverContext,
      settings,
      anchor: _bounds(_toolAnchors[InputTool.pen]),
      axis: _popoverAxis,
      toolbar: _popoverToolbar,
    );
    if (result != null && mounted) {
      await guarded(context, () => repo.saveSettings(result));
    }
  });

  final _textDrafts = <(String, String?), TextDialogDraft>{};
  bool _textDraftsLoaded = false;
  int _textDraftRevision = 0, _savedTextDraftRevision = 0;
  Timer? _textDraftTimer;
  Future<void>? _textDraftSave;

  Future<void> _loadTextDrafts() async {
    if (_textDraftsLoaded) return;
    final saved = await repo.readNotebookTextDrafts(widget.notebook.id);
    if (!mounted || _textDraftsLoaded || repo.restoreEpoch != _restoreEpoch) {
      return;
    }
    final pages = repo.catalogEntry(widget.notebook.id)?.pageIds ?? const [];
    for (final entry in saved?['drafts'] as List? ?? const []) {
      try {
        final item = Map<String, dynamic>.from(entry as Map);
        final pageId = item['pageId'] as String;
        final objectId = item['objectId'] as String?;
        if (!pages.contains(pageId)) continue;
        // Hydration may not have read all pages yet. Validate objects on pages
        // already available; a missing target can never become a new object.
        final loadedPage = editor.notebook.pages.where((p) => p.id == pageId);
        if (objectId != null &&
            loadedPage.isNotEmpty &&
            !loadedPage.first.objects.any(
              (o) => o.id == objectId && o.type == ObjectType.text,
            )) {
          continue;
        }
        _textDrafts[(pageId, objectId)] = TextDialogDraft.fromJson(
          Map<String, dynamic>.from(item['draft'] as Map),
        )..onChanged = _textDraftChanged;
      } on FormatException {
        continue;
      } on TypeError {
        continue;
      }
    }
    _textDraftsLoaded = true;
  }

  void _textDraftChanged() {
    _textDraftRevision++;
    _textDraftTimer?.cancel();
    _textDraftTimer = Timer(const Duration(milliseconds: 250), () {
      _textDraftTimer = null;
      unawaited(_persistTextDraftsQuietly());
    });
  }

  Future<void> _persistTextDraftsQuietly() async {
    try {
      await _flushTextDrafts();
    } catch (_) {
      // Keep the revision pending. Explicit exit retries and reports failure.
    }
  }

  Future<void> _flushTextDrafts() async {
    _textDraftTimer?.cancel();
    _textDraftTimer = null;
    final pending = _textDraftSave;
    if (pending != null) await pending;
    if (_textDraftRevision == _savedTextDraftRevision) return;
    final saving = _writeTextDrafts();
    _textDraftSave = saving;
    try {
      await saving;
    } finally {
      if (identical(_textDraftSave, saving)) _textDraftSave = null;
    }
  }

  Future<void> _writeTextDrafts() async {
    while (_textDraftRevision != _savedTextDraftRevision) {
      final revision = _textDraftRevision;
      final drafts = [
        for (final entry in _textDrafts.entries)
          if (!entry.value.discarded &&
              (entry.key.$2 != null || entry.value.value.text.isNotEmpty))
            {
              'pageId': entry.key.$1,
              'objectId': entry.key.$2,
              'draft': entry.value.toJson(),
            },
      ];
      await repo.saveNotebookTextDrafts(
        widget.notebook.id,
        drafts.isEmpty ? null : {'drafts': drafts},
        expectedRestoreEpoch: _restoreEpoch,
      );
      _savedTextDraftRevision = revision;
    }
  }

  Future<void> addText({NoteObject? existing}) => _withPencilInput(() async {
    if (existing != null && _toggleSelectionPopover('edit-text')) return;
    _cancel();
    if (existing == null &&
        _commandSession?.anchor == _commandAnchors['insert-text']) {
      _dismissCommandPopover();
      return;
    }
    final origin = existing == null
        ? _popoverContext
        : _selectionPopoverContext;
    final revision = editor.selectionRevision;
    if (origin == null) return;
    final key = (editor.page.id, existing?.id);
    final generation = _commandGeneration;
    try {
      await _loadTextDrafts();
    } catch (_) {
      if (mounted) showNotice(context, '无法读取文字草稿，请重试');
      return;
    }
    if (!mounted ||
        !_textDraftsLoaded ||
        editor.page.id != key.$1 ||
        generation != _commandGeneration) {
      return;
    }
    if (!origin.mounted) return;
    final draft = _textDrafts.putIfAbsent(
      key,
      () => TextDialogDraft(existing)..onChanged = _textDraftChanged,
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
      _textDrafts.remove(key);
    }
    if (value == null) {
      _textDraftChanged();
      await _persistTextDraftsQuietly();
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
    _textDrafts.remove(key);
    _textDraftChanged();
    await _persistTextDraftsQuietly();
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

  Future<void> insertImage(
    Uint8List bytes,
    String name, {
    NoteObject? replace,
  }) => _withPencilInput(() async {
    if (!mounted) return;
    _cancel();
    await _insertImages(
      [(bytes: bytes, name: name)],
      editor.page.id,
      replace: replace,
    );
  });

  Future<void> _insertImages(
    List<({Uint8List bytes, String name})> files,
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
      final object = await media.importImage(
        prepared.bytes,
        prepared.filename,
        crop: crop,
      );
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
          final images = <({Uint8List bytes, String name})>[];
          if (photos) {
            final files = await ImagePicker().pickMultiImage();
            for (final file in files) {
              images.add((bytes: await file.readAsBytes(), name: file.name));
            }
          } else {
            final picked = await FilePicker.platform.pickFiles(
              type: FileType.custom,
              allowedExtensions: ['png', 'jpg', 'jpeg', 'webp', 'bmp'],
              withData: true,
              allowMultiple: true,
            );
            if (picked == null) return;
            for (final file in picked.files) {
              if (file.bytes == null) throw const FormatException('无法读取所选文件');
              images.add((bytes: file.bytes!, name: file.name));
            }
          }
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
        !coordinator.hasActiveTransaction &&
        !coordinator.isPencilDown;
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
          final object = await media.importImage(
            prepared.bytes,
            prepared.filename,
          );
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
    if (!mounted) return Future.value();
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
          final picked = await FilePicker.platform.pickFiles(
            type: FileType.custom,
            allowedExtensions: type == 'pdf'
                ? ['pdf']
                : ['png', 'jpg', 'jpeg', 'webp', 'bmp'],
            withData: true,
            allowMultiple: true,
          );
          if (picked == null || !valid()) return;
          setState(() => busy = true);
          try {
            for (final file in picked.files) {
              if (file.bytes == null) throw const FormatException('无法读取所选文件');
            }
            final pages = <NotePage>[];
            final chapters = <NoteChapter>[];
            final outlineWarnings = <String>[];
            for (final f in picked.files) {
              if (type == 'pdf') {
                final imported = await media.importPdfDocument(
                  f.bytes!,
                  f.name,
                );
                pages.addAll(imported.pages);
                chapters.addAll(imported.chapters);
                if (imported.outlineWarning case final warning?) {
                  outlineWarnings.add('${f.name}：$warning');
                }
                if (!mounted || !valid()) return;
              } else {
                if (!mounted || !valid()) return;
                final prepared = await prepareImageImport(f.bytes!, f.name);
                if (!mounted || !valid()) return;
                setState(() => busy = false);
                final crop = await showCropDialog(
                  _popoverContext,
                  prepared.bytes,
                  anchor: _commandAnchor(source),
                  axis: _popoverAxis,
                  toolbar: _popoverToolbar,
                );
                if (!mounted || !valid()) return;
                setState(() => busy = true);
                if (crop == null) continue;
                final object = await media.importImage(
                  prepared.bytes,
                  prepared.filename,
                  crop: crop,
                );
                if (!mounted || !valid()) return;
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
            if (valid() && pages.isNotEmpty) {
              editor.insertPages(
                pages,
                at: editor.pageIndex + 1,
                chapters: chapters,
              );
              if (mounted && outlineWarnings.isNotEmpty) {
                showNotice(context, outlineWarnings.join('\n'));
              }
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
      final current = editor.selectedObjects.single;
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

  Future<void> _openStrokeColorProperties() async {
    final host = _selectionCommands.currentState;
    if (host?.activeAnchor == _strokeColorSource) {
      host?.dismiss();
      return;
    }
    final origin = _selectionPopoverContext;
    final anchor = _bounds(_strokeColorSource);
    if (origin == null || anchor == null) return;
    _cancel();
    // Reuse the existing live-property lifetime for input, save and teardown.
    final ticket = _imagePropertiesTicket = Object();
    final showing = showStrokeColorProperties(
      origin,
      editor,
      anchor: anchor,
      toolbar: _bounds(_selectionSurfaceKey),
      registerDismiss: (dismiss) {
        if (identical(ticket, _imagePropertiesTicket)) {
          _dismissImageProperties = dismiss;
        }
      },
    );
    _imageProperties = showing;
    try {
      await showing;
    } finally {
      if (identical(ticket, _imagePropertiesTicket)) {
        _imageProperties = null;
        _imagePropertiesTicket = null;
        _dismissImageProperties = null;
      }
    }
  }

  Future<void> _openSelectionProperties(NoteObject object) async {
    if (_toggleSelectionPopover('object-properties')) return;
    final origin = _selectionPopoverContext;
    final anchor = _commandAnchor('object-properties');
    if (origin == null || anchor == null) return;
    if (object.type != ObjectType.image) {
      final revision = editor.selectionRevision;
      final value = await showPropertiesDialog(
        origin,
        object,
        anchor: anchor,
        toolbar: _bounds(_selectionSurfaceKey),
      );
      if (value != null && _selectionStillTargets(object, revision)) {
        editor.updateObject(value);
      }
      return;
    }
    _invalidateDrop();
    final ticket = _imagePropertiesTicket = Object();
    final showing = showImageProperties(
      origin,
      editor,
      object,
      anchor: anchor,
      toolbar: _bounds(_selectionSurfaceKey),
      registerDismiss: (dismiss) {
        if (identical(ticket, _imagePropertiesTicket)) {
          _dismissImageProperties = dismiss;
        }
      },
    );
    _imageProperties = showing;
    try {
      await showing;
    } finally {
      if (identical(ticket, _imagePropertiesTicket)) {
        _imageProperties = null;
        _imagePropertiesTicket = null;
        _dismissImageProperties = null;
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
            ? page.width / page.height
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
    if (!mounted) return;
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
          await NoteCanvasState.settleEditorInput(editor);
          if (!mounted) return null;
          setState(() => busy = true);
          try {
            await _autosave.flush();
            if (!mounted || repo.restoreEpoch != _restoreEpoch) return null;
            final note = editor.notebook;
            await repo.saveNotebook(note, expectedRestoreEpoch: _restoreEpoch);
            await repo.flush();
            final bytes = await repo.exportNative(note.id);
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
        await NoteCanvasState.settleEditorInput(editor);
        if (!mounted || repo.restoreEpoch != _restoreEpoch) return null;
        return editor.notebook;
      },
    );
  });

  Future<void> exportCurrentEdits() => _withPencilInput(() async {
    _cancel();
    if (!mounted) return;
    await showFileDeliveryDialog(
      context,
      title: '导出当前编辑',
      prepare: (_) async {
        await NoteCanvasState.settleEditorInput(editor);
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
            ? captureMaterialPage(editor.selectedObjects)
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
          pagesVisible = false;
          _dismissCommandPopover();
          _propertyTool = null;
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
    if (!mounted) return Future.value();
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
      const structuralActions = {'new', 'duplicate', 'pdf', 'image'};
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
          await append('pdf', source: 'pages');
          if (!mounted || !valid()) return;
        case 'image':
          await append('image', source: 'pages');
          if (!mounted || !valid()) return;
        case 'crop':
          await cropBackground();
          if (!mounted || !valid()) return;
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

  Future<void> _withPencilInput(Future<void> Function() command) async {
    if (_publishingSync) await _syncApplying;
    if (!mounted) return;
    _activeEditorCommands++;
    try {
      if (NoteCanvasState.hasPendingEditorInput(editor)) {
        await NoteCanvasState.settleEditorInput(editor);
      }
      if (mounted && repo.restoreEpoch == _restoreEpoch) await command();
    } finally {
      _activeEditorCommands--;
    }
  }

  void _afterPencilInput(VoidCallback command) {
    if (!_publishingSync && !NoteCanvasState.hasPendingEditorInput(editor)) {
      command();
      return;
    }
    unawaited(
      _withPencilInput(() async {
        command();
      }),
    );
  }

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
    if (NoteCardMenuAnchorState.dismissActive(context)) return true;
    if (_propertyTool != null || _commandSession != null) {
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
    if (!_activeWindow || !_activePane || _workspace?._closing == true) {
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
        _leaving ||
        _dismissEditorPanel()) {
      return KeyEventResult.handled;
    }
    if (editor.hasSelection || coordinator.isPencilDown) {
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
    if (!_activeWindow || !_activePane || _workspace?._closing == true) {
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
    if (_toolsActionPending || _settingsBusy) return;
    _commitRecentBrushColor();
    await _flushBrushSettings();
    if (!mounted || _brushSaveFailed) return;
    _cancel();
    setState(() {
      _settingsVisible = false;
      _utilityVisible = false;
      _dismissCommandPopover();
      _propertyTool = null;
      _toolsOpening = !_toolsOpening;
    });
  });

  void _closeTools() {
    if (_toolsOpening) setState(() => _toolsOpening = false);
  }

  Widget _primaryToolbar() => ToolbarPopoverHost(
    resolveAnchor: _resolvePopoverAnchor,
    open: _openCommandPopover,
    activeAnchor: _commandSession?.anchor,
    dismiss: _dismissCommandPopover,
    child: Builder(
      key: _toolbarHostContextKey,
      builder: (context) {
        final anchor = _commandKey('sync-status');
        final active = _commandSession?.anchor == anchor;
        final status = noteSyncToolbarIcon(context, menuOpen: active);
        void details() =>
            unawaited(_openCommandPopover(anchor, noteSyncToolbarMenu));
        return FloatingToolbar(
          key: _workspace?.toolbarKey,
          geometry: _toolbarGeometry,
          collapsed: !toolbarVisible,
          properties: _toolProperties(),
          editingText:
              _commandSession != null &&
              _commandSession!.anchor == _commandAnchors['insert-text'],
          propertyAnchorKey:
              _commandSession?.anchor ?? _toolAnchors[_propertyTool],
          propertiesMaxWidth: notePanelWidth(
            context,
            _commandSession == null
                ? (LibraryControls.phone(context) &&
                          (_propertyTool == InputTool.lasso ||
                              _propertyTool == InputTool.move)
                      ? 300
                      : 340)
                : 680,
          ),
          propertiesMaxHeight: _commandSession == null
              ? (_propertyTool == InputTool.pen && _recentBrushColors.isNotEmpty
                    ? 596
                    : 520)
              : double.infinity,
          onDismissProperties: _closeProperties,
          onPropertiesDismissed: () => _finishPropertyExit(true),
          onExpand: () => setState(() => toolbarVisible = true),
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
            ToolButton(
              compact: true,
              icon: LucideIcons.undo2,
              label: '撤销',
              onPressed: editor.canUndo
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
              onPressed: editor.canRedo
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
                key: _toolAnchors[tool],
                propertiesActive: tool == _propertyTool,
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
              key: _brushAnchor,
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
            if (editor.notebook.scratchpadMode)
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
            if (_browserFullscreen.available)
              BrowserFullscreenButton(controller: _browserFullscreen),
            if (status != null)
              ToolButton(
                key: anchor,
                compact: true,
                icon: status,
                label: '同步状态',
                propertiesActive: active,
                onPressed: details,
                onLongPress: details,
              ),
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

  Widget _selectionMenu() => LayoutBuilder(
    builder: (context, constraints) {
      final objects = editor.selectedObjects;
      final bounds = selectionBoundsOf(objects);
      final state = canvasKey.currentState;
      if (state == null) return const SizedBox.shrink();
      if (bounds != null) {
        _selectionExitObjects = objects;
        _selectionExitRevision = editor.selectionRevision;
        final corners = [
          bounds.topLeft,
          bounds.topRight,
          bounds.bottomLeft,
          bounds.bottomRight,
        ].map(state.pageToScreen).toList();
        final left = corners.map((p) => p.dx).reduce(math.min);
        final right = corners.map((p) => p.dx).reduce(math.max);
        final top = corners.map((p) => p.dy).reduce(math.min);
        final bottom = corners.map((p) => p.dy).reduce(math.max);
        _selectionExitAnchor = Rect.fromLTRB(left, top, right, bottom);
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
        delegate: SelectionToolbarLayout(
          anchor: anchor,
          safeInsets: MediaQuery.paddingOf(context),
          geometry: _toolbarGeometry,
          overlay: () =>
              _overlayKey.currentContext?.findRenderObject() as RenderBox?,
        ),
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
      animation: _toolbarGeometry.widgetChanges,
      child: child,
      builder: (context, child) => LayoutBuilder(
        builder: (context, constraints) {
          final overlay = _safeOverlayKey.currentContext?.findRenderObject();
          final bar = overlay is RenderBox
              ? _toolbarGeometry.boundsIn(overlay)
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
      _propertyTool,
      _commandSession,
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
                _toolbarGeometry.widgetChanges,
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
                  ? _toolbarGeometry.boundsIn(overlay)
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
      editorVisibility: _settingsVisibility,
      capabilities: pencil.capabilities,
      closeOnReplace: true,
      beforeLibraryOperation: _prepareLibraryOperation,
      onClose: _closeSettings,
      onBrushResponseChanged: (patch) {
        setState(
          () => brush = brush.copyWith(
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
    final workspace = _workspace;
    final split = workspace?.split == true;
    final first =
        !split || workspace!._windows.keys.first == widget.notebook.id;
    final horizontal =
        MediaQuery.orientationOf(context) == Orientation.landscape;
    return AnimatedBuilder(
      animation: workspace == null
          ? kAlwaysCompleteAnimation
          : Listenable.merge([workspace.transition, workspace.splitRatio]),
      child: FadeTransition(
        opacity: workspace?.swapOpacity ?? kAlwaysCompleteAnimation,
        child: ClipRect(
          child: AbsorbPointer(
            key: _documentInput,
            absorbing: busy,
            child: child,
          ),
        ),
      ),
      builder: (_, canvas) => LayoutBuilder(
        builder: (context, area) {
          final t = split
              ? Curves.easeInOutCubic.transform(workspace!.transition.value)
              : 0.0;
          final sliding = split && workspace!.movingPane == widget.notebook.id;
          final firstRatio = split
              ? workspace!.effectiveSplitRatio(area.biggest, horizontal)
              : .5;
          final ownRatio = first ? firstRatio : 1 - firstRatio;
          final fraction = sliding ? ownRatio : 1 - (1 - ownRatio) * t;
          final shift = sliding ? (first ? -1 : 1) * (1 - t) : 0.0;
          return Align(
            alignment: first ? Alignment.topLeft : Alignment.bottomRight,
            child: FractionallySizedBox(
              widthFactor: horizontal ? fraction : 1,
              heightFactor: horizontal ? 1 : fraction,
              child: LayoutBuilder(
                builder: (_, bounds) => Transform.translate(
                  offset: horizontal
                      ? Offset(shift * bounds.maxWidth, 0)
                      : Offset(0, shift * bounds.maxHeight),
                  child: Padding(
                    padding: EdgeInsets.only(
                      right: horizontal && first ? t : 0,
                      bottom: !horizontal && first ? t : 0,
                    ),
                    child: canvas,
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    // NoteCanvas owns viewport updates. Only document/preferences changes
    // rebuild the editor chrome; selection placement listens locally below.
    animation: Listenable.merge([editor, repo.preferences]),
    builder: (context, _) => ValueListenableBuilder<bool>(
      valueListenable: _canLeave,
      builder: (context, canLeave, child) => PopScope(
        canPop: !_activePane || canLeave,
        onPopInvokedWithResult: (didPop, result) {
          if (_activePane &&
              !didPop &&
              !_settingsBusy &&
              !busy &&
              !_dismissEditorPanel()) {
            unawaited(leave());
          }
        },
        child: child!,
      ),
      // Updating the exit guard must not rebuild the retained canvas.
      child: _editorBody(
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
                            canSeparateInk: _inkOutsideGlass,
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
                          ),
                        ),
                      ),
                    ),
                    if (_activePane)
                      Positioned.fill(
                        child: FadeTransition(
                          opacity: _chrome,
                          child: IgnorePointer(
                            ignoring: !editor.hasSelection,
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
                Positioned.fill(child: _workspace.divider()),
              if (_activePane)
                Positioned.fill(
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
                        Positioned.fill(
                          key: const ValueKey('settings-panel-container'),
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: ValueListenableBuilder<bool>(
                              valueListenable: _settingsWarm,
                              builder: (_, warm, child) =>
                                  _EditorSettingsDrawer(
                                    visible: _settingsVisible,
                                    prebuilt: warm,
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
                                  groupId: _settingsVisibility,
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
            ],
          ),
        ),
      ),
    ),
  );
  // Collapse the secondary row synchronously. Clipboard permission requests
  // must still originate inside this user gesture, not after an animation wait.
  void _runTool(VoidCallback action, {bool collapse = true}) {
    if (_toolsActionPending || !_toolsOpening) return;
    final origin = ModalRoute.of(context);
    _toolsActionPending = true;
    if (collapse) setState(() => _toolsOpening = false);
    try {
      if (mounted && (origin == null || origin.isCurrent)) {
        _afterPencilInput(() {
          if (mounted && (origin == null || origin.isCurrent)) action();
        });
      }
    } finally {
      _toolsActionPending = false;
    }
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
        const PopupMenuItem(value: -1, child: Text('保存笔刷')),
        const PopupMenuItem(value: -2, child: Text('管理常用笔刷')),
      ],
    );
  }

  List<Widget> _secondaryTools() => [
    ToolButton(
      icon: LucideIcons.arrowLeft,
      label: '返回笔记库',
      onPressed: () => _runTool(leave),
    ),
    NoteMenuButton<ShapeKind>(
      key: _commandKey('shape'),
      connected: true,
      axis: _popoverAxis,
      toolbarBounds: () => _popoverToolbar,
      tooltip: '插入几何图形',
      icon: const Icon(LucideIcons.triangle),
      onSelected: (value) => _runTool(() => addShape(value), collapse: false),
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
          _commandSession?.anchor == _commandAnchors['insert-text'],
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
        PopupMenuItem(
          value: 'file',
          child: noteMenuRow(menuContext, LucideIcons.fileImage, '从文件插入图片'),
        ),
        PopupMenuItem(
          value: 'photos',
          child: noteMenuRow(menuContext, LucideIcons.images, '从相册插入图片'),
        ),
      ],
    ),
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
        PopupMenuItem(
          value: 'pdf',
          child: noteMenuRow(menuContext, LucideIcons.fileText, '导入 PDF'),
        ),
        PopupMenuItem(
          value: 'image',
          child: noteMenuRow(menuContext, LucideIcons.imagePlus, '导入图片页'),
        ),
        PopupMenuItem(
          value: 'export',
          child: noteMenuRow(menuContext, LucideIcons.share2, '导出 PDF / 图片'),
        ),
        PopupMenuItem(
          value: 'native',
          child: noteMenuRow(menuContext, LucideIcons.download, '导出可编辑笔记'),
        ),
      ],
    ),
    if (NoteScreenshotHost.available(context))
      ToolButton(
        key: _commandKey('screenshot'),
        icon: LucideIcons.camera,
        label: '框选截图',
        onPressed: () => _runTool(
          () => _workspace?.capture() ?? NoteScreenshotHost.capture(context),
          collapse: false,
        ),
      ),
    ToolButton(
      icon: LucideIcons.squareMenu,
      key: _commandKey('pages'),
      label: '笔记与页面',
      onLongPress: _togglePageWorkspace,
      onPressed: _togglePageWorkspace,
    ),
    if (editor.notebook.scratchpadMode)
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

  void _runUtility(VoidCallback action) {
    if (!_utilityVisible || _toolsActionPending) return;
    final origin = ModalRoute.of(context);
    _toolsActionPending = true;
    try {
      if (mounted && (origin == null || origin.isCurrent)) {
        _afterPencilInput(() {
          if (mounted && (origin == null || origin.isCurrent)) action();
        });
      }
    } finally {
      _toolsActionPending = false;
    }
  }

  Future<void> _hideToolbar() => _withPencilInput(() async {
    _commitRecentBrushColor();
    await _flushBrushSettings();
    if (!mounted || _brushSaveFailed) return;
    _cancel();
    setState(() {
      _dismissCommandPopover();
      toolbarVisible = false;
      _toolsOpening = false;
      _utilityVisible = false;
      pagesVisible = false;
      _propertyTool = null;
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
        final result = await FilePicker.platform.pickFiles(
          type: FileType.custom,
          allowedExtensions: ['png', 'jpg', 'jpeg', 'webp', 'bmp'],
          withData: true,
        );
        if (result == null || !valid()) return;
        final file = result.files.single;
        bytes = file.bytes ?? (throw const FormatException('无法读取所选文件'));
        name = file.name;
      }
      final prepared = await prepareImageImport(bytes, name);
      if (!mounted || !valid()) return;
      final crop = await showCropDialog(
        _popoverContext,
        prepared.bytes,
        paperAspect: editor.page.width / editor.page.height,
        anchor: _commandAnchor('pages'),
        axis: _popoverAxis,
        toolbar: _popoverToolbar,
      );
      if (crop == null || !valid()) return;
      final image = await media.importImage(prepared.bytes, prepared.filename);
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
      onSelected: (all) => _runUtility(() => _flipDocument(all)),
    );
  }

  Future<void> _flipDocument(bool all) => _withPencilInput(() async {
    _cancel();
    final pageId = editor.page.id;
    final sourceId = editor.page.background.assetId;
    if (all && !await _completeForCommand()) return;
    if (!mounted ||
        !_activePane ||
        editor.page.id != pageId ||
        editor.page.background.assetId != sourceId ||
        repo.restoreEpoch != _restoreEpoch) {
      return;
    }
    editor.togglePageTheme(wholeDocument: all);
  });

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
      final inputs = (
        editor.notebook.title,
        _workspace?.showPair,
        _workspace?._windows.keys.first,
        _workspace?.active,
        _workspace?.editors
            .where((e) => e != this)
            .firstOrNull
            ?.editor
            .notebook
            .title,
        editor.notebook.scratchpadMode,
        editor.pageIndex,
        editor.notebook.pages.length,
        editor.page.background,
        pagesVisible,
        _selectingPages,
        _selectedPages,
        _departingNavigationPages.length,
        _bookmarksExpanded,
        _chaptersExpanded,
        _reusablePending,
        editor.notebook.chapters,
        (pagesVisible || _bookmarksExpanded) ? editor.notebook.pages : null,
        (editor.page.size, _paperScope, editor.notebook.newPageStyle),
      );
      if (inputs != _workspaceBodyInputs) {
        _workspaceBodyInputs = inputs;
        _workspaceBody = KeyedSubtree(
          key: _entryBackUtilityKey,
          child: _utilityPanel(),
        );
      }
    }
    final content = _workspaceBody!;
    return EditorUtilityPanels(
      toolbarDock: settings['toolbarDock'] as String? ?? 'top',
      toolbarPosition: _toolbarPosition,
      toolbarGeometry: _toolbarGeometry,
      toolbarBounds: () {
        final overlay = _safeOverlayKey.currentContext?.findRenderObject();
        return overlay is RenderBox ? _toolbarGeometry.boundsIn(overlay) : null;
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
        controller: _workspaceScroll,
        primary: false,
        padding: EdgeInsets.all(padding),
        child: Builder(
          builder: (context) {
            final foreground = NoteGlassSurface.foregroundOf(context);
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
                    Row(
                      key: const ValueKey('page-navigation-controls'),
                      children: [
                        Expanded(
                          child: PageJumpControl(
                            page: _workspacePageNumber,
                            count: _workspacePageCount,
                            onNextAtEnd: () => _runUtility(_nextPage),
                            onJump: (page) =>
                                _runUtility(() => _jumpWorkspacePage(page)),
                          ),
                        ),
                        PageWorkspaceButton(
                          key: const ValueKey('page-navigation-toggle'),
                          icon: LucideIcons.panelsLeftBottom,
                          label: '页面导航',
                          selected: pagesVisible,
                          onPressed: () async {
                            setState(() {
                              pagesVisible = !pagesVisible;
                              if (!pagesVisible) _clearPageSelection();
                            });
                            if (pagesVisible &&
                                !editor.notebookComplete &&
                                !await _completeForCommand() &&
                                mounted) {
                              setState(() => pagesVisible = false);
                            }
                          },
                        ),
                      ],
                    ),
                    RetainedUtilityContent(
                      key: const ValueKey('page-navigation-section'),
                      expanded: pagesVisible,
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
                                  _pages(navigationHeight),
                                ],
                              )
                            : const Center(
                                key: ValueKey('navigation-loading'),
                                child: CircularProgressIndicator(),
                              ),
                      ),
                    ),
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
            _dismissImageProperties?.call();
            editor.setSelectionLocked(lock);
          }),
        ),
      );

  Widget _selectionBar(bool sharedGlass) {
    final objects = editor.hasSelection
        ? editor.selectedObjects
        : _selectionExitObjects;
    final revision = editor.hasSelection
        ? editor.selectionRevision
        : _selectionExitRevision;
    final one = objects.length == 1 ? objects.single : null;
    final locked = objects.every((o) => o.locked);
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
                        ToolButton(
                          compact: true,
                          icon: LucideIcons.bookmarkPlus,
                          label: '保存为素材',
                          onPressed: _reusablePending
                              ? null
                              : () => _saveReusableContent(selection: true),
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
                                _afterPencilInput(_openStrokeColorProperties),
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
                                  _dismissImageProperties?.call();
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
                            _dismissImageProperties?.call();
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
    PopupMenuItem<String> action(
      String value,
      IconData icon,
      String label, {
      bool destructive = false,
    }) => PopupMenuItem(
      value: value,
      textStyle: destructive ? noteDestructiveTextStyle : null,
      child: noteMenuRow(context, icon, label, destructive: destructive),
    );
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
      final rowsBefore = _navigationRows();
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

  List<NotePage> _navigationRows() {
    final current = editor.notebook.pages;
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

  Widget _pages(double navigationHeight) {
    final rows = _navigationRows();
    // Match the departing rows' animation, but size to live pages only.
    // The viewport is a ceiling, not reserved space below the last page.
    const rowPadding = 4.0;
    final rowHeight = math.min(246.0, navigationHeight);
    return AnimatedContainer(
      key: const ValueKey('page-navigation-rail'),
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeInOutCubic,
      height: math.min(
        navigationHeight,
        editor.notebook.pages.length * rowHeight,
      ),
      child: NotificationListener<OverscrollNotification>(
        onNotification: (notification) {
          if (notification.depth == 0 && _workspaceScroll.hasClients) {
            final position = _workspaceScroll.position;
            _workspaceScroll.jumpTo(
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
            _cancel();
            editor.reorderPage(from, to);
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
