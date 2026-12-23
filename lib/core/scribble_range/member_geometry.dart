import 'dart:math' as math;
import 'dart:ui';

part 'content_partition.dart';

/// Shared, fail-closed accounting for a single geometry operation.
class GeometryWorkBudget {
  GeometryWorkBudget({this.limit = 1000000});
  final int limit;
  int _used = 0;
  int get used => _used;
  void take(int amount) {
    if (amount < 0) throw ArgumentError.value(amount, 'amount');
    if (_used + amount > limit) {
      throw GeometryWorkBudgetExceeded(
        limit: limit,
        used: _used,
        requested: amount,
      );
    }
    _used += amount;
  }
}

class GeometryWorkBudgetExceeded implements Exception {
  GeometryWorkBudgetExceeded({
    required this.limit,
    required this.used,
    required this.requested,
  });
  final int limit;
  final int used;
  final int requested;
  @override
  String toString() =>
      'GeometryWorkBudgetExceeded(limit=$limit, used=$used, requested=$requested)';
}

int _sortCost(int n) => 3 * n + n * n.bitLength;

// Faithful geometry-only port of content_blocks.py and scope_geometry.py.
const _eps = 1e-9;
double _norm(Offset p) => math.sqrt(p.dx * p.dx + p.dy * p.dy);
double _dot(Offset a, Offset b) => a.dx * b.dx + a.dy * b.dy;
double _cross(Offset a, Offset b) => a.dx * b.dy - a.dy * b.dx;
void _validate(List<Offset> p) {
  if (p.isEmpty || p.any((v) => !v.dx.isFinite || !v.dy.isFinite)) {
    throw ArgumentError('Expected a finite nonempty XY path');
  }
}

class _Item {
  _Item(this.id, this.points, {GeometryWorkBudget? budget}) {
    budget?.take(1 + 2 * points.length);
    _validate(points);
    box = [points.first.dx, points.first.dy, points.first.dx, points.first.dy];
    for (final p in points) {
      box[0] = math.min(box[0], p.dx);
      box[1] = math.min(box[1], p.dy);
      box[2] = math.max(box[2], p.dx);
      box[3] = math.max(box[3], p.dy);
    }
    extent = math.max(box[2] - box[0], box[3] - box[1]);
  }
  final String id;
  final List<Offset> points;
  late final List<double> box;
  late final double extent;
}

double _referenceScale(Iterable<double> extents, {GeometryWorkBudget? budget}) {
  final values = extents.toList();
  budget?.take(_sortCost(values.length));
  final p = values.where((e) => e > 0).toList()..sort();
  if (p.isEmpty) return 0;
  final weights = p.map(math.sqrt).toList();
  final target = weights.fold(0.0, (a, b) => a + b) * (.5 - 1e-12);
  var sum = 0.0;
  for (var i = 0; i < p.length; i++) {
    sum += weights[i];
    if (sum >= target) return p[i];
  }
  return p.last;
}

double _gap(List<double> a, List<double> b) {
  final x = math.max(0.0, math.max(a[0] - b[2], b[0] - a[2]));
  final y = math.max(0.0, math.max(a[1] - b[3], b[1] - a[3]));
  return math.sqrt(x * x + y * y);
}

int _spanWork(int count) => 8 * count + _sortCost(count);

