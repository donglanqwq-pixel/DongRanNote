part of 'editor_screen.dart';

/// Platform subscriptions, toolbar state and input quiet time belong to a
/// window. A second document brings its own canvas, not a second drop target.
class _EditorWindow with WidgetsBindingObserver {
  _EditorWindow(
    LibraryRepository repo, {
    required this.current,
    required this.editors,
    required this.viewId,
    required VoidCallback onCapabilities,
  }) {
    draft = PreferenceDraft(
      repo.saveSettings,
      onSettled: () {
        if (draft.failed) current()?._reportToolFailure();
      },
    );
    if (repo.settings['currentBrush'] case final Map saved) {
      try {
        brush = BrushPreset.fromJson(Map<String, dynamic>.from(saved));
      } catch (_) {
        // A malformed saved preset does not prevent opening a note.
      }
    }
    recentColors = (repo.settings['recentBrushColors'] as List? ?? [])
        .whereType<int>()
        .toSet()
        .take(8)
        .toList();
    eraser = TemporaryEraserController(
      initialTool: InputTool.values.firstWhere(
        (tool) =>
            tool.name == repo.settings['pencilTool'] &&
            tool != InputTool.disabled,
        orElse: () => InputTool.pen,
      ),
    );
    eraser.onDoubleTapSwitch = (tool) => current()?._showPencilToolSwitch(tool);
    eraser.addListener(_pencilToolChanged);
    _removeCloseGuard = appCloseGuards.add(
      save,
      hasPendingChanges: () =>
          draft.hasPending || editors().any((pane) => pane._hasPendingChanges),
    );
    WidgetsBinding.instance.addObserver(this);
    final previous = pencil.capabilities;
    pencil.initialize().then((capabilities) {
      if (!_samePencilCapabilities(previous, capabilities)) onCapabilities();
    });
    _doubleTap = pencil.doubleTaps.listen((_) => current()?._doubleTap());
    _drops = ExternalDropReceiver(
      viewId: viewId,
      pdf: true,
      accept: (point) => current()?._acceptDrop(point) ?? false,
      onBegin: (point) => current()?._beginDrop(point) ?? false,
      onDrop: (values, rejected) async {
        await current()?._receiveDrop(values, rejected);
      },
      onError: (message) {
        final pane = current();
        if (pane != null && pane.mounted) showNotice(pane.context, message);
      },
    );
    _selectionDrag = BrowserNoteDragImplementation(
      sourceAt: (point) => current()?._browserSelectionDragAt(point),
      targetAt: (id, point, commit) {
        final source = drag;
        return source != null &&
            source.id == id &&
            source.pane == current() &&
            source.pane._placeDraggedSelection(
              id,
              source.origin,
              point,
              commit,
            );
      },
      onEnd: () => drag = null,
    );
    GestureBinding.instance.pointerRouter.addGlobalRoute(_pointer);
    HardwareKeyboard.instance.addHandler(_key);
    FocusManager.instance.addEarlyKeyEventHandler(_escape);
    FocusManager.instance.addLateKeyEventHandler(_unfocusedKey);
  }

  late final VoidCallback _removeCloseGuard;
  Future<void>? _saving;
  final canLeave = ValueNotifier(false);
  final closing = ValueNotifier(false);

