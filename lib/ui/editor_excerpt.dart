part of 'editor_screen.dart';

extension _ExcerptActions on _EditorScreenState {
  Future<void> _followExcerpt(NoteLink link) => _withPencilInput(() async {
    final workspace = _workspace;
    if (workspace == null) return;
    final entry = repo.catalogEntry(link.noteId);
    if (entry == null ||
        entry.deletedAt != null ||
        entry.kind != NotebookKind.note) {
      showNotice(context, '原笔记已不在笔记库中，摘录仍可使用。');
      return;
    }
    if (workspace._pane(link.noteId) == null) {
      if (workspace.split) {
        showNotice(context, '请先关闭另一侧笔记，再查看「${entry.title}」。');
        return;
      }
      await guarded(context, () => workspace.openSecond(sourceLink: link));
      if (!mounted || !workspace.mounted || !workspace.split) return;
      try {
        await workspace.transition.forward().orCancel;
      } on TickerCanceled {
        return;
      }
    }
    final target = workspace._pane(link.noteId);
    if (target == null || target._inputInFlight || target.busy) return;
    if (target._readingFont != null) target._exitReading();
    workspace.focusPane(target);
    if (!await target._completeForCommand() ||
        !target.mounted ||
        !target._activePane) {
      return;
    }
    final index = target.editor.pageLayout.indexOf(link.pageId);
    if (index < 0) {
      showNotice(target.context, '原页已移除，摘录仍可使用。');
      return;
    }
    target._cancel();
    target.editor.setPage(index);
    await WidgetsBinding.instance.endOfFrame;
    if (!target.mounted || target.editor.page.id != link.pageId) return;
    if (link.region case final region?) {
      target.canvasKey.currentState?.revealPageRect(region);
    }
  });

  Future<void> _openExcerptDesk() => _withPencilInput(() async {
    final workspace = _workspace;
    if (!mounted ||
        workspace == null ||
        busy ||
        _settingsBusy ||
        _readingFont != null) {
      return;
    }
    await _finishLiveEdit();
    if (!mounted) return;
    final sourcePage = editor.page;
    final sourceContentRevision = editor.committedRevision;
    final sourceSelection = List<NoteObject>.of(editor.selectionView.objects);
    if (!workspace.split) {
      await guarded(context, workspace.openSecond);
    }
    if (!mounted || !workspace.mounted || !workspace.split) return;
    try {
      await workspace.transition.forward().orCancel;
    } on TickerCanceled {
      return;
    }
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted ||
        !workspace.mounted ||
        !workspace.split ||
        editor.committedRevision != sourceContentRevision ||
        editor.page.id != sourcePage.id) {
      return;
    }
    // Opening the second note is asynchronous; both input owners must be idle.
    final destination = workspace.editors.where((e) => e != this).firstOrNull;
    if (destination == null ||
        destination.busy ||
        destination._settingsBusy ||
        destination.editor.hasTransaction) {
      return;
    }
    if (destination._readingFont != null || destination._curtainVisible) {
      showNotice(context, '请先在另一侧退出阅读或关闭答案幕布。');
      return;
    }
    await NoteCanvasState.settleEditorInput(destination.editor);
    if (!mounted || !destination.mounted || !workspace.split) return;
    _dismissCommandPopover();
    // The desk has its own input surface. Fade the ordinary selection controls
    // with the toolbar; neither can be used through the dialog.
    workspace.controls.reverse();
    try {
      await showGeneralDialog<void>(
        context: context,
        barrierDismissible: false,
        barrierColor: Colors.transparent,
        transitionDuration: const Duration(milliseconds: 220),
        pageBuilder: (context, _, _) => _ExcerptDesk(
          source: this,
          destination: destination,
          initialPage: sourcePage,
          initialSelection: sourceSelection,
        ),
        transitionBuilder: (_, animation, _, child) =>
            FadeTransition(opacity: animation, child: child),
      );
    } finally {
      if (workspace.mounted) workspace.controls.forward();
    }
  });
}

/// Exists only while the explicit excerpt command is active; ordinary canvas
/// input pays no gesture, paint, cache or listener cost.
class _ExcerptDesk extends StatefulWidget {
  const _ExcerptDesk({
    required this.source,
    required this.destination,
    required this.initialPage,
    required this.initialSelection,
  });
  final NotePage initialPage;
  final List<NoteObject> initialSelection;
  final _EditorScreenState source, destination;
  @override
  State<_ExcerptDesk> createState() => _ExcerptDeskState();
}

