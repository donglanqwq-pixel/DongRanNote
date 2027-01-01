part of 'editor_screen.dart';

extension _PaperActions on _EditorScreenState {
  Future<void> _openStudio() => _withPencilInput(() async {
    _cancel();
    final canvas = canvasKey.currentState;
    if (canvas == null) return;
    final page = editor.page;
    final paper = Offset.zero & page.size;
    var screen = Offset.zero & canvas.viewportSize;
    final box = canvas.context.findRenderObject();
    final bar = box is RenderBox ? _window.geometry.boundsIn(box) : null;
    if (bar != null && screen.overlaps(bar) && !bar.contains(screen.center)) {
      if (bar.top >= screen.center.dy) {
        screen = Rect.fromPoints(screen.topLeft, Offset(screen.right, bar.top));
      } else if (bar.bottom <= screen.center.dy) {
        screen = Rect.fromPoints(
          Offset(screen.left, bar.bottom),
          screen.bottomRight,
        );
      }
    }
    List<Offset> toPage(Rect r) => [
      for (final corner in [r.topLeft, r.topRight, r.bottomRight, r.bottomLeft])
        canvas.screenToPage(corner),
    ];
    final visible = visibleImageBatchArea(paper, toPage(screen));
    final area = visible.isEmpty ? paper : visible;
    final width = math.min(380.0, math.min(area.width, area.height / .8) * .8);
    final size = Size(width, width * .8);
    final objects = await showGeometryStudio(
      context,
      extent: size,
      background: page.background,
    );
    if (!mounted || objects == null || objects.isEmpty) return;
    if (editor.page.id != page.id ||
        editor.page.faceId != page.faceId ||
        canvasKey.currentState != canvas) {
      showNotice(context, '原纸面已切换，请回到目标页再插入');
      return;
    }
    // Place the visible drawing, not the studio's empty plot margins. Try
    // clear positions before covering the question or a previous answer.
    final drawing = unionBounds(objects)!;
    final occupied = [
      if (bar != null) boundsOfPoints(toPage(bar)),
      ...editor.page.objects.map(objectBounds).where(area.overlaps),
    ];
    final usable = area.deflate(area.shortestSide * .04);
    const positions = [
      Alignment.center,
      Alignment.centerRight,
      Alignment.centerLeft,
      Alignment.bottomRight,
      Alignment.bottomLeft,
      Alignment.topRight,
      Alignment.topLeft,
      Alignment.bottomCenter,
      Alignment.topCenter,
    ];
    // Keep small labels legible on a crowded sheet. If there is no clear
    // spot at a useful size, leave the full-sized group selected to move.
    var center = usable.center;
    var scale = 1.0;
    place:
    for (final factor in const [1.0, .8, .65]) {
      for (final alignment in positions) {
        final rect = alignment.inscribe(drawing.size * factor, usable);
        if (occupied.any(rect.inflate(2).overlaps)) continue;
        center = rect.center;
        scale = factor;
        break place;
      }
    }
    editor.addObjects(
      [
        for (final o in objects)
          o.copyWith(
            position:
                center +
                (o.center - drawing.center) * scale -
                o.size.center(Offset.zero),
            scaleX: o.scaleX * scale,
            scaleY: o.scaleY * scale,
          ),
      ],
      select: true,
      label: '插入动态图形',
    );
    setPencil(InputTool.move);
  });

  Future<void> _openInkReplay({bool selection = false}) =>
      _withPencilInput(() async {
        await _finishLiveEdit();
        if (!mounted) return;
        if (!await _completeForCommand() || !mounted || !_activePane) return;
        _cancel();
        final history = InkReplay(editor);
        if (!history.hasInk) {
          showNotice(context, '这张纸面还没有可回看的笔迹');
          return;
        }
        _paperState(() => _utilityVisible = false);
        final fork = await showNoteDialog<NotePage>(
          context: context,
          builder: (_) => InkReplayDialog(
            replay: history,
            media: media,
            focus: selection ? editor.selectionBounds : null,
          ),
        );
        if (!mounted || fork == null) return;
        if (!identical(history.current, editor.page)) {
          showNotice(context, '原页已更新，请重新选择回看位置');
          return;
        }
        await _changeSheet('从回看新建纸面', (_) => fork, expected: history.current);
      });

  Future<void> _prepareFold() async {
    await _finishLiveEdit();
    if (!mounted ||
        !await _completeForCommand() ||
        !_activePane ||
        !_utilityVisible) {
      return;
    }
    _cancel();
    editor.clearSelection();
    _paperState(() {
      _utilityVisible = false;
      _curtainVisible = false;
      _placingFold = true;
    });
  }

