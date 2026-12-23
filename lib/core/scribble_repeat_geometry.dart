// Arc-length repeated-body geometry, version body_repeat_arc128_v1.
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'scribble_range/member_geometry.dart';

class PreparedRepeatBody {
  PreparedRepeatBody._(this.points, this.bounds, this.preparationWork);
  final List<Offset> points;
  final Rect bounds;
  final int preparationWork;
  _SegmentGrid? _grid;
  int _gridWork = 0;

  PreparedRepeatBody reuse(GeometryWorkBudget budget) {
    budget.take(preparationWork);
    return this;
  }

  _SegmentGrid _segments(GeometryWorkBudget budget) {
    final cached = _grid;
    if (cached != null) {
      // Cached values save CPU, not logical work or the abort boundary.
      budget.take(_gridWork);
      return cached;
    }
    final before = budget.used;
    final result = _SegmentGrid(_clean(points, budget), bounds, budget);
    _gridWork = budget.used - before;
    _grid = result;
    return result;
  }
}

// At most 64 cells and 127 segments per prepared body. The grid only removes
// impossible pairs; event classification still uses the normalized reference.
class _SegmentGrid {
  _SegmentGrid(this.points, this.bounds, GeometryWorkBudget budget)
    : cellSide = bounds.longestSide / 8,
      _marks = List<int>.filled(points.length - 1, 0) {
    budget.take(points.length);
    for (var i = 0; i < points.length - 1; i++) {
      final a = points[i], b = points[i + 1];
      final x0 = _x(math.min(a.dx, b.dx)), x1 = _x(math.max(a.dx, b.dx));
      final y0 = _y(math.min(a.dy, b.dy)), y1 = _y(math.max(a.dy, b.dy));
      budget.take(1 + (x1 - x0 + 1) * (y1 - y0 + 1));
      for (var y = y0; y <= y1; y++) {
        for (var x = x0; x <= x1; x++) {
          cells[x + 8 * y].add(i);
        }
      }
    }
  }
  final List<Offset> points;
  final Rect bounds;
  final double cellSide;
  final List<List<int>> cells = List.generate(64, (_) => <int>[]);
  final List<int> _marks;
  int _epoch = 0;
  int _x(double v) =>
      ((v - bounds.left) / cellSide).floor().clamp(0, 7).toInt();
  int _y(double v) => ((v - bounds.top) / cellSide).floor().clamp(0, 7).toInt();

  List<int> candidates(
    Offset a,
    Offset b,
    double margin,
    GeometryWorkBudget budget,
  ) {
    final left = math.min(a.dx, b.dx) - margin,
        right = math.max(a.dx, b.dx) + margin;
    final top = math.min(a.dy, b.dy) - margin,
        bottom = math.max(a.dy, b.dy) + margin;
    budget.take(1);
    if (right < bounds.left ||
        left > bounds.right ||
        bottom < bounds.top ||
        top > bounds.bottom) {
      return const [];
    }
    final x0 = _x(left), x1 = _x(right), y0 = _y(top), y1 = _y(bottom);
    final found = <int>[];
    final epoch = ++_epoch;
    for (var y = y0; y <= y1; y++) {
      for (var x = x0; x <= x1; x++) {
        final cell = cells[x + 8 * y];
        budget.take(1 + cell.length);
        for (final id in cell) {
          if (_marks[id] != epoch) {
            _marks[id] = epoch;
            found.add(id);
          }
        }
      }
    }
    budget.take(found.length * found.length.bitLength);
    return found..sort();
  }
}

Rect _bounds(List<Offset> points) {
  var left = points.first.dx, right = left;
  var top = points.first.dy, bottom = top;
  for (final p in points.skip(1)) {
    left = math.min(left, p.dx);
    right = math.max(right, p.dx);
    top = math.min(top, p.dy);
    bottom = math.max(bottom, p.dy);
  }
  return Rect.fromLTRB(left, top, right, bottom);
}

