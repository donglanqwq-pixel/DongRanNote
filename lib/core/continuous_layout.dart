import 'dart:math' as math;
import 'dart:ui';

import 'models.dart';

/// Stable page-local coordinates inside one vertically stacked document space.
/// Gaps are navigation space and can never receive document objects.
class ContinuousPageLayout {
  ContinuousPageLayout(List<NotePage> pages, {this.gap = 24})
    : pages = List.unmodifiable(pages) {
    final width = pages.fold<double>(0, (w, p) => math.max(w, p.width));
    var top = 0.0;
    bounds = List.unmodifiable([
      for (final page in pages)
        (() {
          final rect = Rect.fromLTWH(
            (width - page.width) / 2,
            top,
            page.width,
            page.height,
          );
          top += page.height + gap;
          return rect;
        })(),
    ]);
    size = Size(width, math.max(0, top - gap));
  }

  final List<NotePage> pages;
  final double gap;
  late final List<Rect> bounds;
  late final Size size;

  Offset offsetOf(int pageIndex) => bounds[pageIndex].topLeft;
  Offset toPage(int pageIndex, Offset point) => point - offsetOf(pageIndex);
  Offset toDocument(int pageIndex, Offset point) => point + offsetOf(pageIndex);

  int? pageAt(Offset point) {
    var low = 0, high = bounds.length - 1;
    while (low <= high) {
      final middle = (low + high) ~/ 2;
      final rect = bounds[middle];
      if (point.dy < rect.top) {
        high = middle - 1;
      } else if (point.dy > rect.bottom) {
        low = middle + 1;
      } else {
        return point.dx >= rect.left && point.dx <= rect.right ? middle : null;
      }
    }
    return null;
  }

  /// Includes a small prefetch margin without mounting an entire long notebook.
  List<int> visiblePages(Rect viewport, {double margin = 120}) {
    final expanded = viewport.inflate(margin);
    final result = <int>[];
    for (var i = _firstPageAt(expanded.top); i < bounds.length; i++) {
      if (bounds[i].top > expanded.bottom) break;
      if (bounds[i].overlaps(expanded)) result.add(i);
    }
    return result;
  }

  /// Tests the actual viewport polygon, excluding pages that merely intersect
  /// its bounding box after rotation. Edge-only contact is not visible paper.
  List<int> pagesIntersectingPolygon(List<Offset> polygon) {
    if (polygon.length < 3) return const [];
    final left = polygon.map((p) => p.dx).reduce(math.min);
    final top = polygon.map((p) => p.dy).reduce(math.min);
    final right = polygon.map((p) => p.dx).reduce(math.max);
    final bottom = polygon.map((p) => p.dy).reduce(math.max);
    return [
      for (final index in visiblePages(
        Rect.fromLTRB(left, top, right, bottom),
        margin: 0,
      ))
        if (_polygonOverlapsRect(polygon, bounds[index])) index,
    ];
  }