class _ExcerptDeskState extends State<_ExcerptDesk>
    with WidgetsBindingObserver {
  late final source = widget.source;
  late final destination = widget.destination;
  late final int sourceRevision;
  late final int destinationRevision;
  late final int epoch;
  late NotePage page = widget.initialPage;
  Rect? region;
  List<NoteObject>? selected;
  Offset? start, dragOrigin, dragPoint;
  ui.Picture? dragImage;
  Offset grabOffset = Offset.zero;
  int? pointer;
  bool working = false, closed = false;
  String? error;
  final focus = FocusNode();
  ModalRoute<dynamic>? route;

  bool get valid =>
      !closed &&
      mounted &&
      (route == null || route!.isCurrent) &&
      source.mounted &&
      destination.mounted &&
      source.repo.restoreEpoch == epoch &&
      destination.repo.restoreEpoch == epoch &&
      source.editor.revision == sourceRevision &&
      destination.editor.revision == destinationRevision &&
      source._window.lifecycleState == AppLifecycleState.resumed &&
      source._workspace?.split == true &&
      !destination.editor.hasTransaction;

  @override
  void initState() {
    super.initState();
    sourceRevision = source.editor.revision;
    destinationRevision = destination.editor.revision;
    epoch = source.repo.restoreEpoch;
    WidgetsBinding.instance.addObserver(this);
    source.editor.addListener(_changed);
    destination.editor.addListener(_changed);
    final objects = widget.initialSelection;
    if (objects.isNotEmpty) {
      selected = List.of(objects);
      region = unionBounds(objects);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    route = ModalRoute.of(context);
  }

  void _changed() {
    if (!valid && !closed) _cancel();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _cancel();
  }

  @override
  void didChangeMetrics() {
    // A resized/rotated window invalidates any in-flight screen gesture.
    _cancel();
  }

  void _cancel() {
    if (closed || !mounted) return;
    closed = true;
    Navigator.of(context).pop();
  }

  RenderBox? _box(_EditorScreenState pane) {
    final box = pane.canvasKey.currentContext?.findRenderObject();
    return box is RenderBox && box.attached ? box : null;
  }

  ({int pageIndex, Offset point})? _hit(
    _EditorScreenState pane,
    Offset global,
  ) {
    final box = _box(pane);
    if (box == null) return null;
    final local = box.globalToLocal(global);
    if (!(Offset.zero & box.size).contains(local)) return null;
    return pane.canvasKey.currentState?.dropTarget(local);
  }

  List<Offset> _corners() {
    final crop = region,
        box = _box(source),
        canvas = source.canvasKey.currentState;
    if (crop == null || box == null || canvas == null) return const [];
    // Canvas exposes coordinates of its focused page. A continuous-page crop
    // adds its true page origin before applying the same affine viewport.
    final index = source.editor.notebook.pages.indexWhere(
      (p) => p.id == page.id,
    );
    final current = source.editor.pageIndex;
    final delta = paperExcerptPageOffset(
      source.editor.notebook,
      index,
      current,
    );
    return [
      crop.topLeft,
      crop.topRight,
      crop.bottomRight,
      crop.bottomLeft,
    ].map((p) => box.localToGlobal(canvas.pageToScreen(p + delta))).toList();
  }

  void _down(PointerDownEvent event) {
    if (!valid ||
        working ||
        pointer != null ||
        (event.kind == PointerDeviceKind.mouse &&
            event.buttons != kPrimaryButton)) {
      return;
    }
    final hit = _hit(source, event.position);
    if (hit == null) return;
    pointer = event.pointer;
    final hitPage = source.editor.notebook.pages[hit.pageIndex];
    if (region != null &&
        hitPage.id == page.id &&
        region!.contains(hit.point)) {
      grabOffset = hit.point - region!.center;
      final recorder = ui.PictureRecorder();
      try {
        paintPaperExcerptPreview(
          Canvas(recorder),
          page,
          source.media,
          region!,
          selected,
        );
        dragImage?.dispose();
        dragImage = recorder.endRecording();
      } finally {
        if (recorder.isRecording) recorder.endRecording().dispose();
      }
      dragOrigin = event.position;
      dragPoint = event.position;
    } else {
      page = hitPage;
      start = hit.point;
      region = null;
      selected = null;
      error = null;
    }
    setState(() {});
  }

  void _move(PointerMoveEvent event) {
    if (pointer != event.pointer || working) return;
    if (!valid) {
      _cancel();
      return;
    }
    if (dragOrigin != null) {
      setState(() => dragPoint = event.position);
      return;
    }
    final hit = _hit(source, event.position);
    if (hit == null ||
        source.editor.notebook.pages[hit.pageIndex].id != page.id ||
        start == null) {
      return;
    }
    setState(() => region = Rect.fromPoints(start!, hit.point));
  }

  Future<void> _up(PointerUpEvent event) async {
    if (pointer != event.pointer) return;
    pointer = null;
    final dragging = dragOrigin != null;
    setState(() {
      start = null;
      dragOrigin = null;
      dragPoint = null;
    });
    if (dragging) {
      final hit = _hit(destination, event.position);
      if (hit != null) await _place(hit.pageIndex, hit.point);
    }
  }

  Future<void> _placeAutomatically() async {
    final canvas = destination.canvasKey.currentState;
    if (canvas == null) return;
    final center = canvas.viewportSize.center(Offset.zero);
    var hit = canvas.dropTarget(center);
    if (hit == null) {
      final currentPoint = canvas.screenToPage(center);
      var nearest = double.infinity;
      for (final (index, candidate)
          in destination.editor.notebook.pages.indexed) {
        final delta = paperExcerptPageOffset(
          destination.editor.notebook,
          index,
          destination.editor.pageIndex,
        );
        final point = currentPoint - delta;
        final clamped = Offset(
          point.dx.clamp(.01, candidate.width - .01),
          point.dy.clamp(.01, candidate.height - .01),
        );
        final screen = canvas.pageToScreen(clamped + delta);
        if (!(Offset.zero & canvas.viewportSize).contains(screen)) continue;
        final match = canvas.dropTarget(screen);
        final distance = (screen - center).distanceSquared;
        if (match != null && distance < nearest) {
          nearest = distance;
          hit = match;
        }
      }
    }
    if (hit == null) {
      setState(() => error = '另一侧没有可见的可编辑纸张');
      return;
    }
    await _place(hit.pageIndex, hit.point, arrange: true);
  }

  Future<void> _place(
    int pageIndex,
    Offset point, {
    bool arrange = false,
  }) async {
    final crop = region;
    if (!valid || working || crop == null || crop.isEmpty) return;
    final target = destination.editor.notebook.pages[pageIndex];
    final landing = excerptLanding(
      crop,
      target,
      point,
      grab: arrange ? Offset.zero : grabOffset,
      arrange: arrange,
    );
    setState(() {
      working = true;
      error = null;
    });
    try {
      final service = PaperExcerptService(source.media);
      final excerpt = selected != null
          ? service.selection(
              note: source.editor.notebook,
              page: page,
              objects: selected!,
              targetBackground: target.background,
            )
          : await service.crop(
              note: source.editor.notebook,
              page: page,
              region: crop,
              isCurrent: () => valid,
              targetBackground: target.background,
            );
      if (!valid) return;
      final objects = excerpt.placed(landing.center, scale: landing.scale);
      // Invalidate before the controller notification: this is our one commit.
      closed = true;
      try {
        destination.editor.addObjectsToPage(
          target.id,
          objects,
          select: true,
          label: '摘录',
        );
        source._workspace?.focusPane(destination);
        if (arrange) {
          final canvas = destination.canvasKey.currentState;
          final bounds = destination.editor.selectionBounds;
          if (canvas != null && bounds != null) {
            final layout = destination._selectionLayout(
              canvas.pageRectToScreen(bounds),
            );
            final view = layout.revealTarget(canvas.viewportSize);
            if (view != null) {
              canvas.revealPageRect(
                bounds,
                screenCenter: view.center,
                scaleFactor: view.scale,
              );
            }
          }
        }
      } catch (_) {
        closed = false;
        rethrow;
      }
      if (mounted) Navigator.of(context).pop();
    } catch (failure) {
      if (!mounted || closed) return;
      setState(() {
        working = false;
        error = '摘录未完成：$failure';
      });
    }
  }

  @override
  void dispose() {
    closed = true;
    source.editor.removeListener(_changed);
    destination.editor.removeListener(_changed);
    dragImage?.dispose();
    WidgetsBinding.instance.removeObserver(this);
    focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    var corners = _corners();
    final hit = dragPoint == null ? null : _hit(destination, dragPoint!);
    if (hit != null && region != null) {
      final box = _box(destination),
          canvas = destination.canvasKey.currentState;
      if (box != null && canvas != null) {
        final landing = excerptLanding(
          region!,
          destination.editor.notebook.pages[hit.pageIndex],
          hit.point,
          grab: grabOffset,
        );
        final offset = paperExcerptPageOffset(
          destination.editor.notebook,
          hit.pageIndex,
          destination.editor.pageIndex,
        );
        corners =
            [
                  region!.topLeft,
                  region!.topRight,
                  region!.bottomRight,
                  region!.bottomLeft,
                ]
                .map(
                  (p) => box.localToGlobal(
                    canvas.pageToScreen(
                      landing.center +
                          offset +
                          (p - region!.center) * landing.scale,
                    ),
                  ),
                )
                .toList();
      }
    }
    final overlay = context.findRenderObject();
    final local = corners
        .map((p) => overlay is RenderBox ? overlay.globalToLocal(p) : p)
        .toList();
    final drag = hit != null
        ? Offset.zero
        : dragPoint != null && dragOrigin != null
        ? dragPoint! - dragOrigin!
        : Offset.zero;
    return Material(
      type: MaterialType.transparency,
      child: Focus(
        focusNode: focus,
        autofocus: true,
        onKeyEvent: (_, event) {
          if (event is KeyDownEvent &&
              event.logicalKey == LogicalKeyboardKey.escape) {
            _cancel();
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: Stack(
          fit: StackFit.expand,
          children: [
            Listener(
              behavior: HitTestBehavior.opaque,
              onPointerDown: _down,
              onPointerMove: _move,
              onPointerUp: _up,
              onPointerCancel: (_) => setState(() {
                pointer = null;
                start = null;
                dragOrigin = null;
                dragPoint = null;
              }),
              child: CustomPaint(
                painter: _ExcerptOutline(
                  local,
                  drag,
                  NoteGlassSurface.accentOf(context),
                  preview: dragOrigin == null ? null : dragImage,
                  region: region,
                ),
              ),
            ),
            Align(
              alignment: Alignment.bottomCenter,
              child: SafeArea(
                minimum: const EdgeInsets.all(12),
                child: NoteGlassSurface(
                  radius: 16,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (error != null)
                          Padding(
                            padding: const EdgeInsets.all(8),
                            child: Text(error!),
                          ),
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Flexible(
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                ),
                                child: Text(
                                  region == null ? '在原稿上框选' : '拖到另一侧',
                                  style: Theme.of(context).textTheme.labelLarge,
                                ),
                              ),
                            ),
                            IconButton(
                              tooltip: '重新框选',
                              icon: const Icon(LucideIcons.scan, size: 20),
                              onPressed: working
                                  ? null
                                  : () => setState(() {
                                      region = null;
                                      selected = null;
                                      error = null;
                                    }),
                            ),
                            if (working)
                              const SizedBox.square(
                                dimension: 44,
                                child: Padding(
                                  padding: EdgeInsets.all(12),
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                ),
                              )
                            else
                              IconButton(
                                tooltip: '放到另一侧',
                                icon: const Icon(
                                  LucideIcons.copyPlus,
                                  size: 20,
                                ),
                                onPressed: region == null
                                    ? null
                                    : _placeAutomatically,
                              ),
                            IconButton(
                              tooltip: '取消摘录',
                              icon: const Icon(LucideIcons.x, size: 20),
                              onPressed: _cancel,
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ExcerptOutline extends CustomPainter {
  _ExcerptOutline(
    this.corners,
    this.drag,
    this.color, {
    this.preview,
    this.region,
  });
  final ui.Picture? preview;
  final Rect? region;
  final List<Offset> corners;
  final Offset drag;
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    if (corners.length != 4) return;
    final path = Path()..addPolygon(corners, true);
    canvas.drawPath(path, Paint()..color = color.withValues(alpha: .09));
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5,
    );
    if (preview != null && region != null) {
      final ghost = path.shift(drag);
      canvas.save();
      canvas.translate(corners.first.dx + drag.dx, corners.first.dy + drag.dy);
      final edge = corners[1] - corners[0];
      canvas.rotate(math.atan2(edge.dy, edge.dx));
      canvas.scale(
        edge.distance / region!.width,
        (corners[3] - corners[0]).distance / region!.height,
      );
      canvas.translate(-region!.left, -region!.top);
      canvas.drawPicture(preview!);
      canvas.restore();
      canvas.drawPath(ghost, Paint()..color = color.withValues(alpha: .23));
      canvas.drawPath(
        ghost,
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2,
      );
    }
  }

  @override
  bool shouldRepaint(_ExcerptOutline oldDelegate) => true;
}
