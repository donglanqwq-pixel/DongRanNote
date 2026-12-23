part of '../scribble_eraser.dart';

({double bounded, double open, int runs, bool ownedEndpoint})
_boundedOutsideArcs(
  List<Offset> points,
  List<Offset> hull,
  GeometryWorkBudget budget,
) {
  budget.take((points.length + 1) * hull.length + 5 * points.length);
  final spans = <(double, double)>[];
  void add(double lo, double hi) {
    if (hi - lo <= 1e-8) return;
    if (spans.isNotEmpty && lo <= spans.last.$2 + 1e-7) {
      spans[spans.length - 1] = (spans.last.$1, hi);
    } else {
      spans.add((lo, hi));
    }
  }

  var total = 0.0;
  for (var i = 1; i < points.length; i++) {
    final a = points[i - 1], b = points[i], length = (b - a).distance;
    if (length == 0) continue;
    final cut = _inside(a, b, hull);
    if (cut == null) {
      add(total, total + length);
    } else {
      add(total, total + length * cut.$1);
      add(total + length * cut.$2, total + length);
    }
    total += length;
  }
  var bounded = 0.0, open = 0.0;
  for (final span in spans) {
    final length = span.$2 - span.$1;
    if (span.$1 > 1e-7 && span.$2 < total - 1e-7) {
      bounded += length;
    } else {
      open += length;
    }
  }
  return (
    bounded: bounded,
    open: open,
    runs: spans.length,
    ownedEndpoint:
        _inside(points.first, points.first, hull) != null ||
        _inside(points.last, points.last, hull) != null,
  );
}

Set<String> _completeBoundedBodyReturns(
  List<_InkRegion> entries,
  Set<String> clipped,
  Set<String> removed,
  Set<String> reserved,
  List<Offset> hull,
  Map<String, NoteObject> eligible,
  GeometryWorkBudget budget,
) {
  final candidates = <String, double>{};
  for (final entry in entries) {
    final id = entry.object.id;
    if (!clipped.contains(id) ||
        removed.contains(id) ||
        reserved.contains(id)) {
      continue;
    }
    budget.take(entry.display.length);
    final points = [
      for (final sample in entry.display)
        objectToPage(entry.object, sample.point.offset),
    ];
    final stats = _boundedOutsideArcs(points, hull, budget);
    if (stats.bounded <= 0) continue;
    // Two unowned endpoints still describe an open continuation unless the
    // original stroke already met the established coverage requirement.
    if (entry.covered < _minimumBodyTailCoverage * entry.length &&
        !stats.ownedEndpoint) {
      continue;
    }
    final remainingLength = entry.length - stats.bounded;
    if (remainingLength <= 1e-8 ||
        entry.covered < _minimumBodyTailCoverage * remainingLength) {
      continue;
    }
    candidates[id] = stats.open;
  }
  if (candidates.isEmpty) return {};
  budget.take(eligible.length);
  final context = prepareMemberContext(
    eligible.values.toList(),
    region: boundsOfPoints(hull),
    requiredIds: candidates.keys.toSet(),
  );
  if (context == null) return {};
  final bodies = intrinsicBodyGeometry(
    context.geometry,
    candidates.keys.toSet(),
    budget,
  );
  final proposals = <String>{};
  for (final candidate in candidates.entries) {
    final body = bodies[candidate.key];
    if (body == null) continue;
    final (:scale, :center) = body;
    if (!scale.isFinite || scale <= 0 || candidate.value > .45 * scale) {
      continue;
    }
    final points = context.geometry[candidate.key]!;
    budget.take((points.length + 1) * hull.length);
    if (_inside(center, center, hull) == null ||
        points.any((p) => _inside(p, p, hull, inset: -.25 * scale) == null)) {
      continue;
    }
    proposals.add(candidate.key);
  }
  return proposals;
}
