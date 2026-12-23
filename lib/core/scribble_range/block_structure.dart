part of '../scribble_eraser.dart';

/// A compact sweep qualifies as whole deletion only when it covers a complete
/// matrix equation: facing sides, occupied cells and a directly swept prefix.
/// A partial row, unmatched bracket or ambiguous prefix keeps precise erasure.
Set<String>? _selectMatrixEquation(
  MemberContext context,
  ContentPartition partition,
  SpatialIndex search,
  List<Offset> hull,
  Rect region,
  double scale,
  GeometryWorkBudget budget,
) {
  final bounds = <String, Rect>{};
  Rect box(String id) => bounds.putIfAbsent(id, () {
    final points = context.geometry[id]!;
    budget.take(points.length);
    return boundsOfPoints(points);
  });
  final coverage = <String, double>{};
  double covered(String id) => coverage.putIfAbsent(id, () {
    final measure = _measureBlockCoverage(context.geometry[id]!, hull, budget);
    return measure.length == 0
        ? measure.covered
        : measure.covered / measure.length;
  });

  final members = search
      .query(region.inflate(.5 * scale))
      .where(context.geometry.containsKey)
      .toList();
  final leftSides = <String>[], rightSides = <String>[];
  for (final id in members) {
    budget.take(1);
    if (partition.roles[id] != 'structure') continue;
    final b = box(id);
    if (b.height < 2.2 * scale ||
        b.width > .38 * b.height ||
        b.height < .85 * region.height ||
        !region.contains(b.center)) {
      continue;
    }
    final facing = _bracketFacing(context.geometry[id]!, b, budget);
    if (facing == 0 || covered(id) < .40) continue;
    (facing > 0 ? leftSides : rightSides).add(id);
  }
  if (leftSides.length != 1 || rightSides.length != 1) return null;
  final left = leftSides.single, right = rightSides.single;
  final a = box(left), b = box(right);
  final top = math.max(a.top, b.top), bottom = math.min(a.bottom, b.bottom);
  final height = math.max(a.height, b.height);
  final width = b.center.dx - a.center.dx;
  if (bottom - top < .82 * height ||
      width < .65 * height ||
      width > 2.5 * height ||
      width < .45 * region.width) {
    return null;
  }

  final interior = Rect.fromLTRB(a.right, top, b.left, bottom);
  if (interior.isEmpty) return null;
  final cells = <String>{};
  final columnRowCoverage = <int>{};
  for (final id in search.query(interior)) {
    budget.take(1);
    final center = partition.bodyCenters[id];
    if (center == null || !interior.contains(center)) continue;
    final role = partition.roles[id];
    final cell = box(id);
    if (role == 'structure' ||
        cell.left < interior.left ||
        cell.right > interior.right ||
        cell.top < top - .20 * scale ||
        cell.bottom > bottom + .20 * scale ||
        covered(id) < .50) {
      return null;
    }
    if (role == 'body') {
      final quadrant =
          (center.dx >= interior.center.dx ? 1 : 0) |
          (center.dy >= interior.center.dy ? 2 : 0);
      columnRowCoverage.add(quadrant);
    }
    cells.add(id);
  }
  if (columnRowCoverage.length != 4) return null;

  // The two directly swept bars are the bridge to the left-hand side. Deliberate
  // gaps on either side keep a neighboring sentence outside this equation.
  final bars = <String>[];
  for (final id in members) {
    budget.take(1);
    if (partition.roles[id] != 'mark') continue;
    final m = box(id);
    if (m.right > a.left ||
        a.left - m.right > scale ||
        m.center.dy < a.top ||
        m.center.dy > a.center.dy ||
        m.width < .25 * scale ||
        m.width > .80 * scale ||
        m.height > .36 * m.width ||
        covered(id) < .75) {
      continue;
    }
    bars.add(id);
  }
  if (bars.length != 2) return null;
  final c = box(bars.first), d = box(bars.last);
  final sharedWidth = math.min(c.right, d.right) - math.max(c.left, d.left);
  final barSpacing = (c.center.dy - d.center.dy).abs();
  if (sharedWidth < .65 * math.min(c.width, d.width) ||
      barSpacing < .15 * scale ||
      barSpacing > .55 * scale) {
    return null;
  }
  final equals = c.expandToInclude(d);
  final prefix = <String>[];
  for (final id in members) {
    budget.take(1);
    if (partition.roles[id] != 'body') continue;
    final m = box(id);
    if (m.right > equals.left ||
        equals.left - m.right > .8 * scale ||
        (m.center.dy - equals.center.dy).abs() > .35 * scale ||
        m.longestSide > 1.55 * scale ||
        covered(id) <= .50) {
      continue;
    }
    final points = context.geometry[id]!;
    budget.take(points.length * hull.length);
    if (!points.every(
      (p) => _inside(p, p, hull, inset: -.45 * scale) != null,
    )) {
      continue;
    }
    prefix.add(id);
  }
  if (prefix.length != 1) return null;
  return {left, right, ...cells, ...bars, prefix.single};
}