  // One route, one back handler, even while a second pane is entering.
  Widget guard(Widget body) => ValueListenableBuilder<bool>(
    valueListenable: canLeave,
    child: body,
    builder: (_, approved, child) => PopScope(
      canPop: approved,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop || closing.value) return;
        final pane = current();
        if (pane != null &&
            !pane._settingsBusy &&
            !pane.busy &&
            !pane._dismissEditorPanel()) {
          unawaited(pane.leave());
        }
      },
      child: child!,
    ),
  );

  Future<bool> close(
    Future<void> Function() action,
    ValueChanged<Object> onError,
  ) async {
    if (closing.value) return false;
    closing.value = true;
    try {
      await action();
      return true;
    } catch (error) {
      if (current()?.mounted == true) onError(error);
      return false;
    } finally {
      if (current()?.mounted == true) closing.value = false;
    }
  }

  AppLifecycleState lifecycleState = AppLifecycleState.resumed;
  final settingsVisibility = ValueNotifier(false);
  bool toolbarVisible = true, toolsOpening = false, utilityVisible = false;
  bool pagesVisible = false;
  late final TemporaryEraserController eraser;

  void _pencilToolChanged() {
    final pane = current();
    if (pane != null && pane.mounted) pane._toolsChanged();
  }

  ToolbarPopoverSession? commandSession;
  int commandGeneration = 0;
  InputTool? propertyTool;
  Completer<bool>? propertyExit;
  BrushPreset? propertyInitialBrush;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    lifecycleState = state;
    if (state != AppLifecycleState.resumed) held.clear();
    for (final pane in editors().toList()) {
      pane._lifecycleChanged(state);
    }
  }

  Future<void> save() =>
      _saving ??= _saveEditors().whenComplete(() => _saving = null);

  Future<void> _saveEditors() async {
    final panes = editors().toList();
    for (final pane in panes) {
      await pane._saveForClose();
    }
    // Optional position writes must not queue ahead of the other document.
    for (final pane in panes) {
      if (pane.mounted) pane._rememberPosition();
    }
  }

  final int viewId;
  final _EditorScreenState? Function() current;
  final Iterable<_EditorScreenState> Function() editors;
  final pencil = PencilBridge();
  final nativeFiles = NativeFiles();
  final geometry = FloatingToolbarGeometry();
  final scroll = ScrollController();
  final toolbarKey = GlobalKey();
  final brushAnchor = GlobalKey();
  final commandAnchors = <String, GlobalKey>{};
  final toolAnchors = {
    for (final tool in [
      InputTool.pen,
      InputTool.eraser,
      InputTool.lasso,
      InputTool.move,
    ])
      tool: GlobalKey(),
  };
  late final ExternalDropReceiver _drops;
  late final BrowserNoteDragImplementation _selectionDrag;
  late final StreamSubscription<void> _doubleTap;
  ({_EditorScreenState pane, String id, Offset origin})? drag;
  final held = <int>{};
  final _clock = GestureBinding.instance.samplingClock.stopwatch()..start();
  Duration _lastInput = Duration.zero;
  int inputGeneration = 0;
  bool get quiet =>
      _clock.elapsed - _lastInput >= const Duration(milliseconds: 400);

  void _activity() {
    inputGeneration++;
    _lastInput = _clock.elapsed;
  }

  void _pointer(PointerEvent event) {
    if (event.viewId != viewId) return;
    switch (event) {
      case PointerDownEvent():
        held.add(event.pointer);
        for (final pane in editors()) {
          pane._panelWarmup?.cancel();
          pane._panelWarmup = null;
        }
      case PointerUpEvent() || PointerCancelEvent() || PointerRemovedEvent():
        if (!held.remove(event.pointer)) return;
        if (held.isEmpty) {
          for (final pane in editors()) {
            pane._schedulePanelWarmup();
            if (pane._positionPending) pane._schedulePositionSave();
          }
        }
      case PointerMoveEvent():
        if (!held.contains(event.pointer)) return;
      default:
        return;
    }
    _activity();
  }

  bool _key(KeyEvent event) {
    if (current()?._activeWindow == true) _activity();
    return false;
  }

  KeyEventResult _escape(KeyEvent event) =>
      current()?._escape(event) ?? KeyEventResult.ignored;
  KeyEventResult _unfocusedKey(KeyEvent event) =>
      current()?._unfocusedKey(event) ?? KeyEventResult.ignored;

  void dispose() {
    _removeCloseGuard();
    canLeave.dispose();
    closing.dispose();
    WidgetsBinding.instance.removeObserver(this);
    settingsVisibility.dispose();
    GestureBinding.instance.pointerRouter.removeGlobalRoute(_pointer);
    HardwareKeyboard.instance.removeHandler(_key);
    FocusManager.instance.removeEarlyKeyEventHandler(_escape);
    FocusManager.instance.removeLateKeyEventHandler(_unfocusedKey);
    _doubleTap.cancel();
    _drops.dispose();
    _selectionDrag.dispose();
    nativeFiles.dispose();
    eraser.dispose();
    pencil.dispose();
    scroll.dispose();
    geometry.dispose();
  }

  late final PreferenceDraft draft;
  BrushPreset brush = const BrushPreset();
  late List<int> recentColors;

  void rememberColor() {
    recentColors = [
      brush.color,
      ...recentColors.where((color) => color != brush.color).take(7),
    ];
    draft.edit({'recentBrushColors': recentColors});
  }
}

/// Owns window-wide controls. Each keyed editor keeps its own document,
/// input transactions, viewport, local update guard and autosave for its lifetime.
class EditorWorkspace extends StatefulWidget {
  const EditorWorkspace({
    super.key,
    required this.initial,
    this.snapshotEntrance = false,
  });
  final EditorScreen initial;
  final bool snapshotEntrance;

