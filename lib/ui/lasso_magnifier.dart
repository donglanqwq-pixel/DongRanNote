import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import 'note_menu.dart';

/// A live compositor lens. Moving the finger rebuilds only this small overlay;
/// the document's retained paint, samples and viewport remain untouched.
class LassoMagnifier extends StatefulWidget {
  const LassoMagnifier({super.key, required this.position, this.obstacles});

  final ValueListenable<Offset?> position;

  /// Global rectangles occupied by toolbars above the canvas.
  final Iterable<Rect> Function()? obstacles;

  @override
  State<LassoMagnifier> createState() => _LassoMagnifierState();
}

class _LassoMagnifierState extends State<LassoMagnifier>
    with SingleTickerProviderStateMixin {
  late final _motion = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 180),
    reverseDuration: const Duration(milliseconds: 120),
    animationBehavior: AnimationBehavior.preserve,
  );
  late final _opacity = _motion.drive(CurveTween(curve: Curves.easeInOutCubic));
  Offset? _lastPosition;

  @override
  void initState() {
    super.initState();
    widget.position.addListener(_update);
    _update();
  }

  void _update() {
    final point = widget.position.value;
    if (point != null) {
      _lastPosition = point;
      if (_motion.status != AnimationStatus.forward && !_motion.isCompleted) {
        _motion.forward();
      }
    } else if (_motion.status != AnimationStatus.reverse &&
        !_motion.isDismissed) {
      _motion.reverse();
    }
  }

  @override
  void didUpdateWidget(LassoMagnifier oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.position != widget.position) {
      oldWidget.position.removeListener(_update);
      widget.position.addListener(_update);
      _update();
    }
  }

  @override
  void dispose() {
    widget.position.removeListener(_update);
    _motion.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: ExcludeSemantics(
      child: LayoutBuilder(
        builder: (context, constraints) => AnimatedBuilder(
          animation: Listenable.merge([widget.position, _motion]),
          builder: (context, _) {
            final point = _lastPosition;
            if (point == null || _motion.isDismissed) return const SizedBox();
            final bounds = Offset.zero & constraints.biggest;
            final box = context.findRenderObject();
            if (box is! RenderBox || !box.hasSize) return const SizedBox();
            final origin = box.localToGlobal(Offset.zero);
            final media = MediaQuery.of(context);
            final window = Rect.fromLTRB(
              media.padding.left,
              media.padding.top,
              media.size.width - media.padding.right,
              media.size.height -
                  media.padding.bottom -
                  media.viewInsets.bottom,
            ).shift(-origin);
            final safe = bounds.intersect(window).deflate(8);
            if (safe.width < 48 || safe.height < 48) return const SizedBox();
            final size = Size(
              math.min(156, safe.width),
              math.min(96, safe.height),
            );
            final obstacles = [
              for (final rect in widget.obstacles?.call() ?? const <Rect>[])
                rect.shift(-origin).inflate(8),
            ];
            final target = lassoMagnifierRect(point, size, safe, obstacles);
            final displacement = target.center - point;
            return TweenAnimationBuilder<Offset>(
              // The normal finger-to-lens offset is constant, so ordinary
              // tracking has no animation delay. Only avoidance changes tween.
              tween: Tween(begin: displacement, end: displacement),
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeInOutCubic,
              builder: (context, offset, _) {
                final center = point + offset;
                final lens = Rect.fromCenter(
                  center: Offset(
                    center.dx.clamp(
                      safe.left + size.width / 2,
                      safe.right - size.width / 2,
                    ),
                    center.dy.clamp(
                      safe.top + size.height / 2,
                      safe.bottom - size.height / 2,
                    ),
                  ),
                  width: size.width,
                  height: size.height,
                );
                return Stack(
                  children: [
                    Positioned.fromRect(
                      rect: lens,
                      child: RepaintBoundary(
                        child: LassoMagnifierLens(
                          key: const ValueKey('lasso-magnifier-lens'),
                          size: size,
                          magnificationScale: 1.8,
                          focalPointOffset: point - lens.center,
                          opacity: _opacity.value,
                          accent: NoteGlassSurface.accentOf(context),
                        ),
                      ),
                    ),
                  ],
                );
              },
            );
          },
        ),
      ),
    ),
  );
}

/// Fade the sampled pixels inside the filter instead of placing an Opacity
/// saveLayer above it, which would isolate the backdrop during the transition.
class LassoMagnifierLens extends StatelessWidget {
  const LassoMagnifierLens({
    super.key,
    required this.size,
    required this.focalPointOffset,
    required this.magnificationScale,
    required this.opacity,
    required this.accent,
  });

  final Size size;
  final Offset focalPointOffset;
  final double magnificationScale, opacity;
  final Color accent;

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(18),
    child: _MagnifiedBackdrop(
      focalPointOffset: focalPointOffset,
      scale: magnificationScale,
      opacity: opacity,
      child: SizedBox.fromSize(
        size: size,
        child: CustomPaint(painter: _FocusMark(opacity, accent)),
      ),
    ),
  );
}