  int _firstPageAt(double y) {
    var low = 0, high = bounds.length;
    while (low < high) {
      final middle = (low + high) ~/ 2;
      if (bounds[middle].bottom < y) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    return low;
  }

  static bool _polygonOverlapsRect(List<Offset> polygon, Rect rect) {
    final corners = [
      rect.topLeft,
      rect.topRight,
      rect.bottomRight,
      rect.bottomLeft,
    ];
    final axes = [
      const Offset(1, 0),
      const Offset(0, 1),
      for (var i = 0; i < polygon.length; i++)
        Offset(
          -(polygon[(i + 1) % polygon.length].dy - polygon[i].dy),
          polygon[(i + 1) % polygon.length].dx - polygon[i].dx,
        ),
    ];
    for (final axis in axes) {
      if (axis.distanceSquared < 1e-16) continue;
      double project(Offset p) => p.dx * axis.dx + p.dy * axis.dy;
      final p = polygon.map(project), r = corners.map(project);
      if (p.reduce(math.max) <= r.reduce(math.min) ||
          r.reduce(math.max) <= p.reduce(math.min)) {
        return false;
      }
    }
    return true;
  }

  /// Clips each polyline segment, including the interpolated boundary samples.
  /// Separate re-entries stay separate so no invisible gap becomes a diagonal.
  Map<int, List<List<InkPoint>>> splitInk(
    List<InkPoint> points, {
    Set<String>? allowedPageIds,
  }) {
    final result = <int, List<List<InkPoint>>>{};
    if (points.isEmpty) return result;
    if (points.length == 1) {
      final index = pageAt(points.single.offset);
      if (index != null &&
          (allowedPageIds == null ||
              allowedPageIds.contains(pages[index].id))) {
        result[index] = [
          [points.single.translated(-offsetOf(index))],
        ];
      }
      return result;
    }
    final minY = points.fold<double>(
      double.infinity,
      (v, p) => math.min(v, p.y),
    );
    final maxY = points.fold<double>(
      double.negativeInfinity,
      (v, p) => math.max(v, p.y),
    );
    for (var index = _firstPageAt(minY); index < bounds.length; index++) {
      final rect = bounds[index];
      if (rect.top > maxY) break;
      if (rect.bottom < minY) continue;
      if (allowedPageIds != null && !allowedPageIds.contains(pages[index].id)) {
        continue;
      }
      List<InkPoint>? current;
      for (var i = 1; i < points.length; i++) {
        final clipped = _clip(points[i - 1], points[i], rect);
        if (clipped == null) {
          current = null;
          continue;
        }
        final start = clipped.$1.translated(-rect.topLeft);
        final end = clipped.$2.translated(-rect.topLeft);
        if (current == null ||
            (current.last.offset - start.offset).distance > 1e-7 ||
            (current.last.time - start.time).abs() > 1e-7) {
          current = [start];
          (result[index] ??= []).add(current);
        }
        if (!end.sameSampleAs(current.last)) {
          current.add(end);
        }
        if (!identical(clipped.$2, points[i])) current = null;
      }
    }
    return result;
  }

  /// Page-local intersections of one incoming segment, in document order.
  /// Shared with the incremental preview; clipping itself is identical to
  /// [splitInk]. Only pages in this segment's vertical range are considered.
  Iterable<(int, InkPoint, InkPoint, bool)> clipInkSegment(
    InkPoint a,
    InkPoint b,
  ) sync* {
    final minY = math.min(a.y, b.y), maxY = math.max(a.y, b.y);
    for (var index = _firstPageAt(minY); index < bounds.length; index++) {
      final rect = bounds[index];
      if (rect.top > maxY) break;
      final clipped = _clip(a, b, rect);
      if (clipped == null) continue;
      yield (
        index,
        clipped.$1.translated(-rect.topLeft),
        clipped.$2.translated(-rect.topLeft),
        identical(clipped.$2, b),
      );
    }
  }

  static (InkPoint, InkPoint)? _clip(InkPoint a, InkPoint b, Rect rect) {
    // Most segments are entirely on one page. Preserve hardware endpoints
    // exactly: lerp(a,b,1) can round away from b and falsely end the stroke.
    bool inside(InkPoint p) =>
        p.x >= rect.left &&
        p.x <= rect.right &&
        p.y >= rect.top &&
        p.y <= rect.bottom;
    if (inside(a) && inside(b)) return (a, b);
    final dx = b.x - a.x, dy = b.y - a.y;
    var enter = 0.0, leave = 1.0;
    final p = [-dx, dx, -dy, dy];
    final q = [
      a.x - rect.left,
      rect.right - a.x,
      a.y - rect.top,
      rect.bottom - a.y,
    ];
    for (var i = 0; i < 4; i++) {
      if (p[i].abs() < 1e-12) {
        if (q[i] < 0) return null;
        continue;
      }
      final t = q[i] / p[i];
      if (p[i] < 0) {
        enter = math.max(enter, t);
      } else {
        leave = math.min(leave, t);
      }
      if (enter > leave) return null;
    }
    InkPoint at(double t) => t == 0
        ? a
        : t == 1
        ? b
        : InkPoint.lerp(a, b, t);
    return (at(enter), at(leave));
  }
}
