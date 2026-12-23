import 'dart:math' as math;
import 'dart:ui';

import 'package:lightweight_notes/core/geometry.dart';

import 'member_context.dart';
import 'member_geometry.dart';

// Recall completes an already owned glyph, not an entire intersected row.
// Distances scale with the local handwriting, never with gesture/page size.
const _boundaryReach = .5;
const _anchorReach = .25;
const _ownedBodyRatio = .7;

double _gap(Rect a, Rect b) => math.sqrt(
  math.pow(
        math.max(0, math.max(a.left, b.left) - math.min(a.right, b.right)),
        2,
      ) +
      math.pow(
        math.max(0, math.max(a.top, b.top) - math.min(a.bottom, b.bottom)),
        2,
      ),
);

Rect _bounds(List<Offset> points) {
  var box = Rect.fromPoints(points.first, points.first);
  for (final p in points.skip(1)) {
    box = box.expandToInclude(Rect.fromPoints(p, p));
  }
  return box;
}

double _hullDistance(Offset point, List<Offset> hull) {
  var positive = false, negative = false, distance = double.infinity;
  for (var i = 0; i < hull.length; i++) {
    final a = hull[i], b = hull[(i + 1) % hull.length];
    final edge = b - a, delta = point - a;
    final cross = edge.dx * delta.dy - edge.dy * delta.dx;
    positive = positive || cross > 0;
    negative = negative || cross < 0;
    final t = edge.distanceSquared == 0
        ? 0.0
        : ((delta.dx * edge.dx + delta.dy * edge.dy) / edge.distanceSquared)
              .clamp(0.0, 1.0);
    distance = math.min(distance, (delta - edge * t).distance);
  }
  return positive && negative ? distance : 0;
}

/// Retrieve missed members from intrinsic blocks without recursively growing
/// ownership. Every decision uses the original accepted set, so ordering and
/// newly recalled neighbors cannot propagate deletion along a text row.
Set<String> recallOwnedMembers(
  MemberContext context,
  ContentPartition partition,
  Set<String> owned,
  List<Offset> hull,
  GeometryWorkBudget budget, {
  Set<String> mostlyCovered = const {},
}) {
  final region = _bounds(hull);
  final proposals = <String>{};
  final boxes = <String, Rect>{};
  Rect bounds(String id) => boxes.putIfAbsent(id, () {
    final points = context.geometry[id]!;
    budget.take(points.length);
    return _bounds(points);
  });
  for (final block in partition.blocks) {
    budget.take(block.members.length + block.bodies.length);
    final anchors = block.bodies.where(owned.contains).toList();
    if (anchors.isEmpty ||
        anchors.length < block.bodies.length * _ownedBodyRatio) {
      continue;
    }
    final anchorBounds = anchors
        .map(bounds)
        .reduce((a, b) => a.expandToInclude(b));
    for (final id in block.members) {
      if (owned.contains(id)) continue;
      final scale = partition.localScales[id]!;
      if (!scale.isFinite || scale <= 0) continue;
      final box = bounds(id);
      // Both limits are needed: the gesture limits intent, the owned bodies
      // limit which glyph may be completed outside the literal gesture hull.
      bool enclosed(Rect outer) =>
          outer.left <= box.left &&
          outer.top <= box.top &&
          outer.right >= box.right &&
          outer.bottom >= box.bottom;
      if (!enclosed(region.inflate(_boundaryReach * scale)) ||
          !enclosed(anchorBounds.inflate(_anchorReach * scale))) {
        continue;
      }
      final points = context.geometry[id]!;
      budget.take(points.length * hull.length);
      if (points.any((p) => _hullDistance(p, hull) > _boundaryReach * scale)) {
        continue;
      }
      budget.take(2 * block.bodies.length);
      var nearestOwned = double.infinity, nearestOther = double.infinity;
      for (final body in block.bodies) {
        if (body == id) continue;
        final distance = _gap(box, bounds(body));
        if (owned.contains(body)) {
          nearestOwned = math.min(nearestOwned, distance);
        } else {
          nearestOther = math.min(nearestOther, distance);
        }
      }
      if (nearestOwned > _anchorReach * scale ||
          nearestOther <= nearestOwned + 1e-9 * scale) {
        continue;
      }
      // A body outside the anchored glyph needs more than proximity to a
      // neighboring character. Marks may attach to one unambiguous body.
      if (partition.roles[id] == 'body' &&
          !anchors.any((a) => bounds(a).overlaps(box))) {
        continue;
      }
      proposals.add(id);
    }
  }
  if (mostlyCovered.isEmpty) return proposals;
  // Publish the contact extension only if every bounded check completes.
  try {
    proposals.addAll(
      _contactTailRecall(
        context,
        partition,
        owned,
        mostlyCovered,
        hull,
        region,
        bounds,
        budget,
      ),
    );
  } on GeometryWorkBudgetExceeded {
    // Its partial results must not affect stock block recall.
  }
  return proposals;
}