  Future<void> _changeSheet(
    String label,
    NotePage Function(NotePage) transform, {
    NotePage? expected,
  }) async {
    final page = expected ?? editor.page;
    if (!editor.notebookComplete && !await _completeForCommand()) return;
    if (!mounted ||
        !_activePane ||
        editor.page.id != page.id ||
        editor.hasTransaction) {
      return;
    }
    try {
      final next = transform(editor.page);
      if (next == editor.page) return;
      if (_tracing?.pageId == next.id &&
          (next.faceId == _tracing?.faceId ||
              !next.faces.any((f) => f.id == _tracing?.faceId))) {
        _paperState(() => _tracing = null);
      }
      editor.changePaper(next, label);
    } on FormatException catch (error) {
      showNotice(context, error.message);
    }
  }

  Future<void> _renameFace() async {
    final page = editor.page;
    final value = await requestText(context, '重命名纸面', value: page.faceName);
    if (!mounted || value == null || editor.page.faceId != page.faceId) return;
    await _changeSheet('重命名纸面', (p) => p.renameFace(value), expected: page);
  }

  Future<void> _deleteFace() async {
    final page = editor.page;
    if (!await confirmAction(
          context,
          '删除「${page.faceName}」？',
          '这张纸面的笔迹和收起的内容会一并删除，底稿和其他纸面保留。',
          action: '删除',
          destructive: true,
        ) ||
        !mounted ||
        !identical(page, editor.page)) {
      return;
    }
    await _changeSheet('删除纸面', (p) => p.removeActiveFace(), expected: page);
  }

  void _toggleFold(NotePage page, PaperFold fold) {
    _afterPencilInput(() {
      if (!editor.page.folds.contains(fold)) return;
      unawaited(
        _changeSheet(
          fold.collapsed ? '展开折痕' : '收起折痕',
          (p) => p.toggleFold(fold.id),
          expected: page,
        ),
      );
    });
  }

