import 'dart:async';
import 'dart:math' as math;

import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import '../core/ink.dart';
import '../core/models.dart';
import '../data/media_service.dart';
import 'note_painter.dart';

/// A read-only original page with conflict targets in document coordinates.
/// The caller owns the media namespace and its lifetime.
class NoteMergePaper extends StatefulWidget {
  const NoteMergePaper({
    super.key,
    required this.page,
    required this.media,
    required this.regions,
    required this.selectedKey,
    required this.resolvedKeys,
    required this.onSelect,
    required this.focusRevision,
  });

  final NotePage page;
  final MediaService media;
  final Map<String, Rect> regions;
  final String? selectedKey;
  final Set<String> resolvedKeys;
  final ValueChanged<String> onSelect;
  final int focusRevision;

  @override
  State<NoteMergePaper> createState() => _NoteMergePaperState();
}

class _NoteMergePaperState extends State<NoteMergePaper>
    with SingleTickerProviderStateMixin {
  final _view = TransformationController();
  final _ink = InkRenderCache();
  late final _motion = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
  )..addListener(_animateView);
  Matrix4Tween? _viewTween;
  Size _viewport = Size.zero;
  bool _needsFocus = true;
  bool _scheduledFocus = false;
  bool _loading = false;
  bool _loadAgain = false;
  Object? _loadError;
  int _pdfPixels = 1200;
  int _requestedPixels = 1200;
  int _generation = 0;
  String? _canvasSelection;

  double get _fit => math
      .min(
        math.max(1, _viewport.width - 32) / widget.page.width,
        math.max(1, _viewport.height - 32) / widget.page.height,
      )
      .clamp(.0001, 100.0);

  @override
  void initState() {
    super.initState();
    unawaited(_prepare());
  }

  @override
  void didUpdateWidget(covariant NoteMergePaper oldWidget) {
    super.didUpdateWidget(oldWidget);
    final fromCanvas =
        widget.selectedKey != null && widget.selectedKey == _canvasSelection;
    _canvasSelection = null;
    if (oldWidget.page.id != widget.page.id ||
        (!fromCanvas &&
            (oldWidget.selectedKey != widget.selectedKey ||
                oldWidget.focusRevision != widget.focusRevision))) {
      _needsFocus = true;
    }
    if (!identical(oldWidget.page, widget.page) ||
        !identical(oldWidget.media, widget.media)) {
      _generation++;
      _loadError = null;
      unawaited(_prepare());
    }
  }

  Future<void> _prepare() async {
    _loadAgain = true;
    if (_loading) return;
    _loading = true;
    while (_loadAgain && mounted) {
      _loadAgain = false;
      final generation = _generation;
      final pixels = _requestedPixels;
      final page = widget.page;
      final media = widget.media;
      try {
        // Read actual assets in the supplied version's namespace, never a
        // library thumbnail. Do not take over the caller's active-page pins.
        await media.preparePage(page, pixels: pixels, pin: false);
        if (mounted && generation == _generation) {
          setState(() {
            _pdfPixels = pixels;
            _loadError = null;
          });
        }
      } catch (error) {
        if (mounted && generation == _generation) {
          setState(() => _loadError = error);
        }
      }
    }
    _loading = false;
  }

  void _prepareResolution() {
    final pixels =
        (widget.page.width *
                _view.value.getMaxScaleOnAxis() *
                MediaQuery.devicePixelRatioOf(context))
            .ceil()
            .clamp(1200, 4800);
    if (pixels <= _requestedPixels) return;
    _requestedPixels = pixels;
    unawaited(_prepare());
  }

  void _animateView() {
    final tween = _viewTween;
    if (tween != null) {
      _view.value = tween.transform(
        Curves.easeInOutCubic.transform(_motion.value),
      );
    }
  }

  Matrix4 _centered(Offset center, double scale) => Matrix4.identity()
    ..translateByDouble(
      _viewport.width / 2 - center.dx * scale,
      _viewport.height / 2 - center.dy * scale,
      0,
      1,
    )
    ..scaleByDouble(scale, scale, 1, 1);

  void _focus({required bool initial}) {
    _motion.stop();
    final region = widget.regions[widget.selectedKey];
    final whole = Offset.zero & widget.page.size;
    var center = whole.center;
    var scale = _fit;
    if (region != null && region.isFinite) {
      // Selecting a visible target only changes its frame. Preserve the
      // reader's zoom and context instead of fitting each individual stroke.
      final visible = MatrixUtils.transformRect(_view.value, region);
      final viewport = Offset.zero & _viewport;
      if (!initial &&
          viewport.contains(visible.topLeft) &&
          viewport.contains(visible.bottomRight)) {
        return;
      }
      // Keep nearby writing visible, even when the target is a single dot.
      final margin = math.max(
        math.min(widget.page.width, widget.page.height) * .08,
        math.max(region.width, region.height) * .35,
      );
      final surroundings = Rect.fromCenter(
        center: region.center,
        width: math.max(widget.page.width * .55, region.width + margin * 2),
        height: math.max(widget.page.height * .3, region.height + margin * 2),
      );
      center = surroundings.center;
      scale = math
          .min(
            math.max(1, _viewport.width - 48) / math.max(1, surroundings.width),
            math.max(1, _viewport.height - 48) /
                math.max(1, surroundings.height),
          )
          .clamp(_fit, math.max(_fit, _fit * 2));
      // Near a paper edge, use available paper rather than centering the
      // target in a viewport that would be mostly outside the document.
      double boundedCenter(double value, double extent, double viewport) {
        final half = math.max(1, viewport - 32) / scale / 2;
        return half * 2 >= extent
            ? extent / 2
            : value.clamp(half, extent - half);
      }

      center = Offset(
        boundedCenter(center.dx, widget.page.width, _viewport.width),
        boundedCenter(center.dy, widget.page.height, _viewport.height),
      );
    }
    final target = _centered(center, scale);
    if (initial || MediaQuery.disableAnimationsOf(context)) {
      _view.value = target;
      _prepareResolution();
    } else {
      _viewTween = Matrix4Tween(begin: _view.value.clone(), end: target);
      _motion.forward(from: 0).whenComplete(() {
        if (mounted) _prepareResolution();
      });
    }
  }

  void _select(Offset point) {
    final candidates = <({String key, Rect rect, bool exact})>[];
    for (final entry in widget.regions.entries) {
      if (!entry.value.isFinite) continue;
      final actual = MatrixUtils.transformRect(_view.value, entry.value);
      final box = _visibleBox(actual);
      if (box.inflate(10).contains(point)) {
        candidates.add((key: entry.key, rect: box, exact: box.contains(point)));
      }
    }
    candidates.sort((a, b) {
      if (a.exact != b.exact) return a.exact ? -1 : 1;
      final area = (a.rect.width * a.rect.height).compareTo(
        b.rect.width * b.rect.height,
      );
      return area != 0 ? area : a.key.compareTo(b.key);
    });
    if (candidates.isEmpty) {
      widget.onSelect('');
      return;
    }
    // Repeated taps can reach coincident objects without enlarging or moving
    // their real document bounds.
    final current = candidates.indexWhere((e) => e.key == widget.selectedKey);
    _motion.stop();
    final key = candidates[(current + 1) % candidates.length].key;
    _canvasSelection = key;
    widget.onSelect(key);
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _canvasSelection = null,
    );
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final size = constraints.biggest;
      final initial = _viewport == Size.zero;
      if (size != _viewport) {
        _viewport = size;
        _needsFocus = true;
      }
      if (_needsFocus && !_scheduledFocus) {
        _scheduledFocus = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _scheduledFocus = false;
          if (!mounted || !_needsFocus) return;
          _needsFocus = false;
          _focus(initial: initial);
        });
      }
      return ClipRect(
        child: GestureDetector(
          key: const ValueKey('merge-paper-hit-surface'),
          behavior: HitTestBehavior.opaque,
          onTapUp: (details) => _select(details.localPosition),
          child: Stack(
            fit: StackFit.expand,
            children: [
              InteractiveViewer(
                key: const ValueKey('merge-paper-viewer'),
                transformationController: _view,
                constrained: false,
                alignment: Alignment.topLeft,
                minScale: _fit,
                maxScale: math.max(8, _fit * 24),
                boundaryMargin: const EdgeInsets.all(double.infinity),
                onInteractionStart: (_) => _motion.stop(),
                onInteractionEnd: (_) => _prepareResolution(),
                child: RepaintBoundary(
                  child: CustomPaint(
                    size: widget.page.size,
                    painter: NotePainter(
                      page: widget.page,
                      media: widget.media,
                      inkCache: _ink,
                      pdfPixels: _pdfPixels,
                    ),
                  ),
                ),
              ),
              IgnorePointer(
                child: CustomPaint(
                  painter: _ConflictFrames(
                    view: _view,
                    regions: widget.regions,
                    selected: widget.selectedKey,
                    resolved: widget.resolvedKeys,
                  ),
                ),
              ),
              if (_loadError != null)
                Align(
                  alignment: Alignment.bottomCenter,
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: FilledButton.tonalIcon(
                      onPressed: () {
                        setState(() => _loadError = null);
                        unawaited(_prepare());
                      },
                      icon: const Icon(LucideIcons.refreshCw, size: 20),
                      label: const Text('重新加载原稿'),
                    ),
                  ),
                ),
            ],
          ),
        ),
      );
    },
  );

  @override
  void dispose() {
    _generation++;
    _motion.dispose();
    _view.dispose();
    _ink.dispose();
    super.dispose();
  }
}