List<double> _orientedSpan(List<Offset> points, {GeometryWorkBudget? budget}) {
  budget?.take(_spanWork(points.length));
  final p = points.map((v) => v - points.first).toList();
  var total = 0.0;
  var center = Offset.zero;
  final deltas = <Offset>[];
  final middles = <Offset>[];
  final lengths = <double>[];
  for (var i = 1; i < p.length; i++) {
    final d = p[i] - p[i - 1];
    final length = _norm(d);
    final mid = (p[i] + p[i - 1]) / 2;
    deltas.add(d);
    middles.add(mid);
    lengths.add(length);
    total += length;
    center += mid * length;
  }
  if (total == 0) return [0, 0];
  center /= total;
  var xx = 0.0, xy = 0.0, yy = 0.0;
  var dxx = 0.0, dxy = 0.0, dyy = 0.0;
  for (var i = 0; i < lengths.length; i++) {
    final c = middles[i] - center, d = deltas[i];
    final w = lengths[i];
    xx += w * c.dx * c.dx;
    xy += w * c.dx * c.dy;
    yy += w * c.dy * c.dy;
    dxx += w * d.dx * d.dx;
    dxy += w * d.dx * d.dy;
    dyy += w * d.dy * d.dy;
  }
  xx = (xx + dxx / 12) / total;
  xy = (xy + dxy / 12) / total;
  yy = (yy + dyy / 12) / total;
  final theta = .5 * math.atan2(2 * xy, xx - yy);
  final axis = Offset(math.cos(theta), math.sin(theta));
  final other = Offset(-axis.dy, axis.dx);
  var lo = double.infinity, hi = double.negativeInfinity;
  var lo2 = double.infinity, hi2 = double.negativeInfinity;
  for (final v in p) {
    final a = _dot(v, axis), b = _dot(v, other);
    lo = math.min(lo, a);
    hi = math.max(hi, a);
    lo2 = math.min(lo2, b);
    hi2 = math.max(hi2, b);
  }
  return [math.max(hi - lo, hi2 - lo2), math.min(hi - lo, hi2 - lo2)];
}

typedef _RoleEvidence = ({
  double preliminary,
  List<double> span,
  int supportCount,
  double pageScale,
});

Map<String, double> intrinsicLocalScales(
  Map<String, List<Offset>> strokes, {
  Set<String>? requestedIds,
  GeometryWorkBudget? budget,
}) =>
    _intrinsicLocalScales(strokes, requestedIds: requestedIds, budget: budget);

Map<String, double> _intrinsicLocalScales(
  Map<String, List<Offset>> strokes, {
  Set<String>? requestedIds,
  GeometryWorkBudget? budget,
  Map<String, _RoleEvidence>? roleEvidence,
}) {
  if (requestedIds != null) {
    budget?.take(requestedIds.length);
    for (final id in requestedIds) {
      if (!strokes.containsKey(id)) {
        throw ArgumentError.value(id, 'requestedIds', 'Unknown stroke ID');
      }
    }
  }
  final items = strokes.entries
      .map((e) => _Item(e.key, e.value, budget: budget))
      .toList();
  budget?.take(_sortCost(items.length) + items.length);
  items.sort((a, b) {
    for (var k = 0; k < 4; k++) {
      final c = a.box[k].compareTo(b.box[k]);
      if (c != 0) return c;
    }
    return 0;
  });
  final requested = [
    for (var i = 0; i < items.length; i++)
      if (requestedIds == null || requestedIds.contains(items[i].id)) i,
  ];
  final pageScale = _referenceScale(items.map((v) => v.extent), budget: budget);
  if (pageScale == 0) return {for (final i in requested) items[i].id: 0};
  final neighbors = <int, List<int>>{};
  final preliminary = <int, double>{};
  final spans = <int, List<double>>{};
  final structural = <int, bool>{};
  List<int> neighborhood(int i) => neighbors.putIfAbsent(i, () {
    budget?.take(items.length);
    return [
      for (var j = 0; j < items.length; j++)
        if (items[j].extent > 0 &&
            _gap(items[i].box, items[j].box) <=
                1.5 * math.max(items[i].extent, items[j].extent))
          j,
    ];
  });
  double estimate(int i, Iterable<int> support) {
    final extents = support.map((j) {
      budget?.take(1);
      return items[j].extent;
    }).toList();
    return extents.isNotEmpty
        ? _referenceScale(extents, budget: budget)
        : (items[i].extent > 0 ? items[i].extent : pageScale);
  }

  bool isStructural(int i) => structural.putIfAbsent(i, () {
    final scale = preliminary.putIfAbsent(
      i,
      () => estimate(i, neighborhood(i)),
    );
    final span = spans.putIfAbsent(
      i,
      () => _orientedSpan(items[i].points, budget: budget),
    );
    if (roleEvidence != null) {
      roleEvidence[items[i].id] = (
        preliminary: scale,
        span: span,
        supportCount: neighborhood(i).length,
        pageScale: pageScale,
      );
    }
    return span[0] > 3 * scale + 1e-10 * pageScale &&
        span[1] <= .35 * span[0] + 1e-10 * pageScale;
  });
  return {
    for (final i in requested)
      items[i].id: estimate(i, neighborhood(i).where((j) => !isStructural(j))),
  };
}