  List<Widget> _paperCommands({required bool wrapActions}) => [
    Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: IntrinsicHeight(
        child: Flex(
          direction: wrapActions ? Axis.vertical : Axis.horizontal,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 8,
          children: [
            for (final action in [
              PageWorkspaceButton(
                icon: LucideIcons.unfoldVertical,
                label: '折叠纸张',
                onPressed: () => _runUtility(_prepareFold),
              ),
              if (_workspace != null)
                PageWorkspaceButton(
                  icon: LucideIcons.scanLine,
                  label: '摘录台',
                  onPressed: () => _runUtility(() {
                    _paperState(() => _utilityVisible = false);
                    unawaited(_openExcerptDesk());
                  }),
                ),
            ])
              if (wrapActions) action else Expanded(child: action),
          ],
        ),
      ),
    ),
    if (editor.page.folds.isNotEmpty)
      UtilitySection(
        icon: LucideIcons.foldVertical,
        label: '本页折痕',
        expanded: _foldsExpanded,
        onPressed: () => _paperState(() => _foldsExpanded = !_foldsExpanded),
        child: Builder(
          builder: (_) {
            final page = editor.page;
            return Column(
              children: [
                for (final (index, fold) in page.folds.indexed)
                  Row(
                    children: [
                      Expanded(
                        child: _UtilityAction(
                          icon: fold.collapsed
                              ? LucideIcons.unfoldVertical
                              : LucideIcons.foldVertical,
                          label:
                              '${fold.collapsed ? '展开' : '收起'}折痕 ${index + 1}',
                          onPressed: () => _toggleFold(page, fold),
                        ),
                      ),
                      IconButton(
                        tooltip: '移除空白折痕',
                        icon: const Icon(LucideIcons.trash2, size: 17),
                        onPressed: () => _runUtility(
                          () => _changeSheet(
                            '移除折痕',
                            (p) => p.removeEmptyFold(fold.id),
                            expected: page,
                          ),
                        ),
                      ),
                    ],
                  ),
              ],
            );
          },
        ),
      ),
    UtilitySection(
      key: const ValueKey('paper-faces'),
      icon: LucideIcons.layers,
      label: '平行纸面',
      expanded: _facesExpanded,
      onPressed: () => _paperState(() => _facesExpanded = !_facesExpanded),
      child: Builder(builder: _faceControls),
    ),
    _UtilityAction(
      icon: LucideIcons.history,
      label: '笔迹时光机',
      onPressed: () => _runUtility(_openInkReplay),
    ),
  ];

  Widget _faceControls(BuildContext context) {
    final page = editor.page;
    final faces = page.faces.isEmpty
        ? [PaperFace(id: page.faceId, name: page.faceName)]
        : page.faces;
    void choose(int i) {
      if (i < 0 || i >= faces.length || i == page.activeFace) return;
      _runUtility(
        () => _changeSheet('切换纸面', (p) => p.switchFace(i), expected: page),
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (faces.length > 1)
          Row(
            children: [
              IconButton(
                tooltip: '上一纸面',
                onPressed: page.activeFace == 0
                    ? null
                    : () => choose(page.activeFace - 1),
                icon: const Icon(LucideIcons.chevronLeft, size: 18),
              ),
              Expanded(
                child: Text(
                  '${page.activeFace + 1} / ${faces.length}',
                  textAlign: TextAlign.center,
                ),
              ),
              IconButton(
                tooltip: '下一纸面',
                onPressed: page.activeFace == faces.length - 1
                    ? null
                    : () => choose(page.activeFace + 1),
                icon: const Icon(LucideIcons.chevronRight, size: 18),
              ),
            ],
          ),
        for (final (index, face) in faces.indexed)
          Row(
            children: [
              Expanded(
                child: _UtilityAction(
                  icon: index == page.activeFace
                      ? LucideIcons.check
                      : LucideIcons.layers,
                  label: face.name,
                  selected: index == page.activeFace,
                  onPressed: () => choose(index),
                ),
              ),
              if (index == page.activeFace) ...[
                IconButton(
                  tooltip: '重命名纸面',
                  onPressed: () => _runUtility(_renameFace),
                  icon: const Icon(LucideIcons.pencilLine, size: 17),
                ),
                if (faces.length > 1)
                  IconButton(
                    tooltip: '删除当前纸面',
                    onPressed: () => _runUtility(_deleteFace),
                    icon: const Icon(LucideIcons.trash2, size: 17),
                  ),
              ] else
                _traceButton(context, page, face),
            ],
          ),
        _UtilityAction(
          icon: LucideIcons.plus,
          label: '新建纸面',
          onPressed: () =>
              _runUtility(() => _changeSheet('新建纸面', (p) => p.addFace())),
        ),
      ],
    );
  }

  Widget _traceButton(BuildContext context, NotePage page, PaperFace face) {
    final ref = (pageId: page.id, faceId: face.id);
    final selected = _tracing == ref;
    return IconButton(
      isSelected: selected,
      tooltip: '${selected ? '关闭透写' : '透写'} ${face.name}',
      icon: Icon(
        selected ? LucideIcons.eye : LucideIcons.eyeOff,
        color: selected ? NoteGlassSurface.accentForegroundOf(context) : null,
        size: 19,
      ),
      onPressed: () => _paperState(() => _tracing = selected ? null : ref),
    );
  }

  EdgeInsets _paperControlInsets(BuildContext context) {
    final safe = MediaQuery.paddingOf(context);
    if (_workspace?.split != true) return safe;
    final first =
        _PaneLayout.of(context).areas.keys.first == widget.notebook.id;
    // Keep the control clear of the divider's 44-point grip, not just its rule.
    const seam = 22.0;
    if (MediaQuery.orientationOf(context) == Orientation.landscape) {
      return first ? safe.copyWith(right: seam) : safe.copyWith(left: seam);
    }
    return first ? safe.copyWith(bottom: seam) : safe.copyWith(top: seam);
  }

  /// A sibling of the canvas, so clicking a tab never starts a stroke.
  Widget _foldEdges() => Positioned.fill(
    child: FadeTransition(
      opacity: _chrome,
      child: AnimatedBuilder(
        animation: viewport,
        builder: (context, _) {
          final page = editor.page;
          final canvas = canvasKey.currentState;
          if (canvas == null) return const SizedBox.shrink();
          final accent = Theme.of(context).colorScheme.primary;
          final color = Color(paperDisplayColor(page.background));
          final mark = paperLightness(color.toARGB32()) < .5
              ? const Color(0xff9fc6fb)
              : const Color(0xff3168a9);
          return Stack(
            fit: StackFit.expand,
            children: [
              IgnorePointer(
                child: CustomPaint(
                  painter: _FoldGuides(
                    page: page,
                    view: viewport.snapshot,
                    origin: canvas.paperOrigin(editor.pageIndex),
                    color: mark,
                  ),
                ),
              ),
              LayoutBuilder(
                builder: (context, bounds) {
                  final visible = (Offset.zero & bounds.biggest).inflate(22);
                  final width = page.width * viewport.scale;
                  final inset = math.min(width / 2, 18.0);
                  final x = page.width - inset / viewport.scale;
                  final centers = <Offset>[];
                  final handles = <Widget>[];
                  for (final (i, crease) in page.creases.indexed) {
                    final center = canvas.pageToScreen(Offset(x, crease.top));
                    if (!visible.contains(center)) continue;
                    centers.add(center);
                    handles.add(
                      IconButton(
                        key: ValueKey('paper-fold-edge-$i'),
                        tooltip:
                            '${crease.fold.collapsed ? '展开' : '收起'}折痕 ${i + 1}',
                        style: IconButton.styleFrom(
                          padding: EdgeInsets.zero,
                          foregroundColor: mark,
                          visualDensity: VisualDensity.standard,
                        ),
                        onPressed: () => _toggleFold(page, crease.fold),
                        icon: DecoratedBox(
                          decoration: BoxDecoration(
                            color: Color.alphaBlend(
                              accent.withValues(alpha: .11),
                              color,
                            ),
                            borderRadius: BorderRadius.circular(7),
                            border: Border.all(
                              color: mark.withValues(alpha: .44),
                            ),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.all(5),
                            child: Icon(
                              crease.fold.collapsed
                                  ? LucideIcons.unfoldVertical
                                  : LucideIcons.foldVertical,
                              color: mark,
                              size: 16,
                            ),
                          ),
                        ),
                      ),
                    );
                  }
                  if (handles.isEmpty) return const SizedBox.shrink();
                  return Flow(
                    delegate: ToolbarHandleLayout(
                      toolbar: _window.geometry,
                      centers: centers,
                      along: Offset.fromDirection(viewport.rotation),
                      inwardReach: width - 2 * inset,
                      padding: _paperControlInsets(context),
                    ),
                    children: handles,
                  );
                },
              ),
            ],
          );
        },
      ),
    ),
  );
}

