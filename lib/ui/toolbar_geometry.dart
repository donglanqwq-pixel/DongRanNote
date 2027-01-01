import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

/// The laid-out toolbar surface, in the coordinate space of its overlay.
class FloatingToolbarGeometry extends ChangeNotifier {
  final GlobalKey surfaceKey = GlobalKey();
  final _widgetChanges = ChangeNotifier();
  bool _notificationPending = false;
  bool _disposed = false;

  /// Build-safe updates for widget consumers. Render-layout consumers listen
  /// to this geometry directly so they can react in the current frame.
  Listenable get widgetChanges => _widgetChanges;

  Rect? boundsIn(RenderBox ancestor) {
    final surface = surfaceKey.currentContext?.findRenderObject();
    if (surface is! _ToolbarSurfaceBox ||
        !surface.attached ||
        surface.laidOutSize == null ||
        !ancestor.attached ||
        !ancestor.hasSize) {
      return null;
    }
    return MatrixUtils.transformRect(
      surface.getTransformTo(ancestor),
      Offset.zero & surface.laidOutSize!,
    );
  }

  /// Invalidate sibling layout immediately. Widget rebuilds are deferred only
  /// when the current frame is already building, laying out, or painting.
  void invalidate() {
    if (_disposed) return;
    notifyListeners();
    if (_disposed) return;
    final scheduler = SchedulerBinding.instance;
    if (scheduler.schedulerPhase != SchedulerPhase.persistentCallbacks) {
      _widgetChanges.notifyListeners();
      return;
    }
    if (_notificationPending) return;
    _notificationPending = true;
    scheduler.addPostFrameCallback((_) {
      _notificationPending = false;
      if (!_disposed) _widgetChanges.notifyListeners();
    });
  }

  @override
  void dispose() {
    _disposed = true;
    _widgetChanges.dispose();
    super.dispose();
  }
}

/// Records its own layout size so sibling layout can read it legally.
/// The transform is still resolved live, after the Stack places the surface.
class FloatingToolbarSurface extends SingleChildRenderObjectWidget {
  const FloatingToolbarSurface({super.key, required super.child});

  @override
  RenderObject createRenderObject(BuildContext context) => _ToolbarSurfaceBox();
}

class _ToolbarSurfaceBox extends RenderProxyBox {
  Size? laidOutSize;

  @override
  void performLayout() {
    super.performLayout();
    laidOutSize = size;
  }
}

/// Screen-space controls that belong to a line on the document. The toolbar
/// is laid out *after* the document. Flow reads its actual bounds at paint
/// time and uses the same transforms for hit testing, even mid-drag.
class ToolbarHandleLayout extends FlowDelegate {
  ToolbarHandleLayout({
    required this.toolbar,
    required this.centers,
    required this.padding,
    this.along = const Offset(1, 0),
    this.inwardReach,
    this.side = 44,
  }) : super(repaint: toolbar);

  final FloatingToolbarGeometry? toolbar;
  final List<Offset> centers;
  final EdgeInsets padding;
  final Offset along;

  /// For tabs at the end of a crease, prefer the segment back into the paper.
  /// Dividers and curtain grips can travel in either direction.
  final double? inwardReach;
  final double side;

  @override
  BoxConstraints getConstraintsForChild(int i, BoxConstraints constraints) =>
      BoxConstraints.tight(Size.square(side));

  @override
  void paintChildren(FlowPaintingContext context) {
    final radius = side / 2;
    final safe = padding
        .deflateRect(Offset.zero & context.size)
        .deflate(radius);
    if (safe.width < 0 || safe.height < 0) return;
    final bar = toolbar?.boundsIn(context as RenderBox);
    final blocked = <Rect>[if (bar != null) bar.inflate(radius + 8)];
    for (final (i, center) in centers.indexed) {
      final position = _place(center, safe, blocked);
      if (position == null) continue;
      context.paintChild(
        i,
        transform: Matrix4.translationValues(
          position.dx - radius,
          position.dy - radius,
          0,
        ),
      );
      if (i + 1 < centers.length) {
        blocked.add(Rect.fromCircle(center: position, radius: side + 4));
      }
    }
  }

  Offset? _place(Offset center, Rect safe, List<Rect> blocked) {
    final origin = Offset(
      center.dx.clamp(safe.left, safe.right),
      center.dy.clamp(safe.top, safe.bottom),
    );
    bool free(Offset point) => !blocked.any(
      (r) =>
          point.dx > r.left + .001 &&
          point.dx < r.right - .001 &&
          point.dy > r.top + .001 &&
          point.dy < r.bottom - .001,
    );
    if (free(origin)) return origin;

    // Keep the handle on its fold or divider wherever there is room.
    // A full-width bar can cover the whole line; use its near side then.
    Offset? best;
    var distance = double.infinity;
    void consider(Offset point) {
      if (point.dx < safe.left ||
          point.dx > safe.right ||
          point.dy < safe.top ||
          point.dy > safe.bottom) {
        return;
      }
      final d = (point - origin).distanceSquared;
      if (d < distance && free(point)) {
        distance = d;
        best = point;
      }
    }

    void onLine(double shift) {
      final reach = inwardReach;
      if (reach != null && (shift > 0 || shift < -reach)) return;
      consider(origin + along * shift);
    }

    for (final r in blocked) {
      if (along.dx.abs() > .0001) {
        onLine((r.left - origin.dx) / along.dx);
        onLine((r.right - origin.dx) / along.dx);
      }
      if (along.dy.abs() > .0001) {
        onLine((r.top - origin.dy) / along.dy);
        onLine((r.bottom - origin.dy) / along.dy);
      }
    }
    if (best != null) return best;
    for (final r in blocked) {
      consider(Offset(r.left, origin.dy));
      consider(Offset(r.right, origin.dy));
      consider(Offset(origin.dx, r.top));
      consider(Offset(origin.dx, r.bottom));
    }
    return best;
  }

  @override
  bool shouldRelayout(ToolbarHandleLayout oldDelegate) =>
      side != oldDelegate.side;

  @override
  bool shouldRepaint(ToolbarHandleLayout oldDelegate) => true;
}