class _MagnifiedBackdrop extends SingleChildRenderObjectWidget {
  const _MagnifiedBackdrop({
    required this.focalPointOffset,
    required this.scale,
    required this.opacity,
    required super.child,
  });
  final Offset focalPointOffset;
  final double scale, opacity;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderMagnifiedBackdrop(focalPointOffset, scale, opacity);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderMagnifiedBackdrop renderObject,
  ) => renderObject.update(focalPointOffset, scale, opacity);
}

class _RenderMagnifiedBackdrop extends RenderProxyBox {
  _RenderMagnifiedBackdrop(this.focalPointOffset, this.scale, this.opacity);
  Offset focalPointOffset;
  double scale, opacity;

  void update(Offset focalPoint, double newScale, double newOpacity) {
    if (focalPointOffset == focalPoint &&
        scale == newScale &&
        opacity == newOpacity) {
      return;
    }
    focalPointOffset = focalPoint;
    scale = newScale;
    opacity = newOpacity;
    markNeedsPaint();
  }

  @override
  bool get alwaysNeedsCompositing => true;

  @override
  BackdropFilterLayer? get layer => super.layer as BackdropFilterLayer?;

  @override
  void paint(PaintingContext context, Offset offset) {
    final center = size.center(offset);
    final matrix = Matrix4.identity()
      ..translateByDouble(
        center.dx - scale * (center.dx + focalPointOffset.dx),
        center.dy - scale * (center.dy + focalPointOffset.dy),
        0,
        1,
      )
      ..scaleByDouble(scale, scale, scale, 1);
    final magnification = ui.ImageFilter.matrix(
      matrix.storage,
      filterQuality: FilterQuality.high,
    );
    final filter = opacity == 1
        ? magnification
        : ui.ImageFilter.compose(
            outer: ColorFilter.matrix([
              1,
              0,
              0,
              0,
              0,
              0,
              1,
              0,
              0,
              0,
              0,
              0,
              1,
              0,
              0,
              0,
              0,
              0,
              opacity,
              0,
            ]),
            inner: magnification,
          );
    layer ??= BackdropFilterLayer();
    layer!.filter = filter;
    context.pushLayer(layer!, super.paint, offset);
  }
}

/// Above the finger is preferred. Screen edges and visible toolbars may move
/// the lens below or sideways; its focal point always stays on the touch.
Rect lassoMagnifierRect(
  Offset point,
  Size size,
  Rect safe,
  Iterable<Rect> obstacles,
) {
  const clearance = 36.0;
  final centers = [
    point - Offset(0, size.height / 2 + clearance),
    point + Offset(0, size.height / 2 + clearance),
    point - Offset(size.width / 2 + clearance, 0),
    point + Offset(size.width / 2 + clearance, 0),
  ];
  Rect? best;
  var bestScore = double.infinity;
  final finger = Rect.fromCircle(center: point, radius: 24);
  for (var i = 0; i < centers.length; i++) {
    final original = Rect.fromCenter(
      center: centers[i],
      width: size.width,
      height: size.height,
    );
    final rect = Rect.fromLTWH(
      original.left.clamp(safe.left, safe.right - size.width),
      original.top.clamp(safe.top, safe.bottom - size.height),
      size.width,
      size.height,
    );
    double overlap(Rect other) {
      final intersection = rect.intersect(other);
      return intersection.isEmpty
          ? 0
          : intersection.width * intersection.height;
    }

    final score =
        overlap(finger) * 10 +
        obstacles.fold(0.0, (sum, obstacle) => sum + overlap(obstacle)) * 4 +
        (rect.center - original.center).distance +
        i * 4;
    if (score < bestScore) {
      best = rect;
      bestScore = score;
    }
  }
  return best!;
}

class _FocusMark extends CustomPainter {
  const _FocusMark(this.opacity, this.accent);
  final double opacity;
  final Color accent;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        (Offset.zero & size).deflate(.75),
        const Radius.circular(17.25),
      ),
      Paint()
        ..color = accent.withValues(alpha: .85 * opacity)
        ..strokeWidth = 1.5
        ..style = PaintingStyle.stroke,
    );
    final path = Path();
    for (final direction in [const Offset(1, 0), const Offset(0, 1)]) {
      for (final sign in [-1.0, 1.0]) {
        final a = center + direction * (4 * sign);
        final b = center + direction * (9 * sign);
        path
          ..moveTo(a.dx, a.dy)
          ..lineTo(b.dx, b.dy);
      }
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = const Color(0xff253849).withValues(alpha: opacity)
        ..strokeWidth = 3
        ..style = PaintingStyle.stroke,
    );
    canvas.drawPath(
      path,
      Paint()
        ..color = const Color(0xfff4f6fa).withValues(alpha: opacity)
        ..strokeWidth = 1.25
        ..style = PaintingStyle.stroke,
    );
  }

  @override
  bool shouldRepaint(_FocusMark oldDelegate) =>
      opacity != oldDelegate.opacity || accent != oldDelegate.accent;
}