class _FoldGuides extends CustomPainter {
  const _FoldGuides({
    required this.page,
    required this.view,
    required this.origin,
    required this.color,
  });
  final NotePage page;
  final ViewportSnapshot view;
  final Offset origin;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..strokeWidth = 1;
    void rule(double y, bool collapsed) {
      final a = view.documentToScreen(origin + Offset(0, y));
      final b = view.documentToScreen(origin + Offset(page.width, y));
      if (collapsed) {
        final length = (b - a).distance;
        if (length <= 0) return;
        canvas.drawLine(
          Offset.lerp(b, a, math.min(1, 50 / length))!,
          b,
          paint..color = color.withValues(alpha: .7),
        );
      } else {
        canvas.drawLine(a, b, paint..color = color.withValues(alpha: .22));
      }
    }

    for (final (:fold, :top) in page.creases) {
      rule(top, fold.collapsed);
      if (!fold.collapsed) rule(top + fold.extent, false);
    }
  }

  @override
  bool shouldRepaint(_FoldGuides old) =>
      old.page.folds != page.folds ||
      old.origin != origin ||
      old.page.width != page.width ||
      old.view != view ||
      old.color != color;
}

/// This input surface is mounted only after choosing the paper command.
/// Horizontal strokes can mark the line first, or a single pull can do both.
class _OpenPaperGesture extends StatefulWidget {
  const _OpenPaperGesture({required this.canvasKey, required this.onEnd});
  final GlobalKey<NoteCanvasState> canvasKey;
  final VoidCallback onEnd;

  @override
  State<_OpenPaperGesture> createState() => _OpenPaperGestureState();
}

class _OpenPaperGestureState extends State<_OpenPaperGesture> {
  NoteCanvasState get sheet => widget.canvasKey.currentState!;
  int? pointer;
  NotePage? page;
  double anchor = 0, start = 0, extent = 0;
  Offset origin = Offset.zero;
  ui.Picture? snapshot;
  bool marked = false;

  @override
  void dispose() {
    snapshot?.dispose();
    super.dispose();
  }

  void _down(PointerDownEvent event) {
    if (pointer != null) {
      _clear();
      return;
    }
    final hit = sheet.dropTarget(event.localPosition);
    if (hit == null) return;
    final target = sheet.editor.notebook.pages[hit.pageIndex];
    start = hit.point.dy;
    if (!marked ||
        target != page ||
        (start - anchor).abs() * sheet.viewport.scale > 32) {
      page = target;
      anchor = start;
      for (final (:fold, :top) in target.creases) {
        if (!fold.collapsed && start >= top && start < top + fold.extent) {
          anchor = top + fold.extent;
          break;
        }
      }
      snapshot?.dispose();
      snapshot = sheet.capturePaper(hit.pageIndex);
      origin = sheet.paperOrigin(hit.pageIndex);
    }
    setState(() {
      pointer = event.pointer;
      marked = false;
    });
  }