  @override
  State<EditorWorkspace> createState() => _EditorWorkspaceState();
}

/// One split calculation places both documents and the divider. Only these
/// three surfaces depend on the animation, not the editor controls.
class _PaneLayout extends InheritedWidget {
  const _PaneLayout(this.areas, this.divider, {required super.child});
  final Map<String, Rect> areas;
  final Widget divider;

  static _PaneLayout of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_PaneLayout>()!;

  @override
  bool updateShouldNotify(_PaneLayout oldWidget) => true;
}

class _EditorWorkspaceState extends State<EditorWorkspace>
    with TickerProviderStateMixin {
  final captureBoundary = GlobalKey();
  late final controls = AnimationController(
    vsync: this,
    value: 1,
    duration: const Duration(milliseconds: 220),
  );
  late final chrome = controls.drive(CurveTween(curve: Curves.easeInOutCubic));

  Future<void> capture() async {
    if (!controls.isCompleted ||
        transition.isAnimating ||
        !swap.isCompleted ||
        _closing ||
        editors.any((e) => e.busy || e._inputInFlight)) {
      return;
    }
    try {
      await controls.reverse().orCancel;
      if (!mounted || ModalRoute.isCurrentOf(context) != true) return;
      await NoteScreenshotHost.capture(context, contentKey: captureBoundary);
    } on TickerCanceled {
      return;
    } finally {
      if (mounted) controls.forward();
    }
  }

  final switchKey = GlobalKey();
  late final transition = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
  );
  String? movingPane;
  bool get showPair => split && transition.status != AnimationStatus.reverse;
  final splitRatio = ValueNotifier<double>(.5);
  // Keep the paper visible even at the midpoint of the swap.
  late final swap = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 110),
    value: 1,
  );
  late final swapOpacity = Tween<double>(
    begin: .62,
    end: 1,
  ).animate(swap.drive(CurveTween(curve: Curves.easeInOutCubic)));

  Future<void> swapPanes() async {
    if (!canResize) return;
    try {
      await swap.reverse().orCancel;
      if (!mounted || !split || _closing) return;
      setState(() {
        // Map order determines both the panel order and the layout slots.
        // Editor keys, focus, window registration and divider stay unchanged.
        final first = _windows.keys.first;
        final pane = _windows.remove(first)!;
        _windows[first] = pane;
      });
    } on TickerCanceled {
      return;
    } finally {
      if (mounted) swap.forward();
    }
  }

  bool get canResize =>
      split &&
      transition.isCompleted &&
      swap.isCompleted &&
      controls.isCompleted &&
      !_closing &&
      !editors.any(
        (e) =>
            e.busy ||
            e._settingsBusy ||
            e.editor.hasTransaction ||
            e._inputInFlight ||
            e.coordinator.fingerState != FingerState.idle,
      );

  Widget _arrange(Widget panes) => LayoutBuilder(
    builder: (context, bounds) {
      final size = bounds.biggest;
      final horizontal =
          MediaQuery.orientationOf(context) == Orientation.landscape;
      final extent = horizontal ? size.width : size.height;
      // Clamp the displayed split, not the user's preference on rotation.
      final min = extent <= 0
          ? .5
          : math.min(.5, (horizontal ? 160 : 180) / extent);
      Rect area(double start, double end) => horizontal
          ? Rect.fromLTRB(start, 0, end, size.height)
          : Rect.fromLTRB(0, start, size.width, end);
      return AnimatedBuilder(
        animation: Listenable.merge([transition, splitRatio]),
        child: panes,
        builder: (_, child) {
          if (!split) {
            return _PaneLayout(
              {active: Offset.zero & size},
              const SizedBox.shrink(),
              child: child!,
            );
          }
          final first = _windows.keys.first, second = _windows.keys.last;
          final ratio = splitRatio.value.clamp(min, 1 - min);
          final t = Curves.easeInOutCubic.transform(transition.value);
          final slidingFirst = movingPane == first;
          final position = slidingFirst ? ratio * t : 1 - (1 - ratio) * t;
          final seam = position * extent;
          final start = slidingFirst ? seam - ratio * extent : 0.0;
          final end = slidingFirst ? extent : seam + (1 - ratio) * extent;
          return _PaneLayout(
            {
              first: area(start, math.max(start, seam - t)),
              second: area(seam, end),
            },
            IgnorePointer(
              ignoring: !transition.isCompleted,
              child: FadeTransition(
                opacity: chrome,
                child: Opacity(
                  opacity: t,
                  child: _SplitDivider(
                    toolbar: window.geometry,
                    horizontal: horizontal,
                    position: position,
                    ratio: ratio,
                    minimum: min,
                    maximum: 1 - min,
                    canResize: () => canResize,
                    onChanged: (value) {
                      if (canResize) {
                        splitRatio.value = value.clamp(min, 1 - min);
                      }
                    },
                  ),
                ),
              ),
            ),
            child: child!,
          );
        },
      );
    },
  );

  late final _windows = <String, EditorScreen>{
    widget.initial.notebook.id: widget.initial,
  };
  late String active = widget.initial.notebook.id;
  late final _EditorWindow window;
  GlobalObjectKey<_EditorScreenState> _key(String id) =>
      GlobalObjectKey(_windows[id]!);
  _EditorScreenState? _pane(String id) =>
      _windows.containsKey(id) ? _key(id).currentState : null;
  bool get _closing => window.closing.value;
  bool _opening = false;
  late final NoteWindowsState? host;
  late final int viewId;
  late String _caption = widget.initial.notebook.title;

  void _registerPane(String id) {
    host?.register(
      id,
      viewId: viewId,
      activate: () {
        final editor = _pane(id);
        if (!mounted || editor == null) return;
        focusPane(editor);
        if (active == id && ModalRoute.isCurrentOf(context) == true) {
          editor._editorFocus.requestFocus();
        }
      },
      prepareToClose: _prepareToClose,
    );
  }

  void _updateCaption() {
    if (viewId == 0 || host == null) return;
    final title = widget.initial.repository.catalogEntry(active)?.title;
    if (title == null || title == _caption) return;
    _caption = title;
    unawaited(host!.setTitle(viewId, title));
  }

  Future<bool> _prepareToClose() async {
    if (!mounted || _closing || editors.any((e) => e._settingsBusy)) {
      return false;
    }
    return window.close(window.save, _reportCloseError);
  }

  void _reportCloseError(Object error) {
    final failed = editors
        .where((e) => identical(e.saveError, error))
        .firstOrNull;
    if (failed == null) {
      showNotice(context, '无法关闭笔记：$error');
    } else if (failed != current || failed._utilityVisible) {
      showNotice(context, '请先重试保存「${failed.editor.notebook.title}」');
    }
  }

  bool get split => _windows.length == 2;
  _EditorScreenState? get current => _pane(active);
  Iterable<_EditorScreenState> get editors =>
      _windows.keys.map(_pane).whereType<_EditorScreenState>();

  @override
  void initState() {
    super.initState();
    host = NoteWindows.of(context);
    viewId = context.findAncestorWidgetOfExactType<View>()?.view.viewId ?? 0;
    _registerPane(active);
    if (host != null && viewId != 0) {
      widget.initial.repository.addListener(_updateCaption);
    }
    window = _EditorWindow(
      widget.initial.repository,
      current: () => current,
      editors: () => editors,
      viewId: viewId,
      onCapabilities: () {
        if (mounted) setState(() {});
      },
    );
  }

  @override
  void dispose() {
    for (final id in _windows.keys) {
      host?.unregister(id, viewId);
    }
    if (host != null && viewId != 0) {
      widget.initial.repository.removeListener(_updateCaption);
    }
    controls.dispose();
    transition.dispose();
    swap.dispose();
    splitRatio.dispose();
    window.dispose();
    super.dispose();
  }

  Future<void> openSecond({NoteLink? sourceLink}) async {
    if (split || _opening || _closing) return;
    _opening = true;
    final source = current!;
    final repo = source.repo;
    try {
      final choice = sourceLink == null
          ? await LibraryScreen.pickForSplit(
              source.context,
              repository: repo,
              currentNoteId: active,
            )
          : (id: sourceLink.noteId, hit: null, query: null);
      if (!mounted ||
          choice == null ||
          _closing ||
          _windows.containsKey(choice.id)) {
        return;
      }
      final id = choice.id;
      if (host != null && !host!.beginOpen(id)) return;
      final reservation = NotebookEditorGuard.forRepository(repo)
          .beginOpening(id);
      try {
        await reservation.ready;
        await repo.flushOrThrow(notebookId: id);
        if (!mounted || repo.restoreEpoch != source._restoreEpoch) return;
        final opening = await repo.openNotebookPage(
          id,
          initialPageId: sourceLink?.pageId ?? choice.hit?.pageId,
        );
        if (!mounted ||
            _closing ||
            !source.mounted ||
            source.busy ||
            source._inputInFlight ||
            ModalRoute.isCurrentOf(context) != true ||
            repo.restoreEpoch != source._restoreEpoch ||
            !identical(repo.catalogEntry(id), opening.entry) ||
            opening.notebook.deletedAt != null ||
            opening.entry.kind != NotebookKind.note) {
          return;
        }
        movingPane = id;
        splitRatio.value = .5;
        source._cancel();
        setState(() {
          _windows[id] = EditorScreen(
            repository: repo,
            notebook: opening.notebook,
            opening: opening,
            initialSearchHit: choice.hit,
            initialSearchQuery: choice.query,
          );
        });
        _registerPane(id);
        transition.forward(from: 0);
        await WidgetsBinding.instance.endOfFrame;
        final target = _pane(id);
        if (mounted && target != null) {
          focusPane(target);
          await guarded(context, () => repo.markOpened(id));
        }
      } finally {
        host?.endOpen(id);
        reservation.close();
      }
    } finally {
      _opening = false;
    }
  }

  void focusPane(_EditorScreenState target) {
    if (_closing ||
        target == current ||
        !target.mounted ||
        !_windows.containsKey(target.widget.notebook.id)) {
      return;
    }
    final old = current!;
    if (old._settingsBusy || old.busy) return;
    unawaited(old._finishToolEdit());
    _activate(old, target);
  }

  void _activate(_EditorScreenState old, _EditorScreenState target) {
    old._liveEdit?.close();
    old._dismissCommandPopover();
    window.propertyTool = null;
    old._finishPropertyExit(false);
    old._invalidateDrop();
    old._hidePencilToolSwitch();
    old._placingFold = false;
    old._settingsVisible = false;
    old._clearPageSelection();
    old._jumpRequest++;
    if (target._readingFont != null) old._utilityVisible = false;
    if (window.utilityVisible) target._workspaceWarm.value = true;
    target._applyFingerPreference(target.settings);
    window.pagesVisible = window.pagesVisible && target.editor.notebookComplete;
    setState(() => active = target.widget.notebook.id);
    _updateCaption();
    target._editorFocus.requestFocus();
  }

  Future<void> closePane(String id) async {
    final target = _pane(id);
    if (_closing ||
        transition.isAnimating ||
        !swap.isCompleted ||
        !split ||
        target == null ||
        editors.any((e) => e.busy || e._settingsBusy || e._inputInFlight)) {
      return;
    }
    await window.close(() async {
      await target._saveForClose();
      if (!mounted || !target.mounted) return;
      target._rememberPosition();
      await removePane(id);
    }, _reportCloseError);
  }

  Future<void> removePane(String id) async {
    final target = _pane(id);
    if (target == null || !split) return;
    if (active == id) {
      // Transfer the shared toolbar while both editor trees are mounted.
      final next = editors.firstWhere((e) => e != target);
      _activate(target, next);
      await WidgetsBinding.instance.endOfFrame;
    }
    if (!mounted || !split || !_windows.containsKey(id)) return;
    movingPane = id;
    try {
      final exit = transition.reverse();
      setState(() {});
      await exit.orCancel;
    } on TickerCanceled {
      return;
    }
    if (!mounted || !split || !_windows.containsKey(id)) return;
    final remaining = _windows.keys.firstWhere((key) => key != id);
    final next = _pane(remaining)!;

    setState(() {
      _windows.remove(id);
      next._readingFont = null;
      next._curtainVisible = false;
      active = remaining;
    });
    host?.unregister(id, viewId);
    _updateCaption();
    next._editorFocus.requestFocus();
  }

  String _visiblePaneName(
    BuildContext context,
    String name,
    String other,
    TextStyle style,
    double width,
  ) {
    final painter = TextPainter(
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      locale: Localizations.maybeLocaleOf(context),
      maxLines: 2,
    );
    bool fits(String text) {
      painter.text = TextSpan(text: text, style: style);
      painter.layout(maxWidth: math.max(0, width));
      return !painter.didExceedMaxLines;
    }

    try {
      if (fits(name)) return name;
      // Keep the part that distinguishes the two names, even after renaming
      // both with the same suffix (e.g. 题目·复核 and 解析·复核).
      final characters = name.characters.toList();
      final peer = other.characters.toList();
      final limit = math.min(characters.length, peer.length);
      var prefix = 0, suffix = 0;
      while (prefix < limit && characters[prefix] == peer[prefix]) {
        prefix++;
      }
      while (suffix < limit - prefix &&
          characters[characters.length - suffix - 1] ==
              peer[peer.length - suffix - 1]) {
        suffix++;
      }
      String abbreviated(int count) => suffix > prefix
          ? '${characters.take(count).join()}…'
          : '…${characters.skip(characters.length - count).join()}';
      var low = 0;
      var high = characters.length;
      while (low < high) {
        final count = (low + high + 1) ~/ 2;
        if (fits(abbreviated(count))) {
          low = count;
        } else {
          high = count - 1;
        }
      }
      if (low <= math.min(prefix, suffix) && prefix < limit) {
        final distinct = characters.sublist(prefix, characters.length - suffix);
        for (var n = math.min(low, distinct.length); n > 0; n--) {
          final label = '…${distinct.take(n).join()}…';
          if (fits(label)) return label;
        }
      }
      return abbreviated(low);
    } finally {
      painter.dispose();
    }
  }

  String _paneName(String id) =>
      _pane(id)?.editor.notebook.title ?? _windows[id]!.notebook.title;

  Widget _title(BuildContext context, String id, double nameWidth) {
    final name = _paneName(id);
    final other = _paneName(
      id == _windows.keys.first ? _windows.keys.last : _windows.keys.first,
    );
    final selected = id == active;
    final foreground = NoteGlassSurface.foregroundOf(context);
    final accent = NoteGlassSurface.accentOf(context);
    final style = DefaultTextStyle.of(context).style.merge(
      Theme.of(context).textTheme.bodyMedium?.copyWith(
        color: foreground,
        fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
      ),
    );
    return Expanded(
      key: ValueKey(id),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeInOutCubic,
        decoration: BoxDecoration(
          color: selected
              ? accent.withValues(alpha: .20)
              : foreground.withValues(alpha: .06),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: Semantics(
                selected: selected,
                button: true,
                child: InkWell(
                  key: ValueKey('select-pane-$id'),
                  borderRadius: BorderRadius.circular(10),
                  onTap: () {
                    final target = _pane(id);
                    if (target != null) focusPane(target);
                  },
                  child: Tooltip(
                    message: name,
                    excludeFromSemantics: true,
                    child: Container(
                      constraints: const BoxConstraints(minHeight: 44),
                      alignment: Alignment.centerLeft,
                      padding: const EdgeInsets.fromLTRB(8, 4, 0, 4),
                      child: Text(
                        _visiblePaneName(
                          context,
                          name,
                          other,
                          style,
                          nameWidth,
                        ),
                        semanticsLabel: name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: style,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            IconButton(
              key: ValueKey('close-pane-$id'),
              tooltip: '关闭笔记：$name',
              style: IconButton.styleFrom(
                fixedSize: const Size.square(44),
                minimumSize: const Size.square(44),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              icon: Icon(LucideIcons.x, size: 16, color: foreground),
              onPressed: () => closePane(id),
            ),
          ],
        ),
      ),
    );
  }

  Widget paneControl(BuildContext context, VoidCallback open) =>
      NoteContentTransition(
        key: switchKey,
        fadeThrough: true,
        child: showPair
            ? FadeTransition(
                key: const ValueKey('split-notes'),
                opacity: swapOpacity,
                child: LayoutBuilder(
                  builder: (context, bounds) {
                    final nameWidth = (bounds.maxWidth - 44) / 2 - 44 - 8;
                    return IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _title(context, _windows.keys.first, nameWidth),
                          Center(
                            child: IconButton(
                              key: const ValueKey('swap-panes'),
                              tooltip: '交换位置',
                              style: IconButton.styleFrom(
                                fixedSize: const Size.square(44),
                                minimumSize: const Size.square(44),
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              ),
                              icon: Icon(
                                MediaQuery.orientationOf(context) ==
                                        Orientation.landscape
                                    ? LucideIcons.arrowLeftRight
                                    : LucideIcons.arrowUpDown,
                                size: 18,
                                color: NoteGlassSurface.foregroundOf(context),
                              ),
                              onPressed: swapPanes,
                            ),
                          ),
                          _title(context, _windows.keys.last, nameWidth),
                        ],
                      ),
                    );
                  },
                ),
              )
            : _UtilityAction(
                icon: LucideIcons.columns2,
                label: '分屏打开',
                onPressed: open,
              ),
      );

  @override
  Widget build(BuildContext context) {
    final order = [..._windows.keys.where((id) => id != active), active];
    return window.guard(
      RepaintBoundary(
        key: captureBoundary,
        child: _EditorScaffold(
          body: AnimatedBuilder(
            animation: Listenable.merge([controls, swap, window.closing]),
            builder: (_, child) => NoteMotionInteraction(
              motion: swap,
              enabled: swap.isCompleted,
              child: AbsorbPointer(
                absorbing: _closing || !controls.isCompleted,
                child: child,
              ),
            ),
            child: EditorWindowBackground(
              repository: widget.initial.repository,
              child: _EditorEntranceSnapshot(
                enabled:
                    widget.snapshotEntrance &&
                    !kIsWeb &&
                    defaultTargetPlatform == TargetPlatform.android,
                animation: ModalRoute.of(context)?.animation,
                child: _arrange(
                  Stack(
                    fit: StackFit.expand,
                    children: [
                      for (final id in order)
                        EditorScreen(
                          key: _key(id),
                          repository: _windows[id]!.repository,
                          notebook: _windows[id]!.notebook,
                          opening: _windows[id]!.opening,
                          openingMedia: _windows[id]!.openingMedia,
                          initialSearchHit: _windows[id]!.initialSearchHit,
                          initialSearchQuery: _windows[id]!.initialSearchQuery,
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _EditorEntranceSnapshot extends StatefulWidget {
  const _EditorEntranceSnapshot({
    required this.enabled,
    required this.animation,
    required this.child,
  });

  final bool enabled;
  final Animation<double>? animation;
  final Widget child;

  @override
  State<_EditorEntranceSnapshot> createState() =>
      _EditorEntranceSnapshotState();
}

class _EditorEntranceSnapshotState extends State<_EditorEntranceSnapshot> {
  final _snapshot = SnapshotController();
  bool _interrupted = false;

  @override
  void initState() {
    super.initState();
    if (!widget.enabled || widget.animation == null) return;
    widget.animation!.addStatusListener(_statusChanged);
    // The canvas fits its initial page in a post-frame callback. Paint that
    // updated layout live once before permitting a snapshot on the next frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            !_interrupted &&
            widget.animation?.status == AnimationStatus.forward) {
          _snapshot.allowSnapshotting = true;
        }
      });
    });
  }

  void _stopSnapshot() {
    _interrupted = true;
    _snapshot.allowSnapshotting = false;
  }

  void _statusChanged(AnimationStatus status) {
    if (status != AnimationStatus.forward) _stopSnapshot();
  }

  @override
  void dispose() {
    if (widget.enabled) widget.animation?.removeStatusListener(_statusChanged);
    _snapshot.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => !widget.enabled
      ? widget.child
      : Listener(
          onPointerDown: (_) => _stopSnapshot(),
          onPointerSignal: (_) => _stopSnapshot(),
          child: SnapshotWidget(
            controller: _snapshot,
            mode: SnapshotMode.permissive,
            autoresize: true,
            child: widget.child,
          ),
        );
}

/// A narrow line remains draggable end-to-end; only the central grip needs a
/// larger touch target. Raw pointer ownership keeps a divider touch out of both
/// canvases and never requests the shared toolbar's keyboard focus.
class _SplitDivider extends StatefulWidget {
  const _SplitDivider({
    required this.toolbar,
    required this.horizontal,
    required this.position,
    required this.ratio,
    required this.minimum,
    required this.maximum,
    required this.canResize,
    required this.onChanged,
  });

  final FloatingToolbarGeometry toolbar;
  final bool horizontal;
  final double position, ratio, minimum, maximum;
  final bool Function() canResize;
  final ValueChanged<double> onChanged;

  @override
  State<_SplitDivider> createState() => _SplitDividerState();
}

class _SplitDividerState extends State<_SplitDivider> {
  int? _pointer;
  Offset? _origin, _lastTapPosition;
  Duration? _lastTap;
  double _startRatio = .5;
  bool _hovered = false, _moved = false;

  void _down(PointerDownEvent event) {
    if (_pointer != null ||
        !widget.canResize() ||
        (event.kind == PointerDeviceKind.mouse &&
            event.buttons != kPrimaryButton)) {
      return;
    }
    setState(() {
      _pointer = event.pointer;
      _origin = event.position;
      _startRatio = widget.ratio;
      _moved = false;
    });
  }

  void _move(PointerMoveEvent event, double extent) {
    if (_pointer != event.pointer || extent <= 0) return;
    final delta = event.position - _origin!;
    if (delta.distance > kTouchSlop) _moved = true;
    if (!widget.canResize()) return;
    widget.onChanged(
      _startRatio + (widget.horizontal ? delta.dx : delta.dy) / extent,
    );
  }

  void _up(PointerUpEvent event) {
    if (_pointer != event.pointer) return;
    if (!_moved && widget.canResize()) {
      final previous = _lastTap;
      if (previous != null &&
          event.timeStamp - previous <= kDoubleTapTimeout &&
          (event.position - _lastTapPosition!).distance <= kDoubleTapSlop) {
        widget.onChanged(.5);
        _lastTap = null;
      } else {
        _lastTap = event.timeStamp;
        _lastTapPosition = event.position;
      }
    } else {
      _lastTap = null;
    }
    setState(() => _pointer = null);
  }

  @override
  void didUpdateWidget(_SplitDivider oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.horizontal != widget.horizontal) {
      _pointer = null;
      _lastTap = null;
    }
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      final horizontal = widget.horizontal;
      final extent = horizontal ? bounds.maxWidth : bounds.maxHeight;
      final at = extent * widget.position;
      final color = Theme.of(context).colorScheme;
      final engaged = _hovered || _pointer != null;
      final increased = (widget.ratio + .05).clamp(
        widget.minimum,
        widget.maximum,
      );
      final decreased = (widget.ratio - .05).clamp(
        widget.minimum,
        widget.maximum,
      );
      Widget target(Widget child) => MouseRegion(
        cursor: horizontal
            ? SystemMouseCursors.resizeColumn
            : SystemMouseCursors.resizeRow,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: _down,
          onPointerMove: (event) => _move(event, extent),
          onPointerUp: _up,
          onPointerCancel: (event) {
            if (_pointer == event.pointer) setState(() => _pointer = null);
          },
          child: child,
        ),
      );

      Widget accessibleGrip(Widget child) => Semantics(
        key: const ValueKey('split-divider'),
        label: horizontal ? '左右笔记分界线' : '上下笔记分界线',
        value: '${(widget.ratio * 100).round()}%',
        increasedValue: '${(increased * 100).round()}%',
        decreasedValue: '${(decreased * 100).round()}%',
        onIncrease: () => widget.onChanged(increased),
        onDecrease: () => widget.onChanged(decreased),
        onTap: () => widget.onChanged(.5),
        hint: '拖动调节，双点恢复均分',
        child: child,
      );
      return Stack(
        children: [
          Positioned(
            left: horizontal ? at - 5 : 0,
            top: horizontal ? 0 : at - 5,
            width: horizontal ? 10 : bounds.maxWidth,
            height: horizontal ? bounds.maxHeight : 10,
            child: target(
              Center(
                child: ColoredBox(
                  color: engaged
                      ? color.primary.withValues(alpha: .65)
                      : color.onSurface.withValues(alpha: .24),
                  child: SizedBox(
                    width: horizontal ? 1.5 : double.infinity,
                    height: horizontal ? double.infinity : 1.5,
                  ),
                ),
              ),
            ),
          ),
          Positioned.fill(
            child: Flow(
              delegate: ToolbarHandleLayout(
                toolbar: widget.toolbar,
                padding: MediaQuery.paddingOf(context),
                centers: [
                  horizontal
                      ? Offset(at, bounds.maxHeight / 2)
                      : Offset(bounds.maxWidth / 2, at),
                ],
                along: horizontal ? const Offset(0, 1) : const Offset(1, 0),
              ),
              children: [
                accessibleGrip(
                  target(
                    Center(
                      child: AnimatedContainer(
                        key: const ValueKey('split-divider-grip'),
                        duration: const Duration(milliseconds: 120),
                        width: horizontal ? 12 : 40,
                        height: horizontal ? 40 : 12,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: engaged
                              ? color.primaryContainer
                              : color.surface,
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(
                            color: color.onSurface.withValues(alpha: .32),
                          ),
                        ),
                        child: Container(
                          width: horizontal ? 3 : 24,
                          height: horizontal ? 24 : 3,
                          decoration: BoxDecoration(
                            color: engaged
                                ? color.primary
                                : color.onSurfaceVariant,
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      );
    },
  );
}

/// Drive both command layers with one keyboard transition. Scaffold consumes
/// the inset exactly once, so child dialogs never subtract it a second time.
class _EditorScaffold extends StatelessWidget {
  const _EditorScaffold({required this.body});
  final Widget body;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    return TweenAnimationBuilder<double>(
      tween: Tween(end: media.viewInsets.bottom),
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOutCubic,
      child: Scaffold(body: body),
      builder: (context, inset, child) => MediaQuery(
        data: media.copyWith(
          viewInsets: media.viewInsets.copyWith(bottom: inset),
        ),
        child: child!,
      ),
    );
  }
}