Set<String> _contactTailRecall(
  MemberContext context,
  ContentPartition partition,
  Set<String> owned,
  Set<String> mostlyCovered,
  List<Offset> hull,
  Rect region,
  Rect Function(String) bounds,
  GeometryWorkBudget budget,
) {
  const maxJoin = .10;
  const ownershipMargin = .04;
  final proposals = <String>{};
  for (final block in partition.blocks) {
    budget.take(block.members.length + block.bodies.length);
    if (!block.bodies.any(owned.contains)) continue;
    for (final id in block.members) {
      if (owned.contains(id) || !mostlyCovered.contains(id)) continue;
      final scale = partition.localScales[id]!;
      if (!scale.isFinite || scale <= 0) continue;
      final box = bounds(id);
      final expanded = region.inflate(_boundaryReach * scale);
      if (expanded.left > box.left ||
          expanded.right < box.right ||
          expanded.top > box.top ||
          expanded.bottom < box.bottom) {
        continue;
      }
      final points = context.geometry[id]!;
      budget.take(points.length * hull.length);
      var touchesHull = false, staysNear = true;
      for (final point in points) {
        final distance = _hullDistance(point, hull);
        if (distance > _boundaryReach * scale) {
          staysNear = false;
          break;
        }
        touchesHull |= distance <= 1e-9 * scale;
      }
      if (!touchesHull || !staysNear) continue;
      var ownedGap = double.infinity, keptGap = double.infinity;
      for (final body in block.bodies) {
        if (body == id) continue;
        budget.take(1);
        if (_gap(box, bounds(body)) > (maxJoin + ownershipMargin) * scale) {
          continue;
        }
        final gap = memberCenterlineGap(
          points,
          context.geometry[body]!,
          budget,
        );
        if (owned.contains(body)) {
          ownedGap = math.min(ownedGap, gap);
        } else {
          keptGap = math.min(keptGap, gap);
        }
      }
      if (ownedGap <= maxJoin * scale &&
          keptGap > ownedGap + ownershipMargin * scale) {
        proposals.add(id);
      }
    }
  }
  return proposals;
}

/// A detached dot inherits a directly owned stem only when the nearby surviving
/// ink cannot explain the dot as well. No inferred dot becomes an anchor.
Set<String> recallDetachedStemDots(
  MemberContext context,
  SpatialIndex search,
  Set<String> owned,
  List<Offset> hull,
  GeometryWorkBudget budget,
) {
  final cachedBounds = <String, Rect>{};
  Rect box(String id) => cachedBounds.putIfAbsent(id, () {
    final points = context.geometry[id]!;
    budget.take(points.length);
    return _bounds(points);
  });
  final proposals = <String>{};
  for (final id in owned) {
    final stem = context.geometry[id]!;
    final bounds = box(id);
    final height = bounds.height;
    if (height <= 0 ||
        bounds.width > .40 * height ||
        (stem.first.dy - stem.last.dy).abs() < .60 * height) {
      continue;
    }
    final tip = stem.first.dy < stem.last.dy ? stem.first : stem.last;
    final sideReach = .22 * height;
    final query = Rect.fromLTRB(
      tip.dx - sideReach,
      bounds.top - .90 * height,
      tip.dx + sideReach,
      bounds.top,
    );
    String? candidate;
    var ambiguous = false;
    for (final dotId in search.query(query)) {
      budget.take(1);
      if (owned.contains(dotId) || !context.geometry.containsKey(dotId)) {
        continue;
      }
      final dot = box(dotId);
      if (dot.longestSide > .30 * height ||
          !query.contains(dot.center) ||
          dot.bottom >= bounds.top - .08 * height) {
        continue;
      }
      final points = context.geometry[dotId]!;
      budget.take(points.length * (1 + hull.length));
      var length = 0.0;
      for (var i = 1; i < points.length; i++) {
        length += (points[i] - points[i - 1]).distance;
      }
      if (length > .40 * height ||
          points.any((p) => _hullDistance(p, hull) > .65 * height)) {
        continue;
      }
      if (candidate != null) {
        ambiguous = true;
        break;
      }
      candidate = dotId;
    }
    if (ambiguous || candidate == null) continue;
    final dot = box(candidate);
    final points = context.geometry[candidate]!;
    final threshold = memberCenterlineGap(points, stem, budget) + .10 * height;
    var competingInk = false;
    for (final other in search.query(dot.inflate(threshold))) {
      budget.take(1);
      if (other == candidate ||
          owned.contains(other) ||
          !context.geometry.containsKey(other) ||
          _gap(dot, box(other)) > threshold) {
        continue;
      }
      if (memberCenterlineGap(points, context.geometry[other]!, budget) <=
          threshold) {
        competingInk = true;
        break;
      }
    }
    if (!competingInk) proposals.add(candidate);
  }
  return proposals;
}

