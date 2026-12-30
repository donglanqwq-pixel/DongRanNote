part of 'note_snapshots_dialog.dart';

class _SnapshotContinuousPreview extends StatefulWidget {
  const _SnapshotContinuousPreview({
    super.key,
    required this.pageIds,
    required this.activePage,
    required this.jumpSerial,
    required this.pages,
    required this.onViewport,
  });

  final List<String> pageIds;
  final String activePage;
  final int jumpSerial;
  final Map<String, _ReadyPage> pages;
  final void Function(String active, Set<String> visible) onViewport;

  @override
  State<_SnapshotContinuousPreview> createState() =>
      _SnapshotContinuousPreviewState();
}

class _SnapshotContinuousPreviewState extends State<_SnapshotContinuousPreview>
    with SingleTickerProviderStateMixin {
  final _view = TransformationController();
  final _sizes = <String, Size>{};
  final _backgrounds = <String, PageBackground>{};
  final _held = <_ReadyPage>{};
  final _jumpOrigins = <_ReadyPage>{};
  late final _motion =
      AnimationController(
          vsync: this,
          duration: const Duration(milliseconds: 220),
        )
        ..addListener(_animate)
        ..addStatusListener(_animationStatus);
  ContinuousPageLayout? _layout;
  List<String>? _layoutIds;
  final _indices = <String, int>{};
  double _minimumFit = 1;
  Matrix4Tween? _tween;
  Size _viewport = Size.zero;
  Size? _fallback;
  String? _jumpTarget;
  String? _lastActive;
  Set<String> _lastVisible = const {};
  bool _configured = false;
  bool _needsJump = false;
  bool _reportScheduled = false;
  bool _configuring = false;

  @override
  void initState() {
    super.initState();
    _view.addListener(_viewChanged);
  }

  @override
  void didUpdateWidget(covariant _SnapshotContinuousPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.jumpSerial != widget.jumpSerial) {
      final layout = _layout;
      final visibleIds = layout == null
          ? <String>{}
          : {
              for (final index in layout.visiblePages(_visibleRect, margin: 0))
                layout.pages[index].id,
            };
      // Pin before build's virtualized retention pass: the workspace may have
      // already evicted these images from its LRU to prepare the destination.
      _jumpOrigins
        ..clear()
        ..addAll(_held.where((ready) => visibleIds.contains(ready.page.id)));
      _jumpTarget = widget.activePage;
      _needsJump = true;
    }
  }

  double _fit(Size page) => math
      .min(
        math.max(1, _viewport.width - 24) / page.width,
        math.max(1, _viewport.height - 24) / page.height,
      )
      .clamp(.0001, 100.0);

  Matrix4 _centered(Offset center, double scale) => Matrix4.identity()
    ..translateByDouble(
      _viewport.width / 2 - center.dx * scale,
      _viewport.height / 2 - center.dy * scale,
      0,
      1,
    )
    ..scaleByDouble(scale, scale, scale, 1);

  Rect get _visibleRect {
    final first = _view.toScene(Offset.zero);
    final last = _view.toScene(Offset(_viewport.width, _viewport.height));
    return Rect.fromPoints(first, last);
  }

  int _nearestPage(ContinuousPageLayout layout, Offset point) {
    // pageAt also checks x, whereas a horizontally panned viewport still has
    // an active page. Choose by the center's vertical distance to the paper.
    var low = 0, high = layout.bounds.length - 1;
    while (low < high) {
      final middle = (low + high) ~/ 2;
      final boundary =
          (layout.bounds[middle].bottom + layout.bounds[middle + 1].top) / 2;
      if (point.dy < boundary) {
        high = middle;
      } else {
        low = middle + 1;
      }
    }
    return low;
  }

  void _configure(Size viewport) {
    final oldLayout = _layout;
    final oldViewport = _viewport;
    final oldCenter = _configured
        ? _view.toScene(Offset(oldViewport.width / 2, oldViewport.height / 2))
        : null;
    final oldIndex =
        oldLayout == null || oldLayout.pages.isEmpty || oldCenter == null
        ? null
        : _nearestPage(oldLayout, oldCenter);
    final anchorId = oldIndex == null ? null : oldLayout!.pages[oldIndex].id;
    final anchorOffset = oldIndex == null
        ? Offset.zero
        : oldCenter! - oldLayout!.bounds[oldIndex].center;
    var changed = viewport != _viewport || oldLayout == null;
    _viewport = viewport;
    for (final ready in widget.pages.values) {
      final size = ready.page.size;
      final background = ready.page.background;
      final previous = _backgrounds[ready.page.id];
      if (previous?.kind != background.kind ||
          previous?.assetId != background.assetId ||
          previous?.sourcePage != background.sourcePage ||
          previous?.markdownContinuous != background.markdownContinuous) {
        changed = true;
      }
      _backgrounds[ready.page.id] = background;
      _fallback ??= size;
      if (_sizes[ready.page.id] != size) {
        _sizes[ready.page.id] = size;
        changed = true;
      }
    }
    final fallback = _fallback ?? const Size(595, 842);
    if (!identical(_layoutIds, widget.pageIds)) {
      if (oldLayout == null ||
          oldLayout.pages.length != widget.pageIds.length ||
          Iterable<int>.generate(widget.pageIds.length)
              .any((i) => oldLayout.pages[i].id != widget.pageIds[i])) {
        changed = true;
      }
      _layoutIds = widget.pageIds;
    }
    if (!changed) return;
    final pages = [
      for (final id in widget.pageIds)
        NotePage(
          id: id,
          width: (_sizes[id] ?? fallback).width,
          height: (_sizes[id] ?? fallback).height,
          background: _backgrounds[id] ?? const PageBackground(),
        ),
    ];
    // Preserve the fitted page's 12px viewport margin without allowing a
    // particularly wide page elsewhere to stretch every inter-page gap.
    final layout = ContinuousPageLayout(
      pages,
      gap: math.max(24, 12 / _fit(fallback) + .01),
    );
    _layout = layout;
    _indices
      ..clear()
      ..addEntries([
        for (var i = 0; i < pages.length; i++) MapEntry(pages[i].id, i),
      ]);
    _minimumFit = pages.fold<double>(
      _fit(fallback),
      (minimum, page) => math.min(minimum, _fit(page.size)),
    );
    if (pages.isEmpty) return;
    _configuring = true;
    try {
      final anchor = _indices[anchorId] ?? -1;
      if (!_configured || anchor < 0) {
        final index = _indices[widget.activePage] ?? 0;
        _view.value = _centered(
          layout.bounds[index].center,
          _fit(pages[index].size),
        );
        _configured = true;
      } else {
        final oldScale = _view.value.getMaxScaleOnAxis();
        final previousFit = _fitForViewport(
          oldLayout!.pages[oldIndex!].size,
          oldViewport,
        );
        final fitted = (oldScale - previousFit).abs() < .00001;
        _view.value = _centered(
          layout.bounds[anchor].center + anchorOffset,
          fitted ? _fit(pages[anchor].size) : oldScale,
        );
      }
      // Rebase any running navigation after newly discovered page sizes.
      if (_jumpTarget != null) _needsJump = true;
    } finally {
      _configuring = false;
    }
    _scheduleReport();
  }

  double _fitForViewport(Size page, Size viewport) => math
      .min(
        math.max(1, viewport.width - 24) / page.width,
        math.max(1, viewport.height - 24) / page.height,
      )
      .clamp(.0001, 100.0);

  void _jump() {
    _needsJump = false;
    final layout = _layout;
    final id = _jumpTarget ?? widget.activePage;
    final index = _indices[id] ?? -1;
    if (layout == null || index < 0) return;
    _motion.stop();
    _jumpTarget = id;
    final target = _centered(
      layout.bounds[index].center,
      _fit(layout.pages[index].size),
    );
    if (MediaQuery.disableAnimationsOf(context)) {
      _view.value = target;
      _jumpTarget = null;
      _jumpOrigins.clear();
      _scheduleReport();
      return;
    }
    final begin = _view.value.clone();
    final distance =
        (MatrixUtils.transformPoint(begin, layout.bounds[index].center) -
                Offset(_viewport.width / 2, _viewport.height / 2))
            .distance;
    if (distance > _viewport.height * 2) {
      // A distant jump animates the final viewport, not every intervening
      // page; otherwise a long notebook would eagerly decode along the route.
      final scale = target.getMaxScaleOnAxis();
      _view.value = _centered(
        layout.bounds[index].center - Offset(0, _viewport.height * .2 / scale),
        scale,
      );
    }
    _tween = Matrix4Tween(begin: _view.value.clone(), end: target);
    _motion.forward(from: 0);
    _scheduleReport();
  }

  void _animate() {
    final tween = _tween;
    if (tween != null) {
      _view.value = tween.transform(
        Curves.easeInOutCubic.transform(_motion.value),
      );
    }
  }

  void _animationStatus(AnimationStatus status) {
    if (status != AnimationStatus.completed || !mounted) return;
    _jumpTarget = null;
    _jumpOrigins.clear();
    setState(() {});
    _scheduleReport();
  }

  void _interruptJump() {
    _motion.stop();
    _jumpTarget = null;
    _jumpOrigins.clear();
    _needsJump = false;
    _scheduleReport();
  }

  void _viewChanged() {
    if (!mounted || _configuring) return;
    _clampView();
    setState(() {});
    _scheduleReport();
  }

  void _clampView() {
    final layout = _layout;
    if (layout == null || layout.pages.isEmpty) return;
    final matrix = _view.value;
    final scale = matrix.getMaxScaleOnAxis();
    final width = layout.size.width * scale;
    final x = width <= _viewport.width
        ? (_viewport.width - width) / 2
        : matrix.entry(0, 3).clamp(_viewport.width - width - 12, 12.0);
    // Leave enough edge margin to center either endpoint page, without
    // allowing the document to disappear past the top or bottom of the view.
    final minimumY = math.min(
      _viewport.height - layout.size.height * scale - 12,
      _viewport.height / 2 - layout.bounds.last.center.dy * scale,
    );
    final maximumY = math.max(
      12.0,
      _viewport.height / 2 - layout.bounds.first.center.dy * scale,
    );
    final y = matrix.entry(1, 3).clamp(minimumY, maximumY);
    if ((x - matrix.entry(0, 3)).abs() < .00001 &&
        (y - matrix.entry(1, 3)).abs() < .00001) {
      return;
    }
    _configuring = true;
    try {
      _view.value = matrix.clone()
        ..setEntry(0, 3, x)
        ..setEntry(1, 3, y);
    } finally {
      _configuring = false;
    }
  }

  void _scheduleReport() {
    if (_reportScheduled) return;
    _reportScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _reportScheduled = false;
      final layout = _layout;
      if (!mounted || !_configured || layout == null || layout.pages.isEmpty) {
        return;
      }
      final visible = _jumpTarget == null
          ? {
              for (final i in layout.visiblePages(_visibleRect, margin: 0))
                layout.pages[i].id,
            }
          : {_jumpTarget!};
      final active =
          _jumpTarget ??
          layout.pages[_nearestPage(layout, _visibleRect.center)].id;
      // Report the nearest page even when panning briefly through a gap.
      visible.add(active);
      if (_lastActive == active &&
          _lastVisible.length == visible.length &&
          _lastVisible.containsAll(visible)) {
        return;
      }
      _lastActive = active;
      _lastVisible = Set.of(visible);
      widget.onViewport(active, Set.unmodifiable(visible));
    });
  }

  void _scroll(PointerSignalEvent event) {
    if (event is! PointerScrollEvent ||
        event.kind == PointerDeviceKind.trackpad) {
      return;
    }
    GestureBinding.instance.pointerSignalResolver.register(event, (_) {
      if (!mounted) return;
      _interruptJump();
      if (HardwareKeyboard.instance.isControlPressed) {
        final maximum = math.max(
          6.0,
          _fit(_fallback ?? const Size(595, 842)) * 6,
        );
        final scale =
            (_view.value.getMaxScaleOnAxis() *
                    math.exp(-event.scrollDelta.dy / 200))
                .clamp(_minimumFit, maximum);
        final point = _view.toScene(event.localPosition);
        _view.value = Matrix4.identity()
          ..translateByDouble(
            event.localPosition.dx - point.dx * scale,
            event.localPosition.dy - point.dy * scale,
            0,
            1,
          )
          ..scaleByDouble(scale, scale, scale, 1);
      } else {
        final matrix = _view.value.clone();
        matrix.setEntry(0, 3, matrix.entry(0, 3) - event.scrollDelta.dx);
        matrix.setEntry(1, 3, matrix.entry(1, 3) - event.scrollDelta.dy);
        _view.value = matrix;
      }
    });
  }

  void _retain(Set<_ReadyPage> next) {
    for (final ready in next.difference(_held)) {
      ready.attach();
    }
    for (final ready in _held.difference(next)) {
      ready.detach();
    }
    _held
      ..clear()
      ..addAll(next);
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (_, constraints) {
      if (!constraints.biggest.isFinite || constraints.biggest.isEmpty) {
        return const SizedBox.shrink();
      }
      _configure(constraints.biggest);
      final layout = _layout!;
      if (layout.pages.isEmpty) return const SizedBox.shrink();
      if (_needsJump) {
        // Layout has to settle before notifying the viewer's own listeners.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _needsJump) _jump();
        });
      }
      final visible = layout.visiblePages(_visibleRect, margin: 0).toSet();
      final targetIndex = _jumpTarget == null
          ? -1
          : (_indices[_jumpTarget] ?? -1);
      if (targetIndex >= 0) visible.add(targetIndex);
      final origins = {for (final ready in _jumpOrigins) ready.page.id: ready};
      final readyPages = <int, _ReadyPage>{};
      for (final index in visible) {
        final id = layout.pages[index].id;
        final ready = widget.pages[id] ?? origins[id];
        if (ready != null) readyPages[index] = ready;
      }
      _retain({...readyPages.values, ..._jumpOrigins});
      final foreground = NoteGlassSurface.foregroundOf(context);
      final fit = _fit(_fallback ?? const Size(595, 842));
      BorderRadius radius(int index) => BorderRadius.vertical(
        top: layout.joinsNext(index - 1)
            ? Radius.zero
            : const Radius.circular(6),
        bottom: layout.joinsNext(index)
            ? Radius.zero
            : const Radius.circular(6),
      );
      Border border(int index) {
        final side = BorderSide(color: foreground.withValues(alpha: .12));
        final hidden = side.copyWith(style: BorderStyle.none);
        return Border(
          left: side,
          right: side,
          top: layout.joinsNext(index - 1) ? hidden : side,
          bottom: layout.joinsNext(index) ? hidden : side,
        );
      }

      return ClipRect(
        child: Stack(
          fit: StackFit.expand,
          children: [
            InteractiveViewer(
              key: const ValueKey('snapshot-continuous-viewer'),
              transformationController: _view,
              constrained: false,
              alignment: Alignment.topLeft,
              minScale: _minimumFit,
              maxScale: math.max(6, fit * 6),
              scaleFactor: double.infinity,
              boundaryMargin: const EdgeInsets.all(double.infinity),
              onInteractionStart: (_) => _interruptJump(),
              child: SizedBox(
                width: layout.size.width,
                height: layout.size.height,
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    for (final entry in readyPages.entries)
                      Positioned.fromRect(
                        key: ObjectKey(entry.value),
                        rect: layout.bounds[entry.key],
                        child: ClipRect(
                          clipBehavior:
                              layout.joinsNext(entry.key - 1) ||
                                  layout.joinsNext(entry.key)
                              ? Clip.hardEdge
                              : Clip.none,
                          clipper: ContinuousPaperClipper(
                            joinsBefore: layout.joinsNext(entry.key - 1),
                            joinsAfter: layout.joinsNext(entry.key),
                          ),
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              borderRadius: radius(entry.key),
                              border: border(entry.key),
                              boxShadow: const [
                                BoxShadow(
                                  color: Color(0x1f000000),
                                  blurRadius: 12,
                                  offset: Offset(0, 4),
                                ),
                              ],
                            ),
                            child: ClipRRect(
                              borderRadius: radius(entry.key),
                              child: RepaintBoundary(
                                child: CustomPaint(
                                  size: entry.value.page.size,
                                  painter: NotePainter(
                                    page: entry.value.page,
                                    media: entry.value.media,
                                    inkCache: entry.value.ink,
                                    pdfPixels: 1200,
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
            ),
            // IV keeps trackpad/pinch navigation; its mouse-wheel scale factor
            // is neutral so this single wheel handler can pan or Ctrl-zoom.
            Positioned.fill(
              child: Listener(
                behavior: HitTestBehavior.translucent,
                onPointerSignal: _scroll,
              ),
            ),
          ],
        ),
      );
    },
  );

  @override
  void dispose() {
    _motion.dispose();
    _view.removeListener(_viewChanged);
    _view.dispose();
    for (final ready in _held) {
      ready.detach();
    }
    _held.clear();
    super.dispose();
  }
}
