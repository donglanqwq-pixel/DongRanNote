import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'toolbar_geometry.dart';

class SelectionToolbarLayout extends SingleChildLayoutDelegate {
  SelectionToolbarLayout({
    required this.anchor,
    required this.safeInsets,
    required this.geometry,
    required this.overlay,
  }) : super(relayout: geometry);
  final Rect anchor;
  final EdgeInsets safeInsets;
  final FloatingToolbarGeometry geometry;
  final RenderBox? Function() overlay;
  static const _gap = 8.0;

  Rect? get obstacle {
    final box = overlay();
    return box == null ? null : geometry.boundsIn(box);
  }

  Rect _safe(Size size) => Rect.fromLTRB(
    safeInsets.left + 12,
    safeInsets.top + 12,
    math.max(safeInsets.left + 12, size.width - safeInsets.right - 12),
    math.max(safeInsets.top + 12, size.height - safeInsets.bottom - 12),
  );

  bool isSafe(Size size, Rect rect) {
    final safe = _safe(size);
    final toolbar = obstacle;
    return rect.left >= safe.left - .001 &&
        rect.right <= safe.right + .001 &&
        rect.top >= safe.top - .001 &&
        rect.bottom <= safe.bottom + .001 &&
        (toolbar == null || !rect.overlaps(toolbar.inflate(_gap - .001)));
  }

  Rect? _blockedOrigins(Size childSize) {
    final occupied = obstacle?.inflate(_gap - .001);
    if (occupied == null) return null;
    return Rect.fromLTRB(
      occupied.left - childSize.width,
      occupied.top - childSize.height,
      occupied.right,
      occupied.bottom,
    );
  }

  /// A moving toolbar can engulf yesterday's safe point. Stay on the nearest
  /// surviving edge instead of disappearing and restarting an entrance.
  Offset recover(Size view, Size child, Offset point, Offset fallback) {
    final area = _safe(view);
    final clamped = Offset(
      point.dx.clamp(area.left, math.max(area.left, area.right - child.width)),
      point.dy.clamp(area.top, math.max(area.top, area.bottom - child.height)),
    );
    if (isSafe(view, clamped & child)) return clamped;
    final hole = _blockedOrigins(child);
    if (hole == null) return fallback;
    final candidates = [
      Offset(hole.left - .001, clamped.dy),
      Offset(hole.right + .001, clamped.dy),
      Offset(clamped.dx, hole.top - .001),
      Offset(clamped.dx, hole.bottom + .001),
    ];
    return candidates
        .where((p) => isSafe(view, p & child))
        .fold(
          fallback,
          (best, p) =>
              (p - point).distanceSquared < (best - point).distanceSquared
              ? p
              : best,
        );
  }

  /// Route the top-left point around the inflated toolbar rectangle. If it
  /// spans the usable width or height, approach the boundary on the same side
  /// until the route opens rather than crossing the toolbar.
  Offset nextWaypoint(Size view, Size child, Offset from, Offset target) {
    final hole = _blockedOrigins(child);
    if (hole == null) return target;
    final inner = hole.deflate(.001);
    bool clear(Offset a, Offset b) {
      var enter = 0.0, exit = 1.0;
      for (final (origin, delta, low, high) in [
        (a.dx, b.dx - a.dx, inner.left, inner.right),
        (a.dy, b.dy - a.dy, inner.top, inner.bottom),
      ]) {
        if (delta == 0) {
          if (origin <= low || origin >= high) return true;
          continue;
        }
        final t1 = (low - origin) / delta;
        final t2 = (high - origin) / delta;
        enter = math.max(enter, math.min(t1, t2));
        exit = math.min(exit, math.max(t1, t2));
        if (enter >= exit) return true;
      }
      return false;
    }

    if (clear(from, target)) return target;
    final edge = hole.inflate(.001);
    final corners = [
      edge.topLeft,
      edge.topRight,
      edge.bottomLeft,
      edge.bottomRight,
    ].where((p) => isSafe(view, p & child)).toList();
    Offset? waypoint;
    var bestCost = double.infinity;
    for (final first in corners) {
      if ((first - from).distanceSquared < .000001 || !clear(from, first)) {
        continue;
      }
      for (final last in corners) {
        if (!clear(first, last) || !clear(last, target)) continue;
        final cost =
            (first - from).distance +
            (last - first).distance +
            (target - last).distance;
        if (cost < bestCost) {
          bestCost = cost;
          waypoint = first;
        }
      }
    }
    // Progress toward the target along the safe side of a full-width barrier.
    return waypoint ??
        recover(
          view,
          child,
          Offset(
            from.dx <= hole.left || from.dx >= hole.right ? from.dx : target.dx,
            from.dy <= hole.top || from.dy >= hole.bottom ? from.dy : target.dy,
          ),
          from,
        );
  }

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    final safe = _safe(constraints.biggest);
    var width = math.min(570.0, safe.width);
    final obstacle = this.obstacle;
    if (obstacle != null &&
        obstacle.top - safe.top - _gap < 48 &&
        safe.bottom - obstacle.bottom - _gap < 48) {
      final sideWidth = math.max(
        obstacle.left - safe.left - _gap,
        safe.right - obstacle.right - _gap,
      );
      if (sideWidth >= 44) width = math.min(width, sideWidth);
    }
    return BoxConstraints(
      maxWidth: width,
      maxHeight: math.min(48, safe.height),
    );
  }

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final safe = _safe(size);
    final obstacle = this.obstacle;
    double x(double value) => value.clamp(
      safe.left,
      math.max(safe.left, safe.right - childSize.width),
    );
    double y(double value) => value.clamp(
      safe.top,
      math.max(safe.top, safe.bottom - childSize.height),
    );
    final preferred = Offset(
      x(anchor.center.dx - childSize.width / 2),
      y(anchor.top - childSize.height - 10),
    );
    final xs = [
      preferred.dx,
      safe.left,
      x(safe.right),
      if (obstacle != null) ...[
        x(obstacle.right + _gap),
        x(obstacle.left - childSize.width - _gap),
      ],
    ];
    final ys = [
      preferred.dy,
      y(anchor.bottom + 10),
      safe.top,
      y(safe.bottom),
      if (obstacle != null) ...[
        y(obstacle.bottom + _gap),
        y(obstacle.top - childSize.height - _gap),
      ],
    ];
    var best = preferred, bestCost = double.infinity;
    for (final dx in xs) {
      for (final dy in ys) {
        final candidate = Offset(dx, dy);
        final rect = candidate & childSize;
        if (obstacle != null && rect.overlaps(obstacle.inflate(_gap - .001))) {
          continue;
        }
        final cost = (candidate - preferred).distanceSquared;
        if (cost < bestCost) {
          best = candidate;
          bestCost = cost;
        }
      }
    }
    return best;
  }

  @override
  bool shouldRelayout(SelectionToolbarLayout oldDelegate) =>
      anchor != oldDelegate.anchor ||
      safeInsets != oldDelegate.safeInsets ||
      geometry != oldDelegate.geometry ||
      overlay != oldDelegate.overlay;
}