/// A broad, narrow row sweep can miss a compact upper-right accent. It
/// needs a local, directly owned body and must remain near the swept row.
Set<String> recallUpperRowMembers(
  MemberContext context,
  SpatialIndex search,
  Set<String> owned,
  Set<String> removed,
  List<Offset> hull,
  Rect sweep,
  GeometryWorkBudget budget, {
  Set<String> signedExponentMarkers = const {},
}) {
  if (owned.length < 3 || sweep.width < 4.5 * sweep.height) return {};
  final boxes = <String, Rect>{};
  Rect box(String id) => boxes.putIfAbsent(id, () {
    final points = context.geometry[id]!;
    budget.take(points.length);
    return _bounds(points);
  });
  final proposals = <String>{};
  for (final id in owned) {
    final b = box(id);
    final height = b.height;
    if (height <= 0 ||
        b.width < .40 * height ||
        b.width > 1.75 * height ||
        sweep.width < 4 * height) {
      continue;
    }
    final query = Rect.fromLTRB(
      b.center.dx + .20 * b.width,
      b.top - .70 * height,
      b.right + .65 * height,
      b.top + .30 * height,
    );
    for (final member in search.query(query)) {
      budget.take(1);
      if (removed.contains(member) || !context.geometry.containsKey(member)) {
        continue;
      }
      final m = box(member);
      if (!query.contains(m.center) ||
          m.bottom > b.top + .45 * height ||
          m.height > .85 * height ||
          m.width > .85 * height ||
          m.left < sweep.left ||
          m.right > sweep.right) {
        continue;
      }
      final points = context.geometry[member]!;
      budget.take(points.length * hull.length);
      if (points.any((p) => _hullDistance(p, hull) > .90 * height)) continue;
      final distance = memberCenterlineGap(
        points,
        context.geometry[id]!,
        budget,
      );
      if (distance > .72 * height) continue;
      var ownershipDistance = distance;
      if (signedExponentMarkers.isNotEmpty &&
          m.height >= .38 * height &&
          m.width <= .40 * m.height) {
        // An owned minus sign aligned with the digit is a more local owner
        // than the base. A nearby independent upper row still competes.
        final leftOfDigit = Rect.fromLTRB(
          m.left - .75 * height,
          m.center.dy - .25 * m.height,
          m.left + .12 * height,
          m.center.dy + .25 * m.height,
        );
        for (final sign in search.query(leftOfDigit)) {
          budget.take(1);
          if (!signedExponentMarkers.contains(sign)) continue;
          final s = box(sign);
          if (!leftOfDigit.contains(s.center) ||
              s.left < b.right - .15 * height ||
              s.right > m.left + .12 * height ||
              m.left - s.right > .25 * height ||
              s.width < .24 * height ||
              s.width > .65 * height ||
              s.height > .12 * height) {
            continue;
          }
          final signDistance = memberCenterlineGap(
            points,
            context.geometry[sign]!,
            budget,
          );
          if (signDistance <= .11 * height) {
            ownershipDistance = math.min(ownershipDistance, signDistance);
          }
        }
      }
      final margin = ownershipDistance + .12 * height;
      var competingInk = false;
      for (final other in search.query(m.inflate(margin))) {
        budget.take(1);
        if (other == member ||
            owned.contains(other) ||
            !context.geometry.containsKey(other)) {
          continue;
        }
        final o = box(other);
        // Other small strokes in the same attachment slot can form one
        // superscript. A smaller body higher on the page still competes.
        if (o.height < .50 * height ||
            (o.height < .80 * height && query.contains(o.center)) ||
            _gap(m, o) > margin) {
          continue;
        }
        if (memberCenterlineGap(points, context.geometry[other]!, budget) <=
            margin) {
          competingInk = true;
          break;
        }
      }
      if (!competingInk) proposals.add(member);
    }
  }
  return proposals;
}