// Same normalized point/segment projection and intersection tolerance as Python.
double _pointDistance(Offset q, Offset a, Offset b) {
  final v = b - a, delta = q - a;
  final length = _norm(v);
  final unit = v / (length > 0 ? length : 1);
  final along = _dot(delta, unit).clamp(0.0, length);
  return _norm(delta - unit * along);
}

bool _cuts(Offset a, Offset b, Offset c, Offset d) {
  final r = b - a, s = d - c;
  final lr = _norm(r), ls = _norm(s);
  if (lr == 0) return false;
  final ru = r / lr;
  if (ls == 0) {
    final t = _dot(c - a, ru) / lr;
    return -_eps / lr <= t &&
        t <= 1 + _eps / lr &&
        _cross(c - a, ru).abs() <= _eps;
  }
  final su = s / ls;
  final den = _cross(ru, su);
  if (den.abs() > _eps) {
    final t = _cross(c - a, su) / den / lr;
    final u = _cross(c - a, ru) / den / ls;
    return -_eps / lr <= t &&
        t <= 1 + _eps / lr &&
        -_eps / ls <= u &&
        u <= 1 + _eps / ls;
  } else if (_cross(c - a, ru).abs() <= _eps) {
    final t0 = _dot(c - a, ru) / lr, t1 = _dot(d - a, ru) / lr;
    return math.max(0.0, math.min(t0, t1)) <=
        math.min(1.0, math.max(t0, t1)) + _eps / lr;
  }
  return false;
}

// Balanced contiguous leaves preserve the original normalized segments. Bounds
// only prune queries; the final distance and crossing predicates stay unchanged.
class _SegmentNode {
  _SegmentNode(this.bounds, this.begin, this.end, [this.left, this.right]);
  final Rect bounds;
  final int begin, end;
  final _SegmentNode? left, right;
}

class _SegmentIndex {
  _SegmentIndex(this.starts, this.ends, this.budget);
  final List<Offset> starts, ends;
  final GeometryWorkBudget? budget;
  late final _SegmentNode? root = _prepare();

  _SegmentNode? _prepare() {
    if (starts.length < 32) return null;
    budget?.take(2 * starts.length);
    if (starts.any((p) => !p.dx.isFinite || !p.dy.isFinite) ||
        ends.any((p) => !p.dx.isFinite || !p.dy.isFinite)) {
      return null;
    }
    return _build(0, starts.length);
  }

  _SegmentNode _build(int begin, int end) {
    budget?.take(1);
    if (end - begin <= 8) {
      budget?.take(end - begin);
      var bounds = Rect.fromPoints(starts[begin], ends[begin]);
      for (var i = begin + 1; i < end; i++) {
        bounds = bounds.expandToInclude(Rect.fromPoints(starts[i], ends[i]));
      }
      return _SegmentNode(bounds, begin, end);
    }
    final middle = (begin + end) ~/ 2;
    final left = _build(begin, middle), right = _build(middle, end);
    return _SegmentNode(
      left.bounds.expandToInclude(right.bounds),
      begin,
      end,
      left,
      right,
    );
  }

  late final _bounds = _segmentBounds();
  Rect _segmentBounds() {
    var result = Rect.fromPoints(starts.first, ends.first);
    for (var i = 1; i < starts.length; i++) {
      result = result.expandToInclude(Rect.fromPoints(starts[i], ends[i]));
    }
    return result;
  }