/// Positive is an opening bracket. Compare the hooks to the central stem so
/// slanted straight lines do not provide enclosure evidence.
int _bracketFacing(
  List<Offset> points,
  Rect bounds,
  GeometryWorkBudget budget,
) {
  if (bounds.width <= 0 ||
      (points.first.dy - points.last.dy).abs() < .80 * bounds.height) {
    return 0;
  }
  budget.take(2 * points.length);
  final upper = bounds.top + .33 * bounds.height;
  final lower = bounds.top + .67 * bounds.height;
  var first = points.first, second = points.first;
  for (final p in points.skip(1)) {
    if ((p.dy - upper).abs() < (first.dy - upper).abs()) first = p;
    if ((p.dy - lower).abs() < (second.dy - lower).abs()) second = p;
  }
  if (second.dy - first.dy < .17 * bounds.height) return 0;
  final slope = (second.dx - first.dx) / (second.dy - first.dy);
  final hook = .14 * bounds.width;
  var topIn = 0.0, topOut = 0.0, bottomIn = 0.0, bottomOut = 0.0;
  for (final p in points) {
    final gap = p.dx - (first.dx + slope * (p.dy - first.dy));
    if (p.dy < bounds.top + .17 * bounds.height) {
      topIn = math.max(topIn, gap);
      topOut = math.max(topOut, -gap);
    }
    if (p.dy > bounds.bottom - .17 * bounds.height) {
      bottomIn = math.max(bottomIn, gap);
      bottomOut = math.max(bottomOut, -gap);
    }
  }
  int facing(double positive, double negative) {
    if (positive >= hook && positive > 1.5 * negative) return 1;
    if (negative >= hook && negative > 1.5 * positive) return -1;
    return 0;
  }

  final top = facing(topIn, topOut), bottom = facing(bottomIn, bottomOut);
  return top == bottom ? top : 0;
}