List<Offset> _clean(
  List<Offset> points,
  GeometryWorkBudget budget, {
  double spacing = 0,
}) {
  budget.take(points.length);
  final clean = <Offset>[];
  for (final p in points) {
    if (!p.dx.isFinite || !p.dy.isFinite) {
      throw const FormatException('Nonfinite path');
    }
    if (clean.isEmpty ||
        (spacing == 0
            ? p != clean.last
            : (p - clean.last).distance >= spacing)) {
      clean.add(p);
    }
  }
  return clean;
}

List<double> _arcs(List<Offset> points) {
  final result = <double>[0];
  for (var i = 1; i < points.length; i++) {
    result.add(result.last + (points[i] - points[i - 1]).distance);
  }
  if (!result.last.isFinite) {
    throw const FormatException('Nonfinite arc length');
  }
  return result;
}

List<Offset> _sample(List<Offset> clean, int count, GeometryWorkBudget budget) {
  budget.take(clean.length + count);
  if (clean.isEmpty) throw const FormatException('Empty path');
  if (clean.length == 1) return [clean.first];
  final arcs = _arcs(clean), total = arcs.last;
  final result = <Offset>[clean.first];
  var segment = 1;
  for (var i = 1; i < count - 1; i++) {
    final target = total * i / (count - 1);
    while (segment < clean.length - 1 && arcs[segment] < target) {
      segment++;
    }
    final fraction =
        ((target - arcs[segment - 1]) / (arcs[segment] - arcs[segment - 1]))
            .clamp(0.0, 1.0);
    result.add(
      clean[segment - 1] + (clean[segment] - clean[segment - 1]) * fraction,
    );
  }
  result.add(clean.last);
  return result;
}

PreparedRepeatBody prepareRepeatBody(
  List<Offset> points,
  GeometryWorkBudget budget,
) {
  final before = budget.used;
  final clean = _clean(points, budget);
  if (clean.isEmpty) throw const FormatException('Empty body');
  final sampled = _sample(clean, 128, budget);
  final originalBounds = _bounds(clean), sampledBounds = _bounds(sampled);
  final rawSpan = originalBounds.size.bottomRight(Offset.zero).distance;
  final sampledSpan = sampledBounds.size.bottomRight(Offset.zero).distance;
  if (clean.length > 1 && sampledSpan <= 1e-10 * rawSpan) {
    throw const FormatException('Collapsed body resampling');
  }
  return PreparedRepeatBody._(
    List.unmodifiable(sampled),
    sampledBounds,
    budget.used - before,
  );
}

double? repeatCovarianceRatio(List<Offset> points, GeometryWorkBudget budget) {
  final clean = _clean(points, budget, spacing: 1e-5);
  if (clean.length < 4 || _arcs(clean).last < 1) return null;
  final sampled = _sample(clean, 96, budget);
  budget.take(2 * sampled.length);
  var mean = Offset.zero;
  for (final p in sampled) {
    mean += p;
  }
  mean /= sampled.length.toDouble();
  var xx = 0.0, xy = 0.0, yy = 0.0;
  for (final p in sampled) {
    final d = p - mean;
    xx += d.dx * d.dx;
    xy += d.dx * d.dy;
    yy += d.dy * d.dy;
  }
  xx /= sampled.length;
  xy /= sampled.length;
  yy /= sampled.length;
  final gap = math.sqrt((xx - yy) * (xx - yy) + 4 * xy * xy);
  final major = math.max((xx + yy + gap) / 2, 1e-12);
  final minor = math.max((xx + yy - gap) / 2, 0.0);
  return math.sqrt(minor / major);
}

class _NormalizedPath {
  _NormalizedPath(
    List<Offset> points,
    Offset origin,
    double scale,
    GeometryWorkBudget budget,
  ) : x = Float64List(points.length),
      y = Float64List(points.length),
      arcs = Float64List(points.length) {
    budget.take(3 * points.length);
    for (var i = 0; i < points.length; i++) {
      x[i] = (points[i].dx - origin.dx) / scale;
      y[i] = (points[i].dy - origin.dy) / scale;
      if (i > 0) {
        final dx = x[i] - x[i - 1], dy = y[i] - y[i - 1];
        arcs[i] = arcs[i - 1] + math.sqrt(dx * dx + dy * dy);
      }
    }
  }
  final Float64List x, y, arcs;
  int get length => x.length;
  Offset point(int i) => Offset(x[i], y[i]);
  bool get closed => (point(0) - point(length - 1)).distance <= 1e-9;
}