  double distance(Offset point, {double maximum = double.infinity}) {
    final tree = root;
    var best = double.infinity;
    void project(int begin, int end) {
      for (var i = begin; i < end; i++) {
        budget?.take(1);
        best = math.min(best, _pointDistance(point, starts[i], ends[i]));
      }
    }

    // Roundoff can place a computed projection just outside its segment box.
    // A conservative broad-phase pad keeps those near ties in the exact search.
    final pad =
        2 * _eps * math.max(1, math.max(point.dx.abs(), point.dy.abs()));
    double boxDistance(Rect b) {
      final dx = math.max(
        0.0,
        math.max(b.left - point.dx, point.dx - b.right) - pad,
      );
      final dy = math.max(
        0.0,
        math.max(b.top - point.dy, point.dy - b.bottom) - pad,
      );
      return _norm(Offset(dx, dy));
    }

    double lowerBound(_SegmentNode node) {
      budget?.take(1);
      return boxDistance(node.bounds);
    }

    if (tree == null || !point.dx.isFinite || !point.dy.isFinite) {
      // Bounded attachment queries may reject a remote point before projecting
      // it onto every short member segment. Default distance queries retain
      // their original search and metered visit sequence.
      if (maximum.isFinite &&
          starts.isNotEmpty &&
          boxDistance(_bounds) > maximum) {
        return double.infinity;
      }
      project(0, starts.length);
      return best;
    }

    void visit(_SegmentNode node, double lower) {
      if (lower > best || lower > maximum) return;
      final left = node.left, right = node.right;
      if (left == null || right == null) {
        project(node.begin, node.end);
        return;
      }
      final a = lowerBound(left), b = lowerBound(right);
      if (a <= b) {
        visit(left, a);
        visit(right, b);
      } else {
        visit(right, b);
        visit(left, a);
      }
    }

    visit(tree, lowerBound(tree));
    return best;
  }

  bool cuts(Offset a, Offset b) {
    final tree = root;
    final left = math.min(a.dx, b.dx) - 2 * _eps;
    final top = math.min(a.dy, b.dy) - 2 * _eps;
    final right = math.max(a.dx, b.dx) + 2 * _eps;
    final bottom = math.max(a.dy, b.dy) + 2 * _eps;
    bool crosses(int begin, int end) {
      for (var i = begin; i < end; i++) {
        budget?.take(1);
        final c = starts[i], d = ends[i];
        if (math.max(c.dx, d.dx) >= left &&
            math.max(c.dy, d.dy) >= top &&
            math.min(c.dx, d.dx) <= right &&
            math.min(c.dy, d.dy) <= bottom) {
          budget?.take(1);
          if (_cuts(a, b, c, d)) return true;
        }
      }
      return false;
    }

    if (tree == null ||
        !a.dx.isFinite ||
        !a.dy.isFinite ||
        !b.dx.isFinite ||
        !b.dy.isFinite) {
      return crosses(0, starts.length);
    }
    bool visit(_SegmentNode node) {
      budget?.take(1);
      final box = node.bounds;
      if (box.right < left ||
          box.bottom < top ||
          box.left > right ||
          box.top > bottom) {
        return false;
      }
      final a = node.left, b = node.right;
      return a == null || b == null
          ? crosses(node.begin, node.end)
          : visit(a) || visit(b);
    }

    return visit(tree);
  }
}

class _PolylineSet {
  _PolylineSet(List<List<Offset>> paths, {this.budget}) {
    for (final p in paths) {
      budget?.take(3 * p.length);
      _validate(p);
    }
    origin = paths.isEmpty ? Offset.zero : paths.first.first;
    scale = 0;
    for (final path in paths) {
      for (final p in path) {
        final v = p - origin;
        scale = math.max(scale, math.max(v.dx.abs(), v.dy.abs()));
      }
    }
    if (scale == 0) scale = 1;
    for (final path in paths) {
      final p = path.map((v) => (v - origin) / scale).toList();
      if (p.length == 1) {
        starts.add(p.first);
        ends.add(p.first);
      }
      for (var i = 1; i < p.length; i++) {
        starts.add(p[i - 1]);
        ends.add(p[i]);
      }
    }
  }
  late final Offset origin;
  late double scale;
  final GeometryWorkBudget? budget;
  final starts = <Offset>[], ends = <Offset>[];
  late final _SegmentIndex index = _SegmentIndex(starts, ends, budget);
  double distance(Offset point) {
    final p = (point - origin) / scale;
    return index.distance(p) * scale;
  }