/// Keep a short bar with a clearly owned body when the sweep grazes the bar.
/// A closer or comparably close retained body vetoes that attachment.
Set<String> _completeGrazedCrossbars(
  MemberContext context,
  ContentPartition partition,
  List<_SweepBlock> nearbyBlocks,
  SpatialIndex search,
  List<Offset> hull,
  double scale,
  Set<String> selected,
) {
  final work = GeometryWorkBudget(limit: _DirectContactBudget.maxComparisons);
  final attachmentGap = .22 * scale;
  try {
    final bars = <String>{};
    for (final candidate in nearbyBlocks) {
      final block = candidate.block;
      if (block.kind != 'mark' || selected.contains(block.members.single)) {
        continue;
      }
      final id = block.members.single;
      final points = context.geometry[id]!;
      work.take(points.length);
      final b = boundsOfPoints(points);
      if (b.width < .25 * scale ||
          b.width > .65 * scale ||
          b.width < 4 * b.height) {
        continue;
      }
      work.take(points.length * hull.length);
      if (!points.every(
        (p) => _inside(p, p, hull, inset: -.10 * scale) != null,
      )) {
        continue;
      }
      final coverage = _measureBlockCoverage(points, hull, work);
      if (coverage.covered < .05 * coverage.length) continue;
      var owned = double.infinity, retained = double.infinity;
      for (final peer in search.query(b.inflate(.35 * scale))) {
        work.take(1);
        if (partition.roles[peer] != 'body') continue;
        final body = context.geometry[peer]!;
        final distance = memberCenterlineGap(points, body, work);
        if (selected.contains(peer)) {
          if (distance > attachmentGap) continue;
          final bodyCoverage = _measureBlockCoverage(body, hull, work);
          if (bodyCoverage.covered >= .60 * bodyCoverage.length) {
            owned = math.min(owned, distance);
          }
        } else {
          retained = math.min(retained, distance);
        }
      }
      if (owned <= attachmentGap && owned + .12 * scale < retained) {
        bars.add(id);
      }
    }
    return bars;
  } on GeometryWorkBudgetExceeded {
    return {};
  }
}

/// Directly swept matrix sides and distributed interior ink can own a short
/// edge member that lies between passes. A side on its own grants no scope.
Set<String> _completeEnclosedMarks(
  MemberContext context,
  ContentPartition partition,
  List<_SweepBlock> nearbyBlocks,
  SpatialIndex search,
  List<Offset> hull,
  double scale,
  Set<String> selected,
) {
  final work = GeometryWorkBudget(limit: _DirectContactBudget.maxComparisons);
  try {
    final sides = <Rect>[];
    for (final candidate in nearbyBlocks) {
      final block = candidate.block;
      final b = block.bounds;
      if (block.kind != 'structure' ||
          b.height < 2.4 * scale ||
          b.width > .38 * b.height ||
          !selected.contains(block.members.single)) {
        continue;
      }
      final points = context.geometry[block.members.single]!;
      if ((points.first.dy - points.last.dy).abs() < .80 * b.height) continue;
      final coverage = _measureBlockCoverage(points, hull, work);
      if (coverage.covered >= .65 * coverage.length) sides.add(b);
    }
    final pairs = <(int, int, Rect)>[];
    final partners = List<int>.filled(sides.length, 0);
    for (final (index, first) in sides.indexed) {
      for (var j = index + 1; j < sides.length; j++) {
        work.take(1);
        final second = sides[j];
        final height = math.max(first.height, second.height);
        final sharedHeight =
            math.min(first.bottom, second.bottom) -
            math.max(first.top, second.top);
        final width = (first.center.dx - second.center.dx).abs();
        if (sharedHeight < .82 * height ||
            width < .55 * height ||
            width > 2.8 * height) {
          continue;
        }
        final interior = Rect.fromLTRB(
          math.min(first.center.dx, second.center.dx),
          math.min(first.top, second.top),
          math.max(first.center.dx, second.center.dx),
          math.max(first.bottom, second.bottom),
        );
        partners[index]++;
        partners[j]++;
        pairs.add((index, j, interior));
      }
    }

    final marks = <String>{};
    for (final (a, b, interior) in pairs) {
      if (partners[a] != 1 || partners[b] != 1) continue;
      final candidates = <String>[];
      var bodyCount = 0, ownedCount = 0;
      Rect? anchors;
      for (final id in search.query(interior)) {
        work.take(1);
        final center = partition.bodyCenters[id];
        if (center == null || !interior.contains(center)) continue;
        final role = partition.roles[id];
        if (role == 'body') {
          bodyCount++;
          if (!selected.contains(id)) continue;
          ownedCount++;
          final pointRect = Rect.fromPoints(center, center);
          anchors = anchors?.expandToInclude(pointRect) ?? pointRect;
        } else if (role == 'mark' && !selected.contains(id)) {
          candidates.add(id);
        }
      }
      if (ownedCount < 6 ||
          4 * ownedCount < 3 * bodyCount ||
          anchors!.width < .32 * interior.width ||
          anchors.height < .38 * interior.height) {
        continue;
      }
      for (final id in candidates) {
        final points = context.geometry[id]!;
        work.take(points.length * (hull.length + 1));
        if (boundsOfPoints(points).longestSide > .80 * scale ||
            !points.every(
              (p) =>
                  interior.contains(p) &&
                  _inside(p, p, hull, inset: -.45 * scale) != null,
            )) {
          continue;
        }
        final coverage = _measureBlockCoverage(points, hull, work);
        if (coverage.covered > 0 && coverage.covered >= .10 * coverage.length) {
          marks.add(id);
        }
      }
    }
    return marks;
  } on GeometryWorkBudgetExceeded {
    return {};
  }
}