List<Offset>? _rays(_NormalizedPath p, int i, double t) {
  const eps = 1e-9;
  if (t > eps && t < 1 - eps) {
    return [p.point(i) - p.point(i + 1), p.point(i + 1) - p.point(i)];
  }
  final k = t <= eps ? i : i + 1;
  if (k == 0 || k == p.length - 1) {
    if (!p.closed) return null;
    return [p.point(p.length - 2) - p.point(0), p.point(1) - p.point(0)];
  }
  return [p.point(k - 1) - p.point(k), p.point(k + 1) - p.point(k)];
}

bool _alternates(List<Offset>? a, List<Offset>? b) {
  if (a == null || b == null) return false;
  final rays = [...a, ...b];
  final angles = <(double, int)>[];
  for (var i = 0; i < 4; i++) {
    final ray = rays[i] / rays[i].distance;
    if (!ray.dx.isFinite || !ray.dy.isFinite) return false;
    angles.add((math.atan2(ray.dy, ray.dx) % (2 * math.pi), i ~/ 2));
  }
  angles.sort((a, b) => a.$1.compareTo(b.$1));
  for (var i = 0; i < 4; i++) {
    final next = (i + 1) % 4;
    final gap = angles[next].$1 + (next == 0 ? 2 * math.pi : 0) - angles[i].$1;
    if (gap < 1e-9 || angles[i].$2 == angles[next].$2) return false;
  }
  return true;
}

class _Event {
  _Event(this.a, this.b, this.point);
  final double a, b;
  final Offset point;
}

List<Offset> _properCrossings(
  List<Offset> gesture,
  Rect gestureBounds,
  PreparedRepeatBody body,
  GeometryWorkBudget budget,
) {
  const eps = 1e-9;
  final grid = body._segments(budget);
  final g = gesture, other = grid.points;
  if (g.length < 2 || other.length < 2) return [];
  final bounds = gestureBounds.expandToInclude(body.bounds);
  final scale = bounds.longestSide, origin = g.first;
  if (!scale.isFinite || scale <= 0) return [];
  final a = _NormalizedPath(g, origin, scale, budget);
  final b = _NormalizedPath(other, origin, scale, budget);
  final aa = a.arcs, ab = b.arcs;
  final aClosed = a.closed, bClosed = b.closed;
  final events = <_Event>[];
  for (var i = 0; i < a.length - 1; i++) {
    final ax = a.x[i], ay = a.y[i], ux = a.x[i + 1] - ax, uy = a.y[i + 1] - ay;
    final uLength = math.sqrt(ux * ux + uy * uy);
    for (final j in grid.candidates(g[i], g[i + 1], 4 * eps * scale, budget)) {
      budget.take(1);
      final vx = b.x[j + 1] - b.x[j], vy = b.y[j + 1] - b.y[j];
      // The margin preserves the reference's endpoint parameter tolerance.
      // Broad-phase rejection never contributes an event itself.
      if (math.max(ax, a.x[i + 1]) + 4 * eps < math.min(b.x[j], b.x[j + 1]) ||
          math.max(b.x[j], b.x[j + 1]) + 4 * eps < math.min(ax, a.x[i + 1]) ||
          math.max(ay, a.y[i + 1]) + 4 * eps < math.min(b.y[j], b.y[j + 1]) ||
          math.max(b.y[j], b.y[j + 1]) + 4 * eps < math.min(ay, a.y[i + 1])) {
        continue;
      }
      final den = ux * vy - uy * vx;
      if (den.abs() <= 1e-12 * uLength * math.sqrt(vx * vx + vy * vy)) continue;
      final dx = b.x[j] - ax, dy = b.y[j] - ay;
      final rawT = (dx * vy - dy * vx) / den, rawS = (dx * uy - dy * ux) / den;
      if (rawT < -eps || rawT > 1 + eps || rawS < -eps || rawS > 1 + eps) {
        continue;
      }
      final t = rawT.clamp(0.0, 1.0), s = rawS.clamp(0.0, 1.0);
      if (!_alternates(_rays(a, i, t), _rays(b, j, s))) continue;
      var ca = aa[i] + t * (aa[i + 1] - aa[i]),
          cb = ab[j] + s * (ab[j + 1] - ab[j]);
      if (aClosed && (ca - aa.last).abs() <= eps) ca = 0;
      if (bClosed && (cb - ab.last).abs() <= eps) cb = 0;
      final position = Offset(ax + ux * t, ay + uy * t);
      budget.take(events.length);
      if (events.any(
        (e) =>
            (ca - e.a).abs() <= eps &&
            (cb - e.b).abs() <= eps &&
            (position - e.point).distance <= eps,
      )) {
        continue;
      }
      events.add(_Event(ca, cb, position));
    }
  }
  budget.take(events.length * events.length.bitLength);
  events.sort((a, b) {
    final first = a.a.compareTo(b.a);
    return first == 0 ? a.b.compareTo(b.b) : first;
  });
  return [for (final e in events) e.point * scale + origin];
}

