part of '../scribble_eraser.dart';

// Actual adjacent qualified passes, not the global gesture hull.
// Null means unresolved geometry and grants no new rejection.
List<List<Offset>>? _adjacentPassEnvelopes(
  List<Offset> trace,
  double scale,
  GeometryWorkBudget budget,
) {
  // Axis, deduplication, projection, extrema, reversal and qualification scans.
  budget.take(trace.length * 6);
  if (!scale.isFinite || scale <= 0) return null;
  final motion = estimateScribbleMotionAxis(trace);
  if (motion == null || motion.concentration < .75) return null;
  final axis = motion.axis;
  final points = <Offset>[];
  for (final p in trace) {
    if (points.isEmpty || p != points.last) points.add(p);
  }
  if (points.length < 2 || scale <= 0) return null;
  final projected = [for (final p in points) p.dx * axis.dx + p.dy * axis.dy];
  var minimum = projected.first, maximum = minimum;
  for (final p in projected) {
    minimum = math.min(minimum, p);
    maximum = math.max(maximum, p);
  }
  final amplitude = math.min(.45 * (maximum - minimum), 4 * scale);
  if (!amplitude.isFinite || amplitude <= 0) return null;
  var low = 0, high = 0, direction = 0;
  final turns = <int>[0];
  for (var i = 1; i < points.length; i++) {
    final value = projected[i];
    if (direction <= 0 && value <= projected[low]) low = i;
    if (direction >= 0 && value >= projected[high]) high = i;
    if (direction <= 0 && value - projected[low] >= amplitude) {
      if (direction < 0) turns.add(low);
      direction = 1;
      high = i;
    } else if (direction >= 0 && projected[high] - value >= amplitude) {
      if (direction > 0) turns.add(high);
      direction = -1;
      low = i;
    }
  }
  if (turns.last != points.length - 1) turns.add(points.length - 1);
  final qualified = <bool>[];
  for (var i = 1; i < turns.length; i++) {
    var low = projected[turns[i - 1]], high = low;
    for (var j = turns[i - 1] + 1; j <= turns[i]; j++) {
      low = math.min(low, projected[j]);
      high = math.max(high, projected[j]);
    }
    qualified.add(high - low >= amplitude - 1e-9);
  }
  final regions = <List<Offset>>[];
  for (var i = 0; i < qualified.length - 1; i++) {
    if (!qualified[i] || !qualified[i + 1]) continue;
    final count = turns[i + 2] - turns[i] + 1;
    // Do not let the existing hull's 4096-point cap make this a density gate.
    if (count > 4096) return null;
    budget.take(count * (count.bitLength + 6));
    final hull = _hull(points.sublist(turns[i], turns[i + 2] + 1));
    // _hull may inscribe a 128-vertex approximation. It cannot prove absence
    // of support in the omitted corners, so retain the original decision.
    if (hull.length >= 128) return null;
    if (hull.length >= 3) regions.add(hull);
  }
  return regions.isEmpty ? null : regions;
}

bool _hasPassEnvelopeSupport(
  Iterable<String> ids,
  Map<String, List<Offset>> geometry,
  List<List<Offset>> envelopes,
  GeometryWorkBudget budget,
) {
  for (final id in ids) {
    final points = geometry[id]!;
    for (final hull in envelopes) {
      budget.take(math.max(1, points.length) * hull.length);
      if (points.length == 1) {
        if (_inside(points.single, points.single, hull) != null) return true;
      } else {
        for (var i = 1; i < points.length; i++) {
          final cut = _inside(points[i - 1], points[i], hull);
          if (cut != null && cut.$2 > cut.$1) return true;
        }
      }
    }
  }
  return false;
}