/// A swept summation and upper limit can own its detached lower limit when
/// the two sides of that lower limit both reach the sweep.
Set<String> _completeStackedSummationLimits(
  MemberContext context,
  ContentPartition partition,
  SpatialIndex search,
  List<Offset> hull,
  double scale,
  Set<String> selected,
) {
  final work = GeometryWorkBudget(limit: _DirectContactBudget.maxComparisons);
  bool looksLikeSummation(List<Offset> points, Rect bounds) {
    final ordered = points.first.dy <= points.last.dy
        ? points
        : points.reversed;
    var phase = 0;
    for (final point in ordered) {
      final x = (point.dx - bounds.left) / bounds.width;
      final y = (point.dy - bounds.top) / bounds.height;
      if ((phase == 0 && x <= .26 && y <= .32) ||
          (phase == 1 && x >= .68 && y > .32 && y <= .65) ||
          (phase == 2 && x <= .26 && y >= .73) ||
          (phase == 3 && x >= .70 && y >= .77)) {
        if (++phase == 4) return true;
      }
    }
    return false;
  }

  final limits = <String>{};
  try {
    for (final id in selected) {
      if (partition.roles[id] != 'body') continue;
      final points = context.geometry[id]!;
      work.take(2 * points.length);
      final b = boundsOfPoints(points);
      if (b.height < scale ||
          b.height > 1.8 * scale ||
          b.width < .75 * b.height ||
          b.width > 1.65 * b.height ||
          (points.first.dy - points.last.dy).abs() < .72 * b.height ||
          !looksLikeSummation(points, b)) {
        continue;
      }
      final coverage = _measureBlockCoverage(points, hull, work);
      if (coverage.covered < .75 * coverage.length) continue;

      final height = b.height;
      final upper = Rect.fromLTRB(
        b.left - .18 * height,
        b.top - 1.35 * height,
        b.right + .18 * height,
        b.top,
      );
      final lower = Rect.fromLTRB(
        b.left - .55 * height,
        b.bottom,
        b.right + .55 * height,
        b.bottom + 1.5 * height,
      );
      bool enclosed(Rect zone, Rect member) =>
          zone.left <= member.left &&
          zone.right >= member.right &&
          zone.top <= member.top &&
          zone.bottom >= member.bottom;
      final hasUpper = search.query(upper).any((peer) {
        work.take(1);
        if (!selected.contains(peer)) return false;
        final geometry = context.geometry[peer]!;
        work.take(geometry.length);
        final mark = boundsOfPoints(geometry);
        return enclosed(upper, mark) &&
            mark.height >= .35 * height &&
            b.top - mark.bottom <= .5 * height &&
            mark.center.dx >= b.left &&
            mark.center.dx <= b.right;
      });
      if (!hasUpper) continue;

      final lowerMembers = <String, Rect>{};
      final left = <Rect>[], right = <Rect>[];
      for (final peer in search.query(lower)) {
        work.take(1);
        final geometry = context.geometry[peer];
        if (geometry == null) continue;
        work.take(geometry.length);
        final mark = boundsOfPoints(geometry);
        if (!enclosed(lower, mark) ||
            mark.longestSide > height ||
            mark.top > b.bottom + height) {
          continue;
        }
        lowerMembers[peer] = mark;
        if (mark.height < .50 * height) continue;
        work.take(geometry.length * hull.length);
        if (!geometry.any((point) => _inside(point, point, hull) != null)) {
          continue;
        }
        if (mark.center.dx < b.center.dx - .15 * height) left.add(mark);
        if (mark.center.dx > b.center.dx + .15 * height) right.add(mark);
      }
      if (left.length != 1 || right.length != 1) continue;
      final a = left.single, c = right.single;
      final overlap = math.min(a.bottom, c.bottom) - math.max(a.top, c.top);
      if (overlap < .50 * math.min(a.height, c.height)) continue;
      final band = a.expandToInclude(c).inflate(.12 * height);
      for (final MapEntry(key: peer, value: bounds) in lowerMembers.entries) {
        if (enclosed(band, bounds)) limits.add(peer);
      }
    }
    return limits;
  } on GeometryWorkBudgetExceeded {
    return {};
  }
}