List<double?>? extractRepeatFeatures(
  List<Offset> points,
  List<PreparedRepeatBody>? bodies,
  GeometryWorkBudget budget, {
  bool Function(PreparedRepeatBody body, Offset point)? visibleCrossing,
}) {
  if (bodies == null) {
    throw ArgumentError('Unresolved context is not an empty list');
  }
  PreparedRepeatBody gesture;
  try {
    gesture = prepareRepeatBody(points, budget);
  } on FormatException {
    return null;
  }
  final sampled = gesture.points;
  if (sampled.length < 2) return null;
  var extent2 = 0.0, mean = Offset.zero;
  budget.take(sampled.length * sampled.length);
  for (var i = 0; i < sampled.length; i++) {
    mean += sampled[i];
    for (var j = 0; j < i; j++) {
      final dx = sampled[i].dx - sampled[j].dx,
          dy = sampled[i].dy - sampled[j].dy;
      extent2 = math.max(extent2, dx * dx + dy * dy);
    }
  }
  if (!extent2.isFinite || extent2 <= 0) return null;
  mean /= sampled.length.toDouble();
  final extent = math.sqrt(extent2), box = gesture.bounds;
  final counts = <int>[], positions = <Offset>[];
  final crossingPath = _clean(sampled, budget);
  for (final body in bodies) {
    budget.take(1);
    final b = body.bounds;
    if (body.points.length < 2 ||
        b.right < box.left ||
        b.left > box.right ||
        b.bottom < box.top ||
        b.top > box.bottom) {
      continue;
    }
    final events = _properCrossings(crossingPath, gesture.bounds, body, budget);
    if (visibleCrossing != null) {
      budget.take(events.length);
      events.removeWhere((p) => !visibleCrossing(body, p));
    }
    if (events.isNotEmpty) {
      counts.add(events.length);
      positions.addAll(events);
    }
  }
  final total = counts.fold<int>(0, (a, b) => a + b);
  double? dispersion, offset;
  if (positions.isNotEmpty) {
    var center = Offset.zero;
    for (final p in positions) {
      center += p;
    }
    center /= positions.length.toDouble();
    var squareSum = 0.0;
    for (final p in positions) {
      squareSum += (p - center).distanceSquared;
    }
    dispersion = math.sqrt(squareSum / positions.length) / extent;
    offset = (center - mean).distance / extent;
  }
  return [
    counts.fold<int>(0, math.max).toDouble(),
    counts.isEmpty ? 0 : counts.where((c) => c >= 2).length / counts.length,
    total == 0 ? 0 : (total - counts.length) / total,
    counts.where((c) => c >= 4).length.toDouble(),
    dispersion,
    offset,
  ];
}
