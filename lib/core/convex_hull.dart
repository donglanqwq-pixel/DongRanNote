import 'dart:ui';

import 'geometry.dart' show cross;

/// Monotone chain for points already ordered by x, then y. Keep sampling,
/// deduplication and the ordering of signed zeros with the caller.
List<Offset> sortedConvexHull(List<Offset> points) {
  final hull = <Offset>[];
  void appendSide(Iterable<Offset> side) {
    final start = hull.length;
    for (final point in side) {
      while (hull.length >= start + 2 &&
          cross(hull.last - hull[hull.length - 2], point - hull.last) <= 0) {
        hull.removeLast();
      }
      hull.add(point);
    }
    if (hull.length > start) hull.removeLast();
  }

  appendSide(points);
  appendSide(points.reversed);
  return hull;
}