/// A dashed separator may extend just past a broad sweep. Complete its
/// terminal dash only from two consecutive, directly swept dashes, without
/// allowing inferred dashes to extend the line again.
Set<String> _completeDashedBoundaries(
  MemberContext context,
  ContentPartition partition,
  List<_SweepBlock> nearbyBlocks,
  SpatialIndex search,
  List<Offset> hull,
  double scale,
  Set<String> selected,
) {
  final work = GeometryWorkBudget(limit: _DirectContactBudget.maxComparisons);
  final boundsById = <String, Rect?>{};
  Rect? dashBounds(String id) => boundsById.putIfAbsent(id, () {
    final points = context.geometry[id];
    if (points == null || points.length < 2) return null;
    work.take(points.length);
    final bounds = boundsOfPoints(points);
    if (bounds.height < .15 * scale ||
        bounds.height > .90 * scale ||
        bounds.width > .45 * bounds.height) {
      return null;
    }
    var length = 0.0;
    for (var i = 1; i < points.length; i++) {
      length += (points[i] - points[i - 1]).distance;
    }
    if ((points.last.dy - points.first.dy).abs() < .85 * length) return null;
    return bounds;
  });

  final swept = <String, bool>{};
  bool directlySwept(String id) => swept.putIfAbsent(id, () {
    if (!selected.contains(id)) return false;
    final measured = _measureBlockCoverage(context.geometry[id]!, hull, work);
    return measured.covered >= .60 * measured.length;
  });

  final terminals = <String>{};
  try {
    for (final candidate in nearbyBlocks) {
      final block = candidate.block;
      if (block.kind != 'mark' || block.members.length != 1) continue;
      final id = block.members.single;
      if (selected.contains(id) || partition.roles[id] != 'mark') continue;
      final bounds = dashBounds(id);
      if (bounds == null) continue;
      final center = bounds.center;
      work.take(hull.length);
      if (_inside(center, center, hull, inset: -.72 * scale) == null) continue;

      final above = <(String, Rect)>[], below = <(String, Rect)>[];
      final strip = Rect.fromCenter(
        center: center,
        width: .95 * scale,
        height: 9 * scale,
      );
      for (final peerId in search.query(strip)) {
        work.take(1);
        if (peerId == id) continue;
        final peer = dashBounds(peerId);
        if (peer == null) continue;
        final delta = peer.center - center;
        if (delta.dy.abs() < scale ||
            delta.dx.abs() > .13 * delta.dy.abs() ||
            peer.height < .50 * bounds.height ||
            peer.height > 2 * bounds.height) {
          continue;
        }
        (delta.dy < 0 ? above : below).add((peerId, peer));
      }
      bool supportedBy(List<(String, Rect)> side) {
        if (side.length < 2) return false;
        work.take(side.length * side.length.bitLength);
        double distance(Rect peer) => (peer.center.dy - center.dy).abs();
        side.sort((a, b) => distance(a.$2).compareTo(distance(b.$2)));
        final (firstId, first) = side[0];
        final (secondId, second) = side[1];
        final gap = distance(first);
        final cadence = distance(second) - gap;
        if (cadence < .80 * scale ||
            gap < .55 * cadence ||
            gap > 1.85 * cadence) {
          return false;
        }
        final lineSlope =
            (second.center.dx - first.center.dx) /
            (second.center.dy - first.center.dy);
        final predictedX =
            first.center.dx + lineSlope * (center.dy - first.center.dy);
        return (center.dx - predictedX).abs() <= .14 * scale &&
            directlySwept(firstId) &&
            directlySwept(secondId);
      }

      if ((above.isEmpty && supportedBy(below)) ||
          (below.isEmpty && supportedBy(above))) {
        terminals.add(id);
      }
    }
    return terminals;
  } on GeometryWorkBudgetExceeded {
    return {};
  }
}

