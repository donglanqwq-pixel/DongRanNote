part of 'editor_screen.dart';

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
        editors.any((e) => e.busy || e.coordinator.hasActiveTransaction)) {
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
  final scroll = ScrollController();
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
            e._leaving ||
            e.editor.hasTransaction ||
            e.coordinator.hasActiveTransaction ||
            e.coordinator.fingerState != FingerState.idle,
      );

  // Clamp the visible geometry, not the stored preference: rotation and a
  // temporarily narrow window must not discard the user's chosen proportion.
  double clampSplitRatio(double ratio, Size size, bool horizontal) {
    final extent = horizontal ? size.width : size.height;
    final minimum = math.min(horizontal ? 160.0 : 180.0, extent / 2);
    if (extent <= 0) return .5;
    return ratio.clamp(minimum / extent, 1 - minimum / extent);
  }

  double effectiveSplitRatio(Size size, bool horizontal) =>
      clampSplitRatio(splitRatio.value, size, horizontal);

  void resizeSplit(double ratio, Size size, bool horizontal) {
    if (!canResize) return;
    splitRatio.value = clampSplitRatio(ratio, size, horizontal);
  }

  Widget divider() => AnimatedBuilder(
    animation: Listenable.merge([transition, splitRatio]),
    builder: (context, _) {
      if (!split) return const SizedBox.shrink();
      return LayoutBuilder(
        builder: (context, bounds) {
          final horizontal =
              MediaQuery.orientationOf(context) == Orientation.landscape;
          final ratio = effectiveSplitRatio(bounds.biggest, horizontal);
          final t = Curves.easeInOutCubic.transform(transition.value);
          final firstMoving = movingPane == _windows.keys.first;
          final position = firstMoving ? ratio * t : 1 - (1 - ratio) * t;
          return IgnorePointer(
            ignoring: !transition.isCompleted || _closing,
            child: FadeTransition(
              opacity: chrome,
              child: Opacity(
                opacity: t,
                child: _SplitDivider(
                  horizontal: horizontal,
                  position: position,
                  ratio: ratio,
                  minimum: clampSplitRatio(0, bounds.biggest, horizontal),
                  maximum: clampSplitRatio(1, bounds.biggest, horizontal),
                  canResize: () => canResize,
                  onChanged: (value) =>
                      resizeSplit(value, bounds.biggest, horizontal),
                ),
              ),
            ),
          );
        },
      );
    },
  );

  late final _windows = <String, EditorScreen>{
    widget.initial.notebook.id: widget.initial,
  };
  final _keys = <String, GlobalKey<_EditorScreenState>>{};
  late String active = widget.initial.notebook.id;
  final toolbarKey = GlobalKey();
  final brushAnchor = GlobalKey();
  final toolAnchors = <InputTool, GlobalKey>{};
  final commandAnchors = <String, GlobalKey>{};
  final geometry = FloatingToolbarGeometry();
  final pencil = PencilBridge();
  final liveTools = <String, dynamic>{};
  final _closingState = ValueNotifier(false);
  bool get _closing => _closingState.value;
  bool _opening = false;
  late final NoteWindowsState? host;
  late final int viewId;
  late String _caption = widget.initial.notebook.title;

  void _registerPane(String id) {
    host?.register(
      id,
      viewId: viewId,
      activate: () {
        final editor = _keys[id]?.currentState;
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
    setClosing(true);
    try {
      for (final editor in editors.toList()) {
        await editor._saveForClose();
        if (editor.mounted) editor._rememberPosition();
      }
      return true;
    } catch (error) {
      if (mounted) _reportCloseError(error);
      return false;
    } finally {
      setClosing(false);
    }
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
  _EditorScreenState? get current => _keys[active]?.currentState;
  Iterable<_EditorScreenState> get editors => _keys.values
      .map((key) => key.currentState)
      .whereType<_EditorScreenState>();

  @override
  void initState() {
    super.initState();
    host = NoteWindows.of(context);
    viewId = context.findAncestorWidgetOfExactType<View>()?.view.viewId ?? 0;
    _registerPane(active);
    if (host != null && viewId != 0) {
      widget.initial.repository.addListener(_updateCaption);
    }
    final previousCapabilities = pencil.capabilities;
    pencil.initialize().then((capabilities) {
      // Unsupported platforms return the same default capabilities. Avoid
      // rebuilding every editor during entrance for that unchanged result.
      if (mounted &&
          !_samePencilCapabilities(previousCapabilities, capabilities)) {
        setState(() {});
      }
    });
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
    _closingState.dispose();
    scroll.dispose();
    pencil.dispose();
    geometry.dispose();
    super.dispose();
  }

  Future<void> openSecond() async {
    if (split || _opening || _closing) return;
    _opening = true;
    final source = current!;
    final repo = source.repo;
    try {
      final choice = await LibraryScreen.pickForSplit(
        source.context,
        repository: repo,
        currentNoteId: active,
      );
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
          initialPageId: choice.hit?.pageId,
        );
        if (!mounted ||
            _closing ||
            !source.mounted ||
            source.busy ||
            source._leaving ||
            source.coordinator.hasActiveTransaction ||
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
        final target = _keys[id]?.currentState;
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
    if (old._settingsBusy || old.busy || old._leaving) return;
    old._commitRecentBrushColor();
    old._dismissImageProperties?.call();
    old._dismissCommandPopover();
    old._propertyTool = null;
    old._finishPropertyExit(false);
    old._invalidateDrop();
    old._hidePencilToolSwitch();
    old._settingsVisible = false;
    old._clearPageSelection();
    unawaited(old._flushBrushSettings());
    target._adoptTools(old);
    target._utilityVisible = old._utilityVisible;
    target.pagesVisible = old.pagesVisible && target.editor.notebookComplete;
    old._utilityVisible = false;
    old.pagesVisible = false;
    setState(() => active = target.widget.notebook.id);
    _updateCaption();
    target._editorFocus.requestFocus();
  }

  void setClosing(bool value) {
    if (mounted) _closingState.value = value;
  }

  Future<void> closePane(String id) async {
    final target = _keys[id]?.currentState;
    if (_closing ||
        transition.isAnimating ||
        !swap.isCompleted ||
        !split ||
        target == null ||
        editors.any(
          (e) =>
              e.busy ||
              e._settingsBusy ||
              e._leaving ||
              e.coordinator.hasActiveTransaction,
        )) {
      return;
    }
    setClosing(true);
    try {
      await target._saveForClose();
      if (!mounted || !target.mounted) return;
      target._rememberPosition();
      await removePane(id);
    } catch (error) {
      if (mounted) _reportCloseError(error);
    } finally {
      setClosing(false);
    }
  }

  Future<void> removePane(String id) async {
    final target = _keys[id]?.currentState;
    if (target == null || !split) return;
    if (active == id) {
      // Transfer the shared toolbar while both editor trees are mounted.
      final next = editors.firstWhere((e) => e != target);
      next._adoptTools(target);
      next._utilityVisible = target._utilityVisible;
      target._utilityVisible = false;
      setState(() => active = next.widget.notebook.id);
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
    final next = _keys[remaining]!.currentState!;

    setState(() {
      _windows.remove(id);
      _keys.remove(id);
      active = remaining;
    });
    host?.unregister(id, viewId);
    _updateCaption();
    next._editorFocus.requestFocus();
  }

  Future<void> saveOthers(_EditorScreenState source) async {
    for (final other in editors.toList()) {
      if (other == source) continue;
      await other._saveForClose();
      if (other.mounted) other._rememberPosition();
    }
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
      _keys[id]?.currentState?.editor.notebook.title ??
      _windows[id]!.notebook.title;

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
                    final target = _keys[id]?.currentState;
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
    return RepaintBoundary(
      key: captureBoundary,
      child: _EditorScaffold(
        body: AnimatedBuilder(
          animation: Listenable.merge([controls, swap, _closingState]),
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
              child: Stack(
                fit: StackFit.expand,
                children: [
                  for (final id in order)
                    EditorScreen(
                      key: _keys.putIfAbsent(
                        id,
                        () => GlobalKey<_EditorScreenState>(),
                      ),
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
    required this.horizontal,
    required this.position,
    required this.ratio,
    required this.minimum,
    required this.maximum,
    required this.canResize,
    required this.onChanged,
  });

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
          Positioned(
            left: horizontal ? at - 22 : (bounds.maxWidth - 44) / 2,
            top: horizontal ? (bounds.maxHeight - 44) / 2 : at - 22,
            width: 44,
            height: 44,
            child: accessibleGrip(
              target(
                Center(
                  child: AnimatedContainer(
                    key: const ValueKey('split-divider-grip'),
                    duration: const Duration(milliseconds: 120),
                    width: horizontal ? 12 : 40,
                    height: horizontal ? 40 : 12,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: engaged ? color.primaryContainer : color.surface,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(
                        color: color.onSurface.withValues(alpha: .32),
                      ),
                    ),
                    child: Container(
                      width: horizontal ? 3 : 24,
                      height: horizontal ? 24 : 3,
                      decoration: BoxDecoration(
                        color: engaged ? color.primary : color.onSurfaceVariant,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                ),
              ),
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