Rect _visibleBox(Rect actual) => Rect.fromCenter(
  center: actual.center,
  width: math.max(12, actual.width + 8),
  height: math.max(12, actual.height + 8),
);

class _ConflictFrames extends CustomPainter {
  _ConflictFrames({
    required this.view,
    required this.regions,
    required this.selected,
    required this.resolved,
  }) : super(repaint: view);

  final TransformationController view;
  final Map<String, Rect> regions;
  final String? selected;
  final Set<String> resolved;

  @override
  void paint(Canvas canvas, Size size) {
    void frame(String key, Rect region) {
      if (!region.isFinite) return;
      final rect = _visibleBox(MatrixUtils.transformRect(view.value, region));
      if (!rect.overlaps(Offset.zero & size)) return;
      final active = key == selected;
      final alpha = active
          ? 1.0
          : resolved.contains(key)
          ? .22
          : .65;
      const blue = Color(0xff3b82f6);
      final outline = Paint()
        ..color = blue.withValues(alpha: alpha)
        ..style = PaintingStyle.stroke
        ..strokeWidth = active ? 2 : 1;
      // All geometry here is in viewport pixels; zoom never thickens frames.
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect, const Radius.circular(3)),
        Paint()
          ..color = const Color(0xffffffff).withValues(alpha: alpha * .8)
          ..style = PaintingStyle.stroke
          ..strokeWidth = active ? 4 : 3,
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect, const Radius.circular(3)),
        outline,
      );
      if (active) {
        final length = math.min(8.0, rect.shortestSide / 3);
        final corners = Path();
        for (final corner in [
          rect.topLeft,
          rect.topRight,
          rect.bottomRight,
          rect.bottomLeft,
        ]) {
          final dx = corner.dx == rect.left ? 1 : -1;
          final dy = corner.dy == rect.top ? 1 : -1;
          corners.moveTo(corner.dx + dx * length, corner.dy);
          corners.lineTo(corner.dx, corner.dy);
          corners.lineTo(corner.dx, corner.dy + dy * length);
        }
        canvas.drawPath(corners, outline..strokeWidth = 3);
      }
    }

    for (final entry in regions.entries) {
      if (entry.key != selected) frame(entry.key, entry.value);
    }
    final active = regions[selected];
    if (active != null) frame(selected!, active);
  }

  @override
  bool shouldRepaint(covariant _ConflictFrames oldDelegate) => true;
}