/// The top or bottom of a tall delimiter can be written as a separate short
/// stroke. Match endpoint geometry before including the cap in the block.
void _completeStructuralCaps(
  MemberContext context,
  List<_SweepBlock> nearbyBlocks,
  List<Offset> hull,
  double glyphScale,
  GeometryWorkBudget budget,
  Set<String> selected,
) {
  final structures = nearbyBlocks
      .where(
        (candidate) =>
            candidate.block.kind == 'structure' &&
            candidate.bounds.height >= 1.5 * candidate.bounds.width,
      )
      .toList();
  if (structures.isEmpty) return;
  final caps = <String>{};
  for (final candidate in nearbyBlocks) {
    final block = candidate.block;
    // Tall neighboring structures can make a small mark inherit an
    // oversized scale. Use the swept handwriting as an upper bound.
    const maxCapScaleInGlyphs = 1.65;
    final scale = math.min(candidate.scale, maxCapScaleInGlyphs * glyphScale);
    final id = block.members.first;
    if (block.kind != 'mark' ||
        selected.contains(id) ||
        scale <= 0 ||
        block.bounds.width > 1.10 * scale ||
        block.bounds.height > .40 * scale) {
      continue;
    }
    final points = context.geometry[id]!;
    var nearestOwned = double.infinity, nearestKept = double.infinity;
    // A very small mark can sit detached from the long stroke it finishes.
    final tinyMark = block.bounds.longestSide <= .25 * scale;
    final endpointReach = (tinyMark ? .40 : .20) * scale;
    for (final structure in structures) {
      budget.take(1);
      if (!block.bounds.inflate(endpointReach).overlaps(structure.bounds)) {
        continue;
      }
      final member = structure.block.members.single;
      final geometry = context.geometry[member]!;
      // Only either visible end can support a cap, never the full side.
      var distance = double.infinity;
      for (final tip in [geometry.first, geometry.last]) {
        if (!block.bounds.inflate(endpointReach).contains(tip)) continue;
        budget.take(points.length);
        if (points.length == 1) {
          distance = math.min(distance, (points.single - tip).distance);
        } else {
          for (var i = 1; i < points.length; i++) {
            distance = math.min(
              distance,
              distanceToSegment(tip, points[i - 1], points[i]),
            );
          }
        }
      }
      if (selected.contains(member)) {
        nearestOwned = math.min(nearestOwned, distance);
      } else {
        nearestKept = math.min(nearestKept, distance);
      }
    }
    if (nearestOwned > endpointReach ||
        nearestKept <= nearestOwned + .10 * scale) {
      continue;
    }
    budget.take(points.length * hull.length);
    if (points.every(
      (point) => _inside(point, point, hull, inset: -scale) != null,
    )) {
      caps.add(id);
    }
  }
  selected.addAll(caps);
}