  // A finite maximum is used only where a caller discards larger distances.
  // Every admitted minimum remains exact, including threshold equality.
  double minimum(List<Offset> path, {double maximum = double.infinity}) {
    final p = path.map((v) => (v - origin) / scale).toList();
    final limit = maximum / scale;
    // Actual crossings prove the exact minimum is zero. Check them before
    // projecting every member sample onto every gesture segment. This keeps
    // the same normalized predicate and worst-case work allowance.
    for (var i = 1; i < p.length; i++) {
      if (index.cuts(p[i - 1], p[i])) return 0;
    }
    var best = double.infinity;
    for (final q in p) {
      best = math.min(
        best,
        index.distance(
          q,
          maximum: limit.isFinite ? math.min(best, limit) : double.infinity,
        ),
      );
    }
    if (p.length > 1) {
      final member = _SegmentIndex(
        p.sublist(0, p.length - 1),
        p.sublist(1),
        budget,
      );
      final distances = <Offset, double>{};
      double endpointDistance(Offset point) {
        budget?.take(1);
        return distances.putIfAbsent(
          point,
          () => member.distance(
            point,
            maximum: limit.isFinite ? math.min(best, limit) : double.infinity,
          ),
        );
      }

      for (var j = 0; j < starts.length; j++) {
        best = math.min(best, endpointDistance(starts[j]));
        best = math.min(best, endpointDistance(ends[j]));
      }
    }
    return best * scale;
  }
}

/// Minimum separation of two display centerlines, including segment crossings.
double memberCenterlineGap(
  List<Offset> a,
  List<Offset> b,
  GeometryWorkBudget budget,
) {
  budget.take(4 * a.length * b.length);
  return _PolylineSet([a]).minimum(b);
}

List<Offset> _probes(List<Offset> p) {
  final points = <Offset>[p.first];
  final arcs = <double>[0];
  var total = 0.0;
  for (var i = 1; i < p.length; i++) {
    final length = _norm(p[i] - p[i - 1]);
    final previous = total;
    total += length;
    if (total > previous) {
      points.add(p[i]);
      arcs.add(total);
    }
  }
  if (total == 0) return [p.first];
  var j = 1;
  return List.generate(128, (i) {
    final t = (i + .5) * total / 128;
    while (j < arcs.length - 1 && arcs[j] < t) {
      j++;
    }
    final fraction = (t - arcs[j - 1]) / (arcs[j] - arcs[j - 1]);
    return points[j - 1] + (points[j] - points[j - 1]) * fraction;
  });
}

double _quantile(List<double> sorted, double q) {
  final index = (sorted.length - 1) * q;
  final lo = index.floor(), hi = index.ceil();
  return sorted[lo] + (sorted[hi] - sorted[lo]) * (index - lo);
}

List<double> memberDistanceFeatures(
  List<Offset> member,
  List<List<Offset>> gestures,
  double scale, {
  GeometryWorkBudget? budget,
}) {
  if (!(scale > 0)) {
    return [0, double.nan, double.nan, double.nan, double.nan, double.nan];
  }
  budget?.take(member.length + 128);
  _validate(member);
  final paths = _PolylineSet(gestures, budget: budget);
  return _distanceFeatureValues(member, paths, scale);
}

/// Reuse one immutable gesture index across a requested feature batch.
Map<String, List<double>> memberDistanceFeatureBatch(
  Map<String, List<Offset>> members,
  List<List<Offset>> gestures,
  Map<String, double> scales, {
  GeometryWorkBudget? budget,
}) {
  final result = <String, List<double>>{};
  _PolylineSet? paths;
  budget?.take(2 * members.length);
  for (final entry in members.entries) {
    final scale = scales[entry.key]!;
    if (!(scale > 0)) {
      result[entry.key] = [
        0,
        double.nan,
        double.nan,
        double.nan,
        double.nan,
        double.nan,
      ];
      continue;
    }
    final member = entry.value;
    budget?.take(member.length + 128);
    _validate(member);
    paths ??= _PolylineSet(gestures, budget: budget);
    result[entry.key] = _distanceFeatureValues(member, paths, scale);
  }
  return result;
}

List<double> _distanceFeatureValues(
  List<Offset> member,
  _PolylineSet paths,
  double scale,
) {
  final distances = _probes(member)
      .map((p) => paths.distance(p) / scale)
      .toList();
  final mean = distances.fold(0.0, (a, b) => a + b) / distances.length;
  distances.sort();
  final values = [
    paths.minimum(member) / scale,
    _quantile(distances, .1),
    _quantile(distances, .5),
    _quantile(distances, .9),
    mean,
  ];
  return [
    1,
    ...values.map((v) => v.isFinite ? (v * 1e6 + .5).floorToDouble() / 1e6 : v),
  ];
}