/// Complete an isolated triangular three-mark symbol from its two directly
/// owned base marks. A third mark within another symbol's ink stays untouched.
Set<String> recallThreeMarkSymbols(
  MemberContext context,
  ContentPartition partition,
  SpatialIndex search,
  Set<String> owned,
  List<Offset> hull,
  GeometryWorkBudget budget,
) {
  final baseMarks = {
    for (final id in owned)
      if (partition.roles[id] == 'mark' && partition.localScales[id]! > 0) id,
  };
  final symbols = isolatedThreeMarkSymbols(
    context,
    partition,
    search,
    baseMarks,
    budget,
    excludedApexes: owned,
    accept: (symbol, _, separation) {
      final points = context.geometry[symbol.apex]!;
      budget.take(points.length * hull.length);
      return points.every(
        (point) => _hullDistance(point, hull) <= .65 * separation,
      );
    },
  );
  return {for (final symbol in symbols) symbol.apex};
}

typedef ThreeMarkSymbol = ({String left, String right, String apex});

/// Geometric grouping only. The caller supplies the evidence that a symbol is
/// part of this gesture before its members can influence any erase decision.
List<ThreeMarkSymbol> isolatedThreeMarkSymbols(
  MemberContext context,
  ContentPartition partition,
  SpatialIndex search,
  Set<String> baseMarks,
  GeometryWorkBudget budget, {
  required bool Function(ThreeMarkSymbol, Rect, double) accept,
  Set<String> excludedApexes = const {},
  double maxBaseSkew = .20,
  double maxSeparationInPageUnits = double.infinity,
}) {
  if (baseMarks.length < 2) return [];
  final bounds = <String, Rect>{};
  Rect boundsFor(String id) => bounds.putIfAbsent(id, () {
    final points = context.geometry[id]!;
    budget.take(points.length);
    return _bounds(points);
  });

  bool isCompactMark(String id, double separation) {
    if (boundsFor(id).longestSide > .52 * separation) return false;
    final points = context.geometry[id]!;
    budget.take(points.length);
    var length = 0.0;
    for (var i = 1; i < points.length; i++) {
      length += (points[i] - points[i - 1]).distance;
    }
    return length <= .62 * separation;
  }

  final triangles = <ThreeMarkSymbol>[];
  final usage = <String, int>{};
  for (final leftId in baseMarks) {
    final left = boundsFor(leftId);
    final leftCenter = left.center;
    final maxSeparation = math.min(
      1.10 * partition.localScales[leftId]!,
      maxSeparationInPageUnits,
    );
    final baseSearch = Rect.fromLTRB(
      leftCenter.dx,
      leftCenter.dy - maxBaseSkew * maxSeparation,
      leftCenter.dx + maxSeparation,
      leftCenter.dy + maxBaseSkew * maxSeparation,
    );
    for (final rightId in search.query(baseSearch)) {
      budget.take(1);
      if (!baseMarks.contains(rightId) || rightId == leftId) continue;
      final right = boundsFor(rightId);
      final rightCenter = right.center;
      final separation = rightCenter.dx - leftCenter.dx;
      if (separation <= 0 ||
          separation > maxSeparation ||
          separation > 1.10 * partition.localScales[rightId]! ||
          (leftCenter.dy - rightCenter.dy).abs() > maxBaseSkew * separation ||
          !isCompactMark(leftId, separation) ||
          !isCompactMark(rightId, separation)) {
        continue;
      }
      final baseY = (leftCenter.dy + rightCenter.dy) / 2;
      final apexSearch = Rect.fromLTRB(
        leftCenter.dx + .20 * separation,
        baseY - 1.12 * separation,
        rightCenter.dx - .20 * separation,
        baseY + 1.12 * separation,
      );
      for (final apexId in search.query(apexSearch)) {
        budget.take(1);
        if (excludedApexes.contains(apexId) ||
            !context.geometry.containsKey(apexId)) {
          continue;
        }
        final apex = boundsFor(apexId);
        if (!apexSearch.contains(apex.center) ||
            (apex.center.dy - baseY).abs() < .40 * separation ||
            !isCompactMark(apexId, separation)) {
          continue;
        }
        final footprint = left
            .expandToInclude(right)
            .expandToInclude(apex)
            .inflate(.12 * separation);
        final symbol = (left: leftId, right: rightId, apex: apexId);
        if (!accept(symbol, footprint, separation)) continue;
        var isolated = true;
        for (final otherId in search.query(footprint)) {
          budget.take(1);
          if (otherId != leftId &&
              otherId != rightId &&
              otherId != apexId &&
              context.geometry.containsKey(otherId) &&
              footprint.overlaps(boundsFor(otherId).inflate(1e-8))) {
            isolated = false;
            break;
          }
        }
        if (!isolated) continue;
        triangles.add(symbol);
        for (final id in [leftId, rightId, apexId]) {
          usage.update(id, (count) => count + 1, ifAbsent: () => 1);
        }
      }
    }
  }
  return [
    for (final symbol in triangles)
      if (usage[symbol.left] == 1 &&
          usage[symbol.right] == 1 &&
          usage[symbol.apex] == 1)
        symbol,
  ];
}