/// Finish a uniquely paired matrix fence after its interior is already owned.
/// Unlike compact-equation recognition, this grants no new body or prefix
/// ownership and does not compare bracket height with the whole gesture.
Set<String> _completeOwnedMatrixFences(
  MemberContext context,
  ContentPartition partition,
  List<_SweepBlock> nearbyBlocks,
  SpatialIndex search,
  List<Offset> hull,
  Rect region,
  double scale,
  Set<String> selected,
  GeometryWorkBudget budget,
  List<NoteObject> sourceObjects,
) {
  try {
    budget.take(nearbyBlocks.length);
    if (!nearbyBlocks.any(
      (candidate) =>
          candidate.block.kind == 'structure' &&
          !selected.contains(candidate.block.members.single),
    )) {
      return {};
    }
    final sides = <({String id, Rect bounds, int facing})>[];
    for (final candidate in nearbyBlocks) {
      budget.take(1);
      if (candidate.block.kind != 'structure') continue;
      final id = candidate.block.members.single;
      final points = context.geometry[id]!;
      budget.take(points.length);
      final bounds = boundsOfPoints(points);
      // Reuse the existing compact-matrix side and contact requirements.
      if (bounds.height < 2.2 * scale ||
          bounds.width > .38 * bounds.height ||
          !region.contains(bounds.center)) {
        continue;
      }
      final facing = _bracketFacing(points, bounds, budget);
      if (facing == 0) continue;
      final coverage = _measureBlockCoverage(points, hull, budget);
      if (coverage.length == 0 || coverage.covered < .40 * coverage.length) {
        continue;
      }
      sides.add((id: id, bounds: bounds, facing: facing));
    }
    final pairs = <(String, String, Rect)>[];
    final partners = <String, int>{};
    for (final left in sides.where((side) => side.facing > 0)) {
      for (final right in sides.where((side) => side.facing < 0)) {
        budget.take(1);
        final a = left.bounds, b = right.bounds;
        final top = math.max(a.top, b.top),
            bottom = math.min(a.bottom, b.bottom);
        final height = math.max(a.height, b.height);
        final width = b.center.dx - a.center.dx;
        if (bottom - top < .82 * height ||
            width < .65 * height ||
            width > 2.5 * height) {
          continue;
        }
        final interior = Rect.fromLTRB(a.right, top, b.left, bottom);
        if (interior.isEmpty) continue;
        pairs.add((left.id, right.id, interior));
        partners.update(left.id, (count) => count + 1, ifAbsent: () => 1);
        partners.update(right.id, (count) => count + 1, ifAbsent: () => 1);
      }
    }
    if (pairs.isEmpty) return {};
    budget.take(sourceObjects.length);
    final retainedBounds = {
      for (final object in sourceObjects)
        if (!selected.contains(object.id) &&
            object.opacity > 0 &&
            (object.type != ObjectType.ink ||
                (object.points.isNotEmpty && (object.color >> 24) != 0)))
          object.id: objectBounds(object),
    };
    final proposals = <String>{};
    for (final (left, right, interior) in pairs) {
      budget.take(1);
      // New fences never become evidence for another pair in this pass.
      if (partners[left] != 1 ||
          partners[right] != 1 ||
          (!selected.contains(left) && !selected.contains(right)) ||
          (selected.contains(left) && selected.contains(right))) {
        continue;
      }
      // Retained ink can cross the interior with its center outside it. This
      // metadata veto also covers locked ink and non-ink objects without
      // sampling them. The candidate pair itself is checked separately.
      budget.take(retainedBounds.length);
      if (retainedBounds.entries.any(
        (entry) =>
            entry.key != left &&
            entry.key != right &&
            entry.value.overlaps(interior),
      )) {
        continue;
      }
      final quadrants = <int>{};
      var retainedInterior = false;
      for (final id in search.query(interior)) {
        budget.take(1);
        if (id == left || id == right) continue;
        final center = partition.bodyCenters[id];
        if (center == null || !interior.contains(center)) continue;
        // A nested structure or any surviving cell vetoes completion. Only
        // the already accepted selection can justify removing a fence.
        if (partition.roles[id] == 'structure' || !selected.contains(id)) {
          retainedInterior = true;
          break;
        }
        if (partition.roles[id] == 'body') {
          quadrants.add(
            (center.dx >= interior.center.dx ? 1 : 0) |
                (center.dy >= interior.center.dy ? 2 : 0),
          );
        }
      }
      if (!retainedInterior && quadrants.length == 4) {
        proposals.addAll([left, right]);
      }
    }
    return proposals;
  } on GeometryWorkBudgetExceeded {
    // This is the final optional pass: discard its entire batch and preserve
    // the completed erase, without extending the shared work allowance.
    return {};
  }
}