  void _update(Offset local) {
    final delta = sheet.viewport.screenToDocument(local).dy - origin.dy - start;
    setState(() => extent = math.max(0.0, delta));
  }

  void _up(PointerUpEvent event) {
    if (pointer != event.pointer) return;
    _update(event.localPosition);
    pointer = null;
    if (extent * sheet.viewport.scale < 10) {
      setState(() {
        marked = true;
        extent = 0;
      });
      return;
    }
    _commit(math.max(48, extent));
  }

  void _commit(double amount) {
    try {
      sheet.openPaper(page!, anchor, amount);
      widget.onEnd();
    } on FormatException catch (error) {
      _clear();
      showNotice(context, error.message);
    }
  }

  void _clear() {
    setState(() {
      marked = false;
      page = null;
      extent = 0;
      pointer = null;
    });
  }

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      Listener(
        key: const ValueKey('open-paper-gesture'),
        behavior: HitTestBehavior.opaque,
        onPointerDown: _down,
        onPointerMove: (e) {
          if (pointer == e.pointer) _update(e.localPosition);
        },
        onPointerUp: _up,
        onPointerCancel: (_) => _clear(),
        child: RepaintBoundary(
          child: CustomPaint(
            painter: page == null
                ? null
                : _FoldPull(
                    picture: snapshot,
                    page: page!,
                    origin: origin,
                    view: sheet.viewport.snapshot,
                    anchor: anchor,
                    extent: extent,
                  ),
          ),
        ),
      ),
      SafeArea(
        minimum: const EdgeInsets.all(12),
        child: Align(
          alignment: Alignment.bottomCenter,
          child: NoteGlassSurface(
            radius: 14,
            child: Padding(
              padding: const EdgeInsets.only(left: 14, right: 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(LucideIcons.unfoldVertical, size: 18),
                  const SizedBox(width: 8),
                  Flexible(child: Text(marked ? '拖动折线或插入空白' : '在题间向下拉开纸张')),
                  if (marked)
                    TextButton(
                      onPressed: () => _commit(120),
                      child: const Text('插入'),
                    ),
                  IconButton(
                    tooltip: '取消折叠纸张',
                    icon: const Icon(LucideIcons.x, size: 19),
                    onPressed: widget.onEnd,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    ],
  );
}

class _FoldPull extends CustomPainter {
  const _FoldPull({
    required this.picture,
    required this.page,
    required this.origin,
    required this.view,
    required this.anchor,
    required this.extent,
  });
  final ui.Picture? picture;
  final NotePage page;
  final Offset origin;
  final ViewportSnapshot view;
  final double anchor, extent;

  @override
  void paint(Canvas canvas, Size size) {
    final paper = paperDisplayColor(page.background);
    final accent = paperLightness(paper) < .5
        ? const Color(0xff9fc6fb)
        : const Color(0xff3168a9);
    canvas.save();
    canvas.translate(view.translation.dx, view.translation.dy);
    canvas.rotate(view.rotation);
    canvas.scale(view.scale);
    canvas.translate(origin.dx, origin.dy);
    if (extent > 0) {
      canvas.drawRect(
        Rect.fromLTRB(0, anchor, page.width, page.height + extent),
        Paint()..color = Color(paper),
      );
      if (picture case final pic?) {
        canvas.save();
        canvas.clipRect(
          Rect.fromLTRB(0, anchor + extent, page.width, page.height + extent),
        );
        canvas.translate(0, extent);
        canvas.drawPicture(pic);
        canvas.restore();
      }
      canvas.drawRect(
        Rect.fromLTWH(0, anchor, page.width, extent),
        Paint()..color = accent.withValues(alpha: .06),
      );
    }
    final line = Paint()
      ..color = accent
      ..strokeWidth = 1.5 / view.scale;
    canvas.drawLine(Offset(0, anchor), Offset(page.width, anchor), line);
    if (extent > 0) {
      canvas.drawLine(
        Offset(0, anchor + extent),
        Offset(page.width, anchor + extent),
        line,
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_FoldPull old) =>
      old.extent != extent ||
      old.anchor != anchor ||
      old.page != page ||
      old.view != view;
}