/// Compare hook excursions to the stem of the actual polyline, independent
/// of whether its long segments contain intermediate input events.
int _polylineBracketFacing(
  List<Offset> points,
  Rect bounds,
  GeometryWorkBudget budget,
) {
  if (bounds.width <= 0 ||
      bounds.height <= 0 ||
      points.length < 2 ||
      (points.first.dy - points.last.dy).abs() < .80 * bounds.height) {
    return 0;
  }
  budget.take(12 * points.length);
  final upper = bounds.top + .33 * bounds.height;
  final lower = bounds.top + .67 * bounds.height;
  final tolerance = 1e-7 * math.max(1, bounds.longestSide);
  double? stemX(double y) {
    var minimum = double.infinity, maximum = double.negativeInfinity;
    void include(double x) {
      minimum = math.min(minimum, x);
      maximum = math.max(maximum, x);
    }

    for (var i = 1; i < points.length; i++) {
      final a = points[i - 1], b = points[i];
      if (y < math.min(a.dy, b.dy) || y > math.max(a.dy, b.dy)) continue;
      if (a.dy == b.dy) {
        include(a.dx);
        include(b.dx);
      } else {
        final t = (y - a.dy) / (b.dy - a.dy);
        include(a.dx + (b.dx - a.dx) * t);
      }
    }
    // Multiple distinct crossings do not establish a unique central stem.
    if (!minimum.isFinite || maximum - minimum > tolerance) return null;
    return (minimum + maximum) / 2;
  }

  final first = stemX(upper), second = stemX(lower);
  if (first == null || second == null) return 0;
  final slope = (second - first) / (lower - upper);
  final hook = .14 * bounds.width;
  var topIn = 0.0, topOut = 0.0, bottomIn = 0.0, bottomOut = 0.0;
  final topLimit = bounds.top + .17 * bounds.height;
  final bottomLimit = bounds.bottom - .17 * bounds.height;
  void include(Offset p) {
    final gap = p.dx - (first + slope * (p.dy - upper));
    if (p.dy <= topLimit) {
      topIn = math.max(topIn, gap);
      topOut = math.max(topOut, -gap);
    }
    if (p.dy >= bottomLimit) {
      bottomIn = math.max(bottomIn, gap);
      bottomOut = math.max(bottomOut, -gap);
    }
  }

  for (final p in points) {
    include(p);
  }
  for (var i = 1; i < points.length; i++) {
    final a = points[i - 1], b = points[i];
    if (a.dy == b.dy) continue;
    for (final y in [topLimit, bottomLimit]) {
      if (y < math.min(a.dy, b.dy) || y > math.max(a.dy, b.dy)) continue;
      final t = (y - a.dy) / (b.dy - a.dy);
      include(Offset(a.dx + (b.dx - a.dx) * t, y));
    }
  }
  int facing(double positive, double negative) {
    if (positive >= hook && positive > 1.5 * negative) return 1;
    if (negative >= hook && negative > 1.5 * positive) return -1;
    return 0;
  }

  final top = facing(topIn, topOut), bottom = facing(bottomIn, bottomOut);
  return top == bottom ? top : 0;
}
