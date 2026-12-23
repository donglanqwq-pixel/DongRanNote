import 'scribble_range/member_geometry.dart';
import 'scribble_range/member_context.dart';
import 'scribble_range/nib_contact.dart';
import 'scribble_range/range_predictor.dart';
import 'scribble_range/range_recall.dart';

import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'package:lightweight_notes/core/geometry.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/scribble.dart';

part 'scribble_range/block_structure.dart';
part 'scribble_range/block_sweep.dart';
part 'scribble_range/pass_envelope.dart';
part 'scribble_range/bounded_return.dart';

// Shared estimate across all body-ownership proposals in one region. Includes
// point processing, neighborhood/merge scans, sorting and mark distances.
const bodyOwnershipMaxWork = 8000000;
MemberContext? _ownershipContext;
ContentPartition? _ownershipPartition;
ContentPartition _prepareOwnership(
  MemberContext context,
  GeometryWorkBudget budget,
) {
  if (!identical(context, _ownershipContext)) {
    final partition = partitionContent(context.geometry, budget: budget);
    _ownershipContext = context;
    _ownershipPartition = partition;
  }
  return _ownershipPartition!;
}

const _minimumCompletionCoverage = .7;
const _minimumBodyTailCoverage = .8;

/// The recognized scribble owns its filled hull, without an eraser-radius halo.
/// Visible ink contours define connected components. A small boundary overlap
/// does not amputate a neighboring component; long cursive strokes can still be
/// clipped inside the owned region. This is geometric ownership, not OCR.
InkEraseResult eraseScribbleInk(
  List<NoteObject> objects,
  List<Offset> scribble, {
  SpatialIndex? index,
}) => _eraseRegion(
  objects,
  scribble,
  index: index,
  continuous: true,
  allowLearned: true,
);

/// Only passes of the same pointer action that touch a shared page edge and
/// overlap the preceding band contribute to one region. Never count the gaps
/// between actual samples as direct contact.
Iterable<(List<Offset>, bool)> _sweepRegions(
  List<List<Offset>> paths,
  Size page,
) sync* {
  List<Offset>? samples;
  Rect? previous;
  var commonEdge = 0, count = 0;
  for (final path in paths.where((p) => p.isNotEmpty)) {
    final box = boundsOfPoints(path);
    const epsilon = 1e-6;
    final edges =
        (box.left.abs() <= epsilon ? 1 : 0) |
        ((box.right - page.width).abs() <= epsilon ? 2 : 0) |
        (box.top.abs() <= epsilon ? 4 : 0) |
        ((box.bottom - page.height).abs() <= epsilon ? 8 : 0);
    final shared = commonEdge & edges;
    if (samples != null &&
        shared != 0 &&
        previous != null &&
        previous.overlaps(box)) {
      if (count == 1) samples = List.of(samples);
      samples.addAll(path);
      count++;
      commonEdge = shared;
    } else {
      if (samples != null) yield (samples, count == 1);
      samples = path;
      count = 1;
      commonEdge = edges;
    }
    previous = box;
  }
  if (samples != null) yield (samples, count == 1);
}

InkEraseResult erasePageScribbleInk(
  List<NoteObject> original,
  List<List<Offset>> paths,
  Size page, {
  SpatialIndex? index,
}) {
  var objects = original, touched = 0, examined = 0;
  for (final (points, continuous) in _sweepRegions(paths, page)) {
    final result = _eraseRegion(
      objects,
      points,
      index: index,
      continuous: continuous,
      allowLearned: paths.length == 1,
    );
    examined += result.candidateCount;
    if (result.aborted) {
      return InkEraseResult(
        original,
        changed: false,
        affectedStrokes: 0,
        candidateCount: examined,
        aborted: true,
      );
    }
    if (result.changed) {
      objects = result.objects;
      touched += result.affectedStrokes;
      index = null;
    }
  }
  return InkEraseResult(
    objects,
    changed: touched > 0,
    affectedStrokes: touched,
    candidateCount: examined,
  );
}

InkEraseResult _eraseRegion(
  List<NoteObject> objects,
  List<Offset> scribble, {
  SpatialIndex? index,
  required bool continuous,
  required bool allowLearned,
}) {
  InkEraseResult unchanged([int candidates = 0]) => InkEraseResult(
    objects,
    changed: false,
    affectedStrokes: 0,
    candidateCount: candidates,
  );
  InkEraseResult aborted(int candidates) => InkEraseResult(
    objects,
    changed: false,
    affectedStrokes: 0,
    candidateCount: candidates,
    aborted: true,
  );
  if (scribble.length < 3 ||
      scribble.any((p) => !p.dx.isFinite || !p.dy.isFinite)) {
    return unchanged();
  }
  final hull = _hull(scribble);
  if (hull.length < 3) return unchanged();
  final region = boundsOfPoints(hull);
  var area = 0.0;
  for (var i = 0; i < hull.length; i++) {
    area += cross(hull[i], hull[(i + 1) % hull.length]);
  }
  if (!area.isFinite || area.abs() < 4 || region.shortestSide < 1) {
    return unchanged();
  }
  final eligible = {
    for (final object in objects)
      if (object.type == ObjectType.ink &&
          !object.locked &&
          object.points.isNotEmpty &&
          object.opacity > 0 &&
          (object.color >> 24) != 0)
        object.id: object,
  };
  final search = index ?? (SpatialIndex()..rebuild(eligible.values.toList()));
  final seeds = [
    for (final id in search.query(region.inflate(.001)))
      if (eligible[id] case final object?)
        if (objectBounds(object).overlaps(region)) object,
  ];
  if (seeds.isEmpty) return unchanged();
  final largeSweep = continuous
      ? _classifyLargeSweep(scribble, region, area.abs() / 2, seeds)
      : null;
  if (largeSweep != null) {
    // Large sweeps act on intrinsic blocks before any nib-contact graph is
    // built. A member outside those blocks is never clipped by this branch.
    final needsMatrixProof = largeSweep.kind == _LargeSweepKind.matrixEquation;
    final context = prepareMemberContext(
      eligible.values.toList(),
      region: region,
    );
    if (context == null && !needsMatrixProof) return aborted(seeds.length);
    final budget = GeometryWorkBudget(limit: bodyOwnershipMaxWork);
    try {
      if (context != null) {
        final partition = _prepareOwnership(context, budget);
        final selected = needsMatrixProof
            ? _selectMatrixEquation(
                context,
                partition,
                search,
                hull,
                region,
                largeSweep.glyphScale,
                budget,
              )
            : _selectLargeSweepBlocks(
                context,
                partition,
                scribble,
                hull,
                region,
                search,
                largeSweep.glyphScale,
                largeSweep.kind == _LargeSweepKind.row,
                budget,
                objects,
              );
        if (selected != null) {
          if (selected.isEmpty) return unchanged(seeds.length);
          return InkEraseResult(
            objects.where((object) => !selected.contains(object.id)).toList(),
            changed: true,
            affectedStrokes: selected.length,
            candidateCount: seeds.length,
          );
        }
      }
    } on GeometryWorkBudgetExceeded {
      if (!needsMatrixProof) return aborted(seeds.length);
    }
  }
  // A pathological import must not turn an experimental gesture into an
  // unbounded UI-thread job. Failure leaves both content and history intact.
  // Include connected ink outside the hull before deciding which glyph owns a
  // boundary stroke. A seed-only graph can amputate a neighboring character.
  final examined = <String, _InkRegion>{};
  var pointCount = 0;
  _InkRegion? inspect(NoteObject object) {
    if (examined[object.id] case final cached?) return cached;
    pointCount += object.points.length;
    if (pointCount > 250000 || examined.length >= 2048) return null;
    return examined[object.id] = _InkRegion(object, hull);
  }

  final entries = <_InkRegion>[];
  for (final object in seeds) {
    final entry = inspect(object);
    if (entry == null) return aborted(examined.length);
    entries.add(entry);
  }
  final parents = List<int>.generate(entries.length, (i) => i);
  int root(int i) {
    while (parents[i] != i) {
      parents[i] = parents[parents[i]];
      i = parents[i];
    }
    return i;
  }

  final positions = {
    for (var i = 0; i < entries.length; i++) entries[i].object.id: i,
  };
  var comparisons = 0;
  final intersectionBudget = _InkIntersectionBudget();
  for (var i = 0; i < entries.length; i++) {
    for (final id in search.query(entries[i].bounds)) {
      final object = eligible[id];
      if (object == null) continue;
      var j = positions[id];
      if (j != null && (j <= i || root(i) == root(j))) continue;
      if (!entries[i].bounds.overlaps(objectBounds(object))) continue;
      if (++comparisons > 20000) return aborted(entries.length);
      final other = inspect(object);
      if (other == null) return aborted(examined.length);
      // Bounding boxes are only a broad phase. A group ID or overlapping empty
      // rectangle cannot connect two otherwise separate characters.
      final connected = _intersects(entries[i], other, intersectionBudget);
      if (connected == null) return aborted(examined.length);
      if (!connected) continue;
      if (j == null) {
        j = entries.length;
        positions[id] = j;
        entries.add(other);
        parents.add(j);
      }
      parents[root(j)] = root(i);
    }
  }
  final removed = <String>{};
  final pendingClippedCompletion = <String>{};
  final clipped = <String>{};
  final directlyClipped = <String>{};
  final enclosed = <String>{};
  final enclosureBudget = _DirectContactBudget();
  final protrusionBudget = _DirectContactBudget();
  final clipBoundaryBudget = _DirectContactBudget();
  final traceBudget = _DirectContactBudget();
  final components = <int, List<_InkRegion>>{};
  for (var i = 0; i < entries.length; i++) {
    (components[root(i)] ??= []).add(entries[i]);
  }
  for (final component in components.values) {
    final total = component.fold<double>(0, (n, e) => n + e.length);
    final covered = component.fold<double>(0, (n, e) => n + e.covered);
    if (covered <= 1e-7) continue;
    if (covered >= total - 1e-6) {
      removed.addAll(component.map((e) => e.object.id));
      continue;
    }
    final center =
        component.fold<Offset>(
          Offset.zero,
          (sum, e) => sum + e.weightedCenter,
        ) /
        total;
    final bounds = component
        .map((e) => e.bounds)
        .reduce((a, b) => a.expandToInclude(b));
    final nib = component.map((e) => e.nibWidth).reduce(math.max);
    final spill = math.max(
      math.max(region.left - bounds.left, bounds.right - region.right),
      math.max(region.top - bounds.top, bounds.bottom - region.bottom),
    );
    final allowance = (nib * 1.5).clamp(1.5, 5.0);
    final hasInteriorOwnership =
        covered / total >= .35 && pointInPolygon(center, hull);
    final owned = hasInteriorOwnership && spill <= allowance;
    if (owned) {
      // A curve can wrap around the hull edge with both its centroid and its
      // rectangular bounds inside the ownership tests, yet most ink outside.
      if (component.length == 1 && covered < total / 2) {
        final e = component.single;
        if (!protrusionBudget.take(e.display.length * hull.length)) {
          return aborted(entries.length);
        }
        if (e.display.any((s) {
          final p = objectToPage(e.object, s.point.offset);
          return _inside(p, p, hull, inset: -allowance) == null;
        })) {
          continue;
        }
      }
      removed.addAll(component.map((e) => e.object.id));
    } else if (hasInteriorOwnership ||
        bounds.width > region.width * 2.5 ||
        bounds.height > region.height * 2.5) {
      // A centered component with existing ownership coverage may spill outside
      // the region. Clip only the interior rather than expand whole deletion.
      // One continuous word/line is not one deletable character. Preserve its
      // far ends, and cut only the part actually inside the filled region.
      for (final e in component) {
        if (e.covered <= 1e-7) continue;
        // Component ownership must not promote a neighbor's tiny edge contact.
        // Its own interior ownership and long-word clipping remain unchanged.
        if (component.length > 1 &&
            hasInteriorOwnership &&
            !(e.covered / e.length >= .35 &&
                pointInPolygon(e.weightedCenter / e.length, hull)) &&
            e.covered < e.nibWidth) {
          final interior = _hasInteriorNibSupport(e, hull, clipBoundaryBudget);
          if (interior == null) return aborted(entries.length);
          if (!interior) continue;
        }
        clipped.add(e.object.id);
      }
    } else {
      // A short connected word can put its overall center outside a small
      // scribble. Direct contact well inside the hull permits local clipping,
      // without deleting its remote letters or a merely touched neighbor.
      for (final e in component) {
        if (e.covered < e.length - 1e-6 || enclosureBudget.exhausted) continue;
        // A dot or compact mark can belong to a larger touching component.
        // Its entire nib must clear every edge, not just its centerline.
        final inset = math.max(.5, e.nibWidth / 2 + .25);
        if (!enclosureBudget.take(hull.length * e.display.length)) continue;
        if (e.display.every((sample) {
          final p = objectToPage(e.object, sample.point.offset);
          return _inside(p, p, hull, inset: inset) != null;
        })) {
          enclosed.add(e.object.id);
        }
      }
      if (continuous) {
        directlyClipped.addAll(
          component
              .where(
                (e) => _directInteriorContact(
                  e,
                  scribble,
                  hull,
                  region,
                  traceBudget,
                ),
              )
              .map((e) => e.object.id),
        );
      }
    }
  }
  // If the extra contact search is too costly, retain the existing ownership
  // result. Discard the whole additional proposal, independent of seed order.
  if (!traceBudget.exhausted) clipped.addAll(directlyClipped);
  if (!enclosureBudget.exhausted) removed.addAll(enclosed);
  final ownershipBudget = GeometryWorkBudget(limit: bodyOwnershipMaxWork);
  final Set<String> protectedMiddle;
  try {
    final proposal = continuous
        ? _narrowPatchProtectedMembers(
            eligible.values,
            scribble,
            region,
            seeds,
            removed,
            ownershipBudget,
          )
        : <String>{};
    if (proposal == null) return aborted(entries.length);
    protectedMiddle = proposal;
  } on GeometryWorkBudgetExceeded {
    return aborted(entries.length);
  }
  // A preserved middle group cannot anchor row or learned completion.
  removed.removeAll(protectedMiddle);
  clipped.removeAll(protectedMiddle);
  // A mostly enclosed individual stroke should not keep a nib-sized tail
  // merely because another touching stroke enlarges its component bounds.
  final completionBudget = _DirectContactBudget();
  final completed = <String>{};
  for (final e in entries) {
    if (!clipped.contains(e.object.id) ||
        e.covered < e.length * _minimumCompletionCoverage) {
      continue;
    }
    final allowance = (e.nibWidth * 1.5).clamp(1.5, 5.0);
    if (!completionBudget.take(e.display.length * hull.length)) break;
    if (e.display.every((sample) {
      final p = objectToPage(e.object, sample.point.offset);
      return _inside(p, p, hull, inset: -allowance) != null;
    })) {
      completed.add(e.object.id);
    }
  }
  if (!completionBudget.exhausted) removed.addAll(completed);
  // Supplementary completion must never bootstrap another extension. Only
  // direct geometric ownership can anchor recall beyond the initial query.
  final recallAnchors = Set<String>.of(removed);
  final diagnosticRows = <Map<String, dynamic>>[];
  final learnedGeometryWork = entries
      .where((e) => !removed.contains(e.object.id))
      .fold<int>(0, (n, e) => n + 2 * e.display.length * hull.length);
  final learnedGeometryAllowed =
      allowLearned &&
      entries.length <= 256 &&
      learnedGeometryWork <= _DirectContactBudget.maxComparisons;
  diagnosticRows.add({
    'stage': 'before_rows',
    'entries': [
      for (final e in entries)
        {
          'id': e.object.id,
          'length': e.length,
          'covered': e.covered,
          'bounds': [
            e.bounds.left,
            e.bounds.top,
            e.bounds.right,
            e.bounds.bottom,
          ],
          'removed': removed.contains(e.object.id),
          'clipped': clipped.contains(e.object.id),
          'turn': learnedGeometryAllowed && !removed.contains(e.object.id)
              ? rangeTurnGeometry([
                  for (final s in e.display)
                    objectToPage(e.object, s.point.offset),
                ], hull)
              : null,
          'vertical_reachable':
              learnedGeometryAllowed &&
              !removed.contains(e.object.id) &&
              e.display.every((s) {
                final p = objectToPage(e.object, s.point.offset);
                final d = Offset(
                  0,
                  e.bounds.height * _rowVerticalCompletionRatio,
                );
                return _inside(p - d, p + d, hull) != null;
              }),
        },
    ],
  });
  final delimiters = _pairedDelimiterDecisions(entries, clipped, recallAnchors);
  final reserved = Set<String>.of(delimiters.reserved)..addAll(protectedMiddle);
  removed.addAll(
    _completeRowBoundaryStrokes(
      entries,
      eligible,
      search,
      inspect,
      removed,
      hull,
      diagnosticRows,
      ownershipBudget,
      reserved,
    ),
  );
  if (learnedGeometryAllowed) {
    final trace = diagnosticRows;
    final candidates = (trace.first['entries'] as List)
        .where(
          (e) =>
              !removed.contains(e['id']) &&
              !reserved.contains(e['id']) &&
              e['vertical_reachable'] == true,
        )
        .toList();
    if (candidates.isNotEmpty || clipped.isNotEmpty) {
      final context = prepareMemberContext(
        eligible.values.toList(),
        region: region,
        requiredIds: {for (final e in entries) e.object.id},
      );
      final features = context?.features(
        {for (final e in candidates) e['id'] as String},
        [scribble],
      );
      if (features != null) {
        for (final e in candidates) {
          e['member_motion'] = features[e['id']];
        }
        removed.addAll(learnedWholeProposals(trace, removed));
        // Preserve the original proposals before considering clipped members
        // that cannot reach the hull by a vertical extension.
        final extra = (trace.first['entries'] as List)
            .where(
              (e) =>
                  !removed.contains(e['id']) &&
                  !reserved.contains(e['id']) &&
                  e['clipped'] == true &&
                  e['vertical_reachable'] != true,
            )
            .toList();
        if (extra.isNotEmpty) {
          final featureIds = {
            for (final e in [...candidates, ...extra]) e['id'] as String,
          };
          final segments = scribble.length - 1;
          final work = featureIds.fold<int>(
            0,
            (n, id) => n + (4 * context!.geometry[id]!.length + 125) * segments,
          );
          if (work <= memberMaxDistanceChecks) {
            final additional = context!.features(
              {for (final e in extra) e['id'] as String},
              [scribble],
            );
            if (additional != null) {
              for (final e in extra) {
                e['member_motion'] = additional[e['id']];
              }
              pendingClippedCompletion.addAll(
                learnedWholeProposals(
                  trace,
                  removed,
                  clippedNonVerticalOnly: true,
                ),
              );
            }
          }
        }
      }
      diagnosticRows.add({
        'stage': 'member_budget',
        'allowed': features != null,
      });
    }
  }
  diagnosticRows.add({
    'stage': 'learned_budget',
    'geometry_work': learnedGeometryWork,
    'allowed': learnedGeometryAllowed,
  });
  final rowCompleted = diagnosticRows.any(
    (row) =>
        row['stage'] == 'row_end' &&
        row['row_failed'] == false &&
        row['row_budget'] == false &&
        row['split_budget'] == false &&
        row['glyph_budget'] == false,
  );
  if (recallAnchors.isNotEmpty && rowCompleted) {
    final context = prepareMemberContext(
      eligible.values.toList(),
      region: region,
      requiredIds: {for (final e in entries) e.object.id},
    );
    if (context != null) {
      try {
        final partition = _prepareOwnership(context, ownershipBudget);
        removed.addAll(
          recallOwnedMembers(
            context,
            partition,
            recallAnchors,
            hull,
            ownershipBudget,
            mostlyCovered: {
              for (final e in entries)
                if (e.length > 0 && e.covered > e.length / 2) e.object.id,
            },
          ),
        );
        removed.addAll(
          _completeCoveredBodyTails(
            entries,
            clipped,
            removed,
            hull,
            context,
            ownershipBudget,
            (id) => partition.roles[id] == 'body'
                ? (
                    scale: partition.localScales[id]!,
                    center: partition.bodyCenters[id]!,
                  )
                : null,
          ),
        );
        if (continuous) {
          removed.addAll(
            recallThreeMarkSymbols(
              context,
              partition,
              search,
              recallAnchors,
              hull,
              GeometryWorkBudget(limit: _DirectContactBudget.maxComparisons),
            ),
          );
        }
      } on GeometryWorkBudgetExceeded {
        // Preserve proposals that completed before the bounded pass stopped.
      }
      if (continuous) {
        try {
          removed.addAll(
            recallDetachedStemDots(
              context,
              search,
              recallAnchors,
              hull,
              GeometryWorkBudget(limit: _DirectContactBudget.maxComparisons),
            ),
          );
        } on GeometryWorkBudgetExceeded {
          // Preserve prior proposals when the independent dot pass exceeds its budget.
        }
        try {
          removed.addAll(
            recallUpperRowMembers(
              context,
              search,
              recallAnchors,
              removed,
              hull,
              region,
              GeometryWorkBudget(limit: _DirectContactBudget.maxComparisons),
            ),
          );
        } on GeometryWorkBudgetExceeded {
          // Keep the ordinary row and dot results.
        }
      }
    }
  }
  if (recallAnchors.isEmpty) {
    final candidates = {
      for (final e in entries)
        if (clipped.contains(e.object.id) &&
            e.covered >= _minimumBodyTailCoverage * e.length)
          e.object.id,
    };
    if (candidates.isNotEmpty) {
      final context = prepareMemberContext(
        eligible.values.toList(),
        region: region,
        requiredIds: {for (final e in entries) e.object.id},
      );
      if (context != null) {
        try {
          // Two small tips can belong to a body enclosed in the gesture.
          // Leave one-sided continuations to the original clipping rules.
          final bodies = intrinsicBodyGeometry(
            context.geometry,
            candidates,
            ownershipBudget,
          );
          removed.addAll(
            _completeCoveredBodyTails(
              entries,
              clipped,
              removed,
              hull,
              context,
              ownershipBudget,
              (id) => bodies[id],
              requireSeparateOutsideRuns: true,
            ),
          );
        } on GeometryWorkBudgetExceeded {
          // Keep the already accepted partial erase.
        }
      }
    }
  }
  if (continuous) {
    removed.addAll(
      _completeColumnMembers(entries, clipped, recallAnchors, hull, region),
    );
  }
  // Range completion cannot promote a reserved delimiter, even through
  // content recall. Directly covered ink was never part of the reservation.
  removed.removeAll(reserved);
  if (continuous) removed.addAll(delimiters.whole);
  if (removed.isEmpty && clipped.isEmpty) return unchanged(entries.length);
  final byId = {for (final e in entries) e.object.id: e};
  // Bound the supplementary cleanup for the whole action, not per object. If
  // too costly, keep every ordinary clipped fragment independent of input order.
  final excursionWork = clipped
      .where((id) => !removed.contains(id))
      .fold<int>(
        0,
        // A segment can emit two outside pieces, each with two endpoints.
        (n, id) => n + 4 * (byId[id]!.display.length - 1) * (hull.length + 1),
      );
  final cleanExcursions = excursionWork <= _DirectContactBudget.maxComparisons;
  // Supplemental whole deletion cannot alter ordinary recall decisions or
  // release cleanup budget for a different clipped stroke.
  removed.addAll(pendingClippedCompletion);
  if (clipped.any((id) => !removed.contains(id))) {
    try {
      removed.addAll(
        _completeBoundedBodyReturns(
          entries,
          clipped,
          removed,
          reserved,
          hull,
          eligible,
          ownershipBudget,
        ),
      );
    } on GeometryWorkBudgetExceeded {
      // Keep all original proposals and their already-fixed cleanup budget.
    }
  }
  // Later completion must not restore a deletion or fragment this group.
  removed.removeAll(protectedMiddle);
  clipped.removeAll(protectedMiddle);
  if (removed.isEmpty && clipped.isEmpty) return unchanged(entries.length);
  final output = <NoteObject>[];
  var affected = 0;
  for (final object in objects) {
    if (removed.contains(object.id)) {
      affected++;
    } else if (clipped.contains(object.id)) {
      final fragments = _outsideFragments(
        byId[object.id]!,
        hull,
        cleanExcursions: cleanExcursions,
      );
      output.addAll(fragments);
      affected++;
    } else {
      output.add(object);
    }
  }
  return InkEraseResult(
    output,
    changed: true,
    affectedStrokes: affected,
    candidateCount: entries.length,
  );
}

const _rowMinimumOverlap = .25;
const _rowMaximumGapInHeights = 1.5;
const _rowMinimumCoverage = .45;
const _rowMaximumHeightRatio = 2.0;
const _rowMemberMinimumCoverage = .3;
const _rowVerticalCompletionRatio = .6;
const _rowShortMarkHeightRatio = .35;

bool _isCenteredCompactGlyph(Rect tall, Rect short) {
  // Capitals and adjacent numerals can differ in height without being separate
  // rows. Only a compact glyph centered in the shorter member may bridge that
  // scale gap; tall brackets, long words and tiny punctuation cannot do so.
  return tall.height > short.height &&
      short.height >= tall.height * _rowShortMarkHeightRatio &&
      tall.width >= tall.height / _rowMaximumHeightRatio &&
      tall.width <= tall.height * _rowMaximumHeightRatio &&
      tall.center.dy >= short.top &&
      tall.center.dy <= short.bottom;
}

/// Infer local horizontal ink rows from geometry, never from annotation IDs.
/// An already-owned member anchors the row. Completion can grow vertically
/// through a clipped glyph, but cannot cross the scribble's horizontal reach.
/// Short punctuation needs accepted members on both sides and stays within
/// their vertical envelope. Budget exhaustion leaves the prior erase intact.
Set<String> _completeRowBoundaryStrokes(
  List<_InkRegion> entries,
  Map<String, NoteObject> eligible,
  SpatialIndex search,
  _InkRegion? Function(NoteObject) inspect,
  Set<String> removed,
  List<Offset> hull,
  List<Map<String, dynamic>> diagnosticRows,
  GeometryWorkBudget ownershipBudget,
  Set<String> reserved,
) {
  if (removed.isEmpty) return {};
  final horizontalReach = boundsOfPoints(hull);
  final rowEntries = List<_InkRegion>.of(entries);
  final rowParents = List<int>.generate(rowEntries.length, (i) => i);
  final rowPositions = {
    for (var i = 0; i < rowEntries.length; i++) rowEntries[i].object.id: i,
  };
  var rowFailed = false, rowChecks = 0;
  int rowRoot(int i) {
    while (rowParents[i] != i) {
      rowParents[i] = rowParents[rowParents[i]];
      i = rowParents[i];
    }
    return i;
  }

  for (var i = 0; i < rowEntries.length && !rowFailed; i++) {
    final a = rowEntries[i].bounds;
    final h = a.height;
    for (final id in search.query(a.inflate(h * _rowMaximumGapInHeights))) {
      if (++rowChecks > _DirectContactBudget.maxComparisons) {
        rowFailed = true;
        break;
      }
      final object = eligible[id];
      if (object == null) continue;
      var j = rowPositions[id];
      if (j != null && (j <= i || rowRoot(i) == rowRoot(j))) continue;
      final b = objectBounds(object), small = math.min(h, b.height);
      final overlap = math.min(a.bottom, b.bottom) - math.max(a.top, b.top);
      final gap = math.max(
        0.0,
        math.max(a.left, b.left) - math.min(a.right, b.right),
      );
      if (small <= 0 ||
          overlap < small * _rowMinimumOverlap ||
          gap > small * _rowMaximumGapInHeights) {
        continue;
      }
      final other = inspect(object);
      if (other == null) {
        rowFailed = true;
        break;
      }
      if (j == null) {
        j = rowEntries.length;
        rowPositions[id] = j;
        rowEntries.add(other);
        rowParents.add(j);
      }
      rowParents[rowRoot(j)] = rowRoot(i);
    }
  }

  final rowProposals = <String>{};
  MemberContext? rowContext;
  var rowContextPrepared = false;
  ContentPartition? partition;
  var partitionPrepared = false;
  String? ownershipFailure;
  bool permitsOwnership(_InkRegion e, List<_InkRegion> group, String source) {
    if (reserved.contains(e.object.id) || rowFailed) return false;
    try {
      ownershipBudget.take(group.length);
      final anchors = {
        for (final a in group)
          if (removed.contains(a.object.id)) a.object.id,
      };
      if (anchors.isEmpty) return true;
      ownershipBudget.take(3 * eligible.length);
      // All row groups query the same completed member set and footprint.
      // Retain the existing logical budget charge for each ownership check.
      if (!rowContextPrepared) {
        rowContext = prepareMemberContext(
          eligible.values.toList(),
          region: horizontalReach,
          requiredIds: {for (final e in rowEntries) e.object.id},
        );
        rowContextPrepared = true;
      }
      final context = rowContext;
      if (context == null) {
        rowFailed = true;
        ownershipFailure = 'context_unavailable';
        return false;
      }
      // A block cannot have ALL body centers outside when this member's own
      // center is inside. Avoid building the full partition in that common case.
      final id = e.object.id;
      if (!context.scales.containsKey(id)) {
        context.scales.addAll(
          intrinsicLocalScales(
            context.geometry,
            requestedIds: {id},
            budget: ownershipBudget,
          ),
        );
      }
      final center = intrinsicBodyCenter(
        context.geometry[id]!,
        context.scales[id]!,
        budget: ownershipBudget,
      );
      ownershipBudget.take(hull.length);
      if (_inside(center, center, hull) != null) return true;
      if (!partitionPrepared) {
        partition = _prepareOwnership(context, ownershipBudget);
        partitionPrepared = true;
      }
      final current = partition!;
      ContentBlock? block;
      for (final candidate in current.blocks) {
        ownershipBudget.take(candidate.members.length);
        if (candidate.members.contains(e.object.id)) {
          block = candidate;
          break;
        }
      }
      if (block != null) {
        ownershipBudget.take(block.members.length + 3 * block.bodies.length);
      }
      if (block == null ||
          block.bodies.length < 2 ||
          !block.bodies.contains(e.object.id) ||
          block.members.any(anchors.contains) ||
          !block.bodies.any(
            (id) => id != e.object.id && !removed.contains(id),
          )) {
        return true;
      }
      ownershipBudget.take(block.bodies.length * hull.length);
      final allOutside = block.bodies.every((id) {
        final center = current.bodyCenters[id]!;
        return _inside(center, center, hull) == null;
      });
      if (allOutside) {
        diagnosticRows.add({
          'stage': 'body_ownership_rejection',
          'id': e.object.id,
          'source': source,
          'anchors': anchors.toList(),
          'bodies': block.bodies,
          'hull': [
            for (final p in hull) [p.dx, p.dy],
          ],
        });
      }
      return !allOutside;
    } on GeometryWorkBudgetExceeded {
      rowFailed = true;
      ownershipFailure = 'work_budget';
      return false;
    }
  }

  final centeredGlyphRows = <String, int>{};
  final rowGroups = <int, List<_InkRegion>>{};
  for (var i = 0; i < rowEntries.length; i++) {
    (rowGroups[rowRoot(i)] ??= []).add(rowEntries[i]);
  }
  final rowBudget = _DirectContactBudget();
  final splitBudget = _DirectContactBudget();
  final glyphBudget = _DirectContactBudget();
  if (!rowFailed) {
    for (final (wholeGroup, shortMarks) in rowGroups.values.expand(
      (g) => _splitTallRowGroup(g, splitBudget),
    )) {
      // Keep row identity, but judge ownership only where this action reaches.
      // Distant text along the same row must not dilute local coverage.
      final group = wholeGroup
          .where(
            (e) =>
                e.bounds.right >= horizontalReach.left &&
                e.bounds.left <= horizontalReach.right,
          )
          .toList();
      if (group.isEmpty) continue;
      final total = group.fold<double>(0, (n, e) => n + e.length);
      final covered = group.fold<double>(0, (n, e) => n + e.covered);
      diagnosticRows.add({
        'stage': 'row',
        'member_bounds': {
          for (final e in group)
            e.object.id: [
              e.bounds.left,
              e.bounds.top,
              e.bounds.right,
              e.bounds.bottom,
            ],
        },
        'members': [for (final e in group) e.object.id],
        'short_marks': [for (final e in shortMarks) e.object.id],
        'coverage': covered / total,
        'anchors': [
          for (final e in group)
            if (removed.contains(e.object.id)) e.object.id,
        ],
      });
      if (covered < total * _rowMinimumCoverage ||
          !group.any((e) => removed.contains(e.object.id))) {
        continue;
      }
      final heights = group.map((e) => e.bounds.height).toList()..sort();
      final median = heights[heights.length ~/ 2];
      final box = group
          .map((e) => e.bounds)
          .reduce((a, b) => a.expandToInclude(b));
      diagnosticRows.last['height_ratio'] = box.height / median;
      if (box.height > median * _rowMaximumHeightRatio) continue;
      final accepted = group
          .where((e) => removed.contains(e.object.id))
          .toList();
      for (final e in group) {
        if (removed.contains(e.object.id) ||
            e.covered < e.length * _rowMemberMinimumCoverage) {
          continue;
        }
        final reachable = _rowMemberReachable(e, hull, rowBudget);
        if (reachable == null) {
          rowFailed = true;
          break;
        }
        if (reachable) {
          if (permitsOwnership(e, group, 'row_member')) {
            rowProposals.add(e.object.id);
            accepted.add(e);
          }
        }
      }
      if (rowFailed) break;
      // A scale-mismatched compact glyph may belong to this row, but must not
      // join the row graph: doing so could bridge two otherwise separate rows.
      // Keep existing row decisions intact and require one unambiguous anchor
      // row for the additional glyph. It cannot become a punctuation anchor.
      for (final e in entries) {
        if (glyphBudget.exhausted || !glyphBudget.take(group.length + 1)) break;
        if (removed.contains(e.object.id) ||
            group.contains(e) ||
            e.bounds.height <= median * _rowMaximumHeightRatio ||
            e.covered < e.length * _rowMemberMinimumCoverage) {
          continue;
        }
        if (!glyphBudget.take(accepted.length)) break;
        final anchored = accepted.any((a) {
          final gap = math.max(
            0.0,
            math.max(a.bounds.left, e.bounds.left) -
                math.min(a.bounds.right, e.bounds.right),
          );
          return removed.contains(a.object.id) &&
              _isCenteredCompactGlyph(e.bounds, a.bounds) &&
              gap <=
                  math.min(e.bounds.height, a.bounds.height) *
                      _rowMaximumGapInHeights;
        });
        if (!anchored) continue;
        if (!glyphBudget.take(e.display.length * hull.length)) break;
        final allowance = Offset(
          0,
          e.bounds.height * _rowVerticalCompletionRatio,
        );
        if (e.display.every((sample) {
          final p = objectToPage(e.object, sample.point.offset);
          return _inside(p - allowance, p + allowance, hull) != null;
        })) {
          if (!permitsOwnership(e, group, 'centered_glyph')) continue;
          centeredGlyphRows.update(
            e.object.id,
            (n) => n + 1,
            ifAbsent: () => 1,
          );
        }
      }
      if (rowFailed) break;
      if (accepted.length < 2) continue;
      final ownedBox = accepted
          .map((e) => e.bounds)
          .reduce((a, b) => a.expandToInclude(b));
      for (final e in [...group, ...shortMarks]) {
        if (e.bounds.height > median * _rowShortMarkHeightRatio ||
            e.bounds.top < ownedBox.top ||
            e.bounds.bottom > ownedBox.bottom) {
          continue;
        }
        if (!rowBudget.take(accepted.length * 2)) {
          rowFailed = true;
          break;
        }
        final left = accepted.any((a) => a.bounds.center.dx < e.bounds.left);
        final right = accepted.any((a) => a.bounds.center.dx > e.bounds.right);
        if (left && right && permitsOwnership(e, group, 'short_mark')) {
          rowProposals.add(e.object.id);
        }
      }
    }
  }
  if (!glyphBudget.exhausted) {
    rowProposals.addAll(
      centeredGlyphRows.entries.where((e) => e.value == 1).map((e) => e.key),
    );
  }
  diagnosticRows.add({
    'stage': 'body_ownership_budget',
    'used': ownershipBudget.used,
    'limit': ownershipBudget.limit,
    'failure': ownershipFailure,
  });
  diagnosticRows.add({
    'stage': 'row_end',
    'row_failed': rowFailed,
    'row_budget': rowBudget.exhausted,
    'split_budget': splitBudget.exhausted,
    'glyph_budget': glyphBudget.exhausted,
    'proposals': rowProposals.toList(),
  });
  return !rowFailed && !rowBudget.exhausted && !splitBudget.exhausted
      ? rowProposals
      : {};
}

/// Keep the original predicate and charge whenever its full check fits.
/// On overflow, a containing rectangle can prove the same predicate: the set
/// of centers whose vertical segment meets a convex hull is itself convex.
/// Failure to prove it still discards the entire optional row-completion batch.
bool? _rowMemberReachable(
  _InkRegion entry,
  List<Offset> hull,
  _DirectContactBudget budget,
) {
  final allowance = Offset(
    0,
    entry.bounds.height * _rowVerticalCompletionRatio,
  );
  bool reachable(Offset point) =>
      _inside(point - allowance, point + allowance, hull) != null;
  final fullWork = entry.display.length * hull.length;
  if (fullWork <= budget.remaining) {
    budget.take(fullWork);
    return entry.display.every(
      (sample) => reachable(objectToPage(entry.object, sample.point.offset)),
    );
  }
  // Use actual display bounds, including smoothing and object transforms.
  // Charge the point scan, hull bounds and four complete polygon checks.
  final proofWork = entry.display.length + 5 * hull.length;
  if (!budget.take(proofWork)) return null;
  final bounds = boundsOfPoints(
    entry.display.map((s) => objectToPage(entry.object, s.point.offset)),
  );
  return rangeVerticalBoundsProof(bounds, hull, allowance) ? true : null;
}

/// Strict-interior certificate shared with finite-predicate regression tests.
/// A declined proof does not mean that the original points are unreachable.
bool rangeVerticalBoundsProof(
  Rect bounds,
  List<Offset> hull,
  Offset allowance,
) {
  var left = double.infinity, right = double.negativeInfinity;
  var coordinateScale = math.max(
    1.0,
    math.max(
      math.max(bounds.left.abs(), bounds.right.abs()),
      math.max(bounds.top.abs(), bounds.bottom.abs()) + allowance.dy.abs(),
    ),
  );
  for (final point in hull) {
    left = math.min(left, point.dx);
    right = math.max(right, point.dx);
    coordinateScale = math.max(
      coordinateScale,
      math.max(point.dx.abs(), point.dy.abs()),
    );
  }
  // Tangency is convex in exact arithmetic, but endpoint division can round
  // opposite ways at a shared vertex. Only certify interior intersections
  // separated from projection boundaries by a floating-point error margin.
  const roundoffFactor = 64 * 2.220446049250313e-16;
  final roundoff = coordinateScale * roundoffFactor;
  if (!roundoff.isFinite ||
      bounds.left <= left + roundoff ||
      bounds.right >= right - roundoff) {
    return false;
  }
  for (final corner in [
    bounds.topLeft,
    bounds.topRight,
    bounds.bottomRight,
    bounds.bottomLeft,
  ]) {
    final cut = _inside(corner - allowance, corner + allowance, hull);
    if (cut == null || (cut.$2 - cut.$1) * 2 * allowance.dy.abs() <= roundoff) {
      return false;
    }
  }
  return true;
}

/// A narrow vertical sweep can cut through a column's short sideways tips.
/// Complete only a mostly covered member between two directly owned peers.
Set<String> _completeColumnMembers(
  List<_InkRegion> entries,
  Set<String> clipped,
  Set<String> anchors,
  List<Offset> hull,
  Rect sweep,
) {
  if (anchors.length < 2 ||
      clipped.isEmpty ||
      sweep.height < 2.5 * sweep.width) {
    return {};
  }
  final work = _DirectContactBudget();
  final owned = entries.where((e) => anchors.contains(e.object.id)).toList();
  final proposals = <String>{};
  for (final e in entries) {
    if (!clipped.contains(e.object.id) ||
        anchors.contains(e.object.id) ||
        e.covered < .80 * e.length ||
        e.bounds.width <= 0 ||
        e.bounds.height <= 0) {
      continue;
    }
    final b = e.bounds;
    var aboveWidth = 0.0, belowWidth = 0.0;
    for (final a in owned) {
      if (!work.take()) return {};
      final p = a.bounds;
      final width = math.min(b.width, p.width);
      final height = math.min(b.height, p.height);
      final overlap = math.min(b.right, p.right) - math.max(b.left, p.left);
      if (height <= 0 ||
          width <= 0 ||
          overlap < .60 * math.max(b.width, p.width) ||
          math.max(b.height, p.height) > 2 * height) {
        continue;
      }
      final gap = 1.5 * height;
      if (p.bottom <= b.top && b.top - p.bottom <= gap) {
        aboveWidth = math.max(aboveWidth, width);
      }
      if (p.top >= b.bottom && p.top - b.bottom <= gap) {
        belowWidth = math.max(belowWidth, width);
      }
    }
    final allowance = math.min(aboveWidth, belowWidth) * .35;
    if (allowance <= 0) continue;
    if (!work.take(e.display.length * hull.length)) return {};
    final side = Offset(allowance, 0);
    if (e.display.every((s) {
      final p = objectToPage(e.object, s.point.offset);
      return _inside(p - side, p + side, hull) != null;
    })) {
      proposals.add(e.object.id);
    }
  }
  return proposals;
}

// A bracket spanning several text lines must not bridge those lines into one
// row. Preserve ordinary groups; partition only groups with excessive height.
Iterable<(List<_InkRegion>, List<_InkRegion>)> _splitTallRowGroup(
  List<_InkRegion> group,
  _DirectContactBudget budget,
) sync* {
  final heights = group.map((e) => e.bounds.height).toList()..sort();
  final box = group.map((e) => e.bounds).reduce((a, b) => a.expandToInclude(b));
  if (box.height <= heights[heights.length ~/ 2] * _rowMaximumHeightRatio) {
    yield (group, const []);
    return;
  }
  final parents = List<int>.generate(group.length, (i) => i);
  int root(int i) {
    while (parents[i] != i) {
      parents[i] = parents[parents[i]];
      i = parents[i];
    }
    return i;
  }

  for (var i = 0; i < group.length; i++) {
    final a = group[i].bounds;
    for (var j = i + 1; j < group.length; j++) {
      if (!budget.take()) return;
      final b = group[j].bounds;
      final small = math.min(a.height, b.height);
      final overlap = math.min(a.bottom, b.bottom) - math.max(a.top, b.top);
      final gap = math.max(
        0.0,
        math.max(a.left, b.left) - math.min(a.right, b.right),
      );
      if (small > 0 &&
          math.max(a.height, b.height) <= small * _rowMaximumHeightRatio &&
          overlap >= small * _rowMinimumOverlap &&
          gap <= small * _rowMaximumGapInHeights) {
        parents[root(j)] = root(i);
      }
    }
  }
  final rows = <int, List<_InkRegion>>{};
  for (var i = 0; i < group.length; i++) {
    (rows[root(i)] ??= []).add(group[i]);
  }
  for (final row in rows.values) {
    final rowHeights = row.map((e) => e.bounds.height).toList()..sort();
    final median = rowHeights[rowHeights.length ~/ 2];
    // Tall structural strokes (matrix brackets, separators) cannot own nearby
    // punctuation merely because it falls inside their large envelope.
    if (median > heights[heights.length ~/ 2] * _rowMaximumHeightRatio) {
      yield (row, const []);
      continue;
    }
    final bounds = row
        .map((e) => e.bounds)
        .reduce((a, b) => a.expandToInclude(b));
    final marks = <_InkRegion>[];
    for (final e in group) {
      if (!budget.take()) return;
      if (row.contains(e) ||
          e.bounds.height > median * _rowShortMarkHeightRatio) {
        continue;
      }
      if (e.bounds.left >= bounds.left &&
          e.bounds.right <= bounds.right &&
          e.bounds.top >= bounds.top &&
          e.bounds.bottom <= bounds.bottom) {
        marks.add(e);
      }
    }
    // Short punctuation cannot bridge rows, but can belong to their envelope.
    // The caller still requires accepted ink on both horizontal sides.
    yield (row, marks);
  }
}

class _DirectContactBudget {
  static const maxComparisons = 20000;
  int remaining = maxComparisons;
  bool get exhausted => remaining < 0;
  bool take([int comparisons = 1]) => (remaining -= comparisons) >= 0;
}

bool _directInteriorContact(
  _InkRegion entry,
  List<Offset> scribble,
  List<Offset> polygon,
  Rect region,
  _DirectContactBudget budget,
) {
  if (budget.exhausted) return false;
  final nib = entry.nibWidth;
  if (entry.covered < math.max(3.0, nib * 3)) return false;
  final inset = math.max(nib, region.shortestSide * .12);
  final contactRadius = math.max(1.5, nib * 1.5);
  final contacts = <Offset>[];
  final separation = math.max(4.0, nib * 4);
  final separationSquared = separation * separation;
  for (var i = 1; i < entry.points.length; i++) {
    final a = objectToPage(entry.object, entry.points[i - 1].offset);
    final b = objectToPage(entry.object, entry.points[i].offset);
    if (!budget.take(polygon.length)) return false;
    final interior = _inside(a, b, polygon, inset: inset);
    if (interior == null || interior.$2 - interior.$1 < 1e-8) continue;
    final start = Offset.lerp(a, b, interior.$1)!;
    final end = Offset.lerp(a, b, interior.$2)!;
    // Exact segment intervals, not isolated samples: inserting collinear
    // samples must not change contact with the same visible ink geometry.
    for (var j = 1; j < scribble.length; j++) {
      if (!budget.take()) return false;
      for (final cut in inkSegmentContactIntervals(
        start,
        end,
        scribble[j - 1],
        scribble[j],
        contactRadius,
      )) {
        for (final t in [cut.$1, cut.$2]) {
          final contact = Offset.lerp(start, end, t)!;
          var duplicate = false;
          for (final prior in contacts) {
            if (!budget.take()) return false;
            final distance = (contact - prior).distanceSquared;
            if (distance >= separationSquared) return true;
            if (distance <= 1e-16) duplicate = true;
          }
          if (!duplicate) contacts.add(contact);
        }
      }
    }
  }
  return false;
}

// Shared with feature-equivalence tests; called only within the optional budget.
Map<String, dynamic> rangeTurnGeometry(List<Offset> source, List<Offset> hull) {
  final points = <Offset>[];
  for (var i = 0; i < source.length; i++) {
    if (i == 0 || (source[i] - source[i - 1]).distance > 1e-8) {
      points.add(source[i]);
    }
  }
  var total = 0.0, inside = 0.0;
  var center = Offset.zero;
  for (var i = 1; i + 1 < points.length; i++) {
    final a = points[i] - points[i - 1], b = points[i + 1] - points[i];
    final angle = math.atan2(cross(a, b), a.dx * b.dx + a.dy * b.dy).abs();
    total += angle;
    center += points[i] * angle;
    if (_inside(points[i], points[i], hull) != null) inside += angle;
  }
  return {
    'total': total,
    'fraction': total > 1e-8 ? inside / total : -1.0,
    'center': total > 1e-8 ? [center.dx / total, center.dy / total] : null,
  };
}

List<Offset> _hull(List<Offset> source) {
  // Bound both sorting and segment/polygon intersection work. Sampling creates
  // an inscribed hull, so this cannot enlarge the intended erase area.
  final step = math.max(1, (source.length / 4096).ceil());
  final points = [
    for (var i = 0; i < source.length; i += step) source[i],
    source.last,
  ]..sort((a, b) => a.dx == b.dx ? a.dy.compareTo(b.dy) : a.dx.compareTo(b.dx));
  final unique = <Offset>[];
  for (final p in points) {
    if (unique.isEmpty || p != unique.last) unique.add(p);
  }
  if (unique.length < 3) return unique;
  List<Offset> half(Iterable<Offset> sequence) {
    final result = <Offset>[];
    for (final p in sequence) {
      while (result.length >= 2 &&
          cross(result.last - result[result.length - 2], p - result.last) <=
              0) {
        result.removeLast();
      }
      result.add(p);
    }
    return result..removeLast();
  }

  final result = [...half(unique), ...half(unique.reversed)];
  if (result.length <= 128) return result;
  return [
    for (var i = 0; i < 128; i++) result[(i * result.length / 128).floor()],
  ];
}

(double, double)? _inside(
  Offset a,
  Offset b,
  List<Offset> polygon, {
  double inset = 0,
  double? endInset,
}) {
  var start = 0.0, end = 1.0;
  for (var i = 0; i < polygon.length; i++) {
    final p = polygon[i], edge = polygon[(i + 1) % polygon.length] - p;
    final origin =
        cross(edge, a - p) - (inset == 0 ? 0 : inset * edge.distance);
    var delta = cross(edge, b - a);
    // A varying nib radius changes linearly along the displayed segment.
    if (endInset != null && endInset != inset) {
      delta -= (endInset - inset) * edge.distance;
    }
    if (delta.abs() < 1e-12) {
      if (origin < -1e-8) return null;
      continue;
    }
    final crossing = -origin / delta;
    if (delta > 0) {
      start = math.max(start, crossing);
    } else {
      end = math.min(end, crossing);
    }
    if (end < start) return null;
  }
  return (start.clamp(0.0, 1.0), end.clamp(0.0, 1.0));
}

// The inscribed short-axis disc supplies local support, not full nib enclosure.
// Null is exhausted geometry, not an absence of support.
bool? _hasInteriorNibSupport(
  _InkRegion entry,
  List<Offset> hull,
  _DirectContactBudget budget,
) {
  if (!budget.take(math.max(1, entry.display.length) * hull.length)) {
    return null;
  }
  final scale = math.min(entry.object.scaleX.abs(), entry.object.scaleY.abs());
  for (
    var i = entry.display.length == 1 ? 0 : 1;
    i < entry.display.length;
    i++
  ) {
    final previous = entry.display[math.max(0, i - 1)],
        current = entry.display[i];
    final startRadius =
        previous.width *
        inkNibMinorRatio(previous.point, entry.object.brushPreset) *
        scale /
        2;
    final endRadius =
        current.width *
        inkNibMinorRatio(current.point, entry.object.brushPreset) *
        scale /
        2;
    final a = objectToPage(entry.object, previous.point.offset);
    final b = objectToPage(entry.object, current.point.offset);
    // Closed endpoint support has the same meaning in either stored direction.
    if (_inside(a, b, hull, inset: startRadius, endInset: endRadius) != null) {
      return true;
    }
  }
  return false;
}

class _InkRegion {
  _InkRegion(this.object, List<Offset> polygon) {
    display = inkDisplaySamples(object);
    points = display.map((s) => s.point).toList();
    final page = points.map((p) => objectToPage(object, p.offset)).toList();
    nibWidth =
        display.map((s) => s.width).reduce(math.max) *
        math.max(object.scaleX.abs(), object.scaleY.abs());
    if (page.length == 1) {
      length = math.max(1.0, nibWidth);
      covered = pointInPolygon(page.single, polygon) ? length : 0;
      weightedCenter = page.single * length;
    } else {
      for (var i = 1; i < page.length; i++) {
        final segment = (page[i] - page[i - 1]).distance;
        length += segment;
        weightedCenter += (page[i] + page[i - 1]) * (.5 * segment);
        final cut = _inside(page[i - 1], page[i], polygon);
        if (cut != null) covered += segment * (cut.$2 - cut.$1);
      }
      if (length < 1e-8) {
        length = 1;
        covered = pointInPolygon(page.first, polygon) ? 1 : 0;
        weightedCenter = page.first;
      }
    }
  }
  final NoteObject object;
  late final List<InkDisplaySample> display;
  late final List<InkPoint> points;
  late final double nibWidth;
  double length = 0, covered = 0;
  Offset weightedCenter = Offset.zero;
  late final Rect bounds = objectBounds(object);
  static const samplesPerPiece = 16;
  late final List<(Rect, Path)> pieces = [
    for (final path in buildInkOutlinePieces(
      display,
      object.brushPreset,
      samplesPerPiece: samplesPerPiece,
    ))
      (() {
        final page = path.transform(_pageTransform(object));
        return (page.getBounds(), page);
      })(),
  ];
  // This is only a disjointness proof. The extra preceding nib expands, never
  // shrinks, the original piece's support, including its first edge.
  final _subBounds = <int, List<Rect>>{};
  List<Rect> subBounds(int pieceIndex) =>
      _subBounds.putIfAbsent(pieceIndex, () {
        final start = pieceIndex * samplesPerPiece;
        final end = math.min(start + samplesPerPiece, display.length);
        final matrix = _pageTransform(object);
        return [
          for (final path in buildInkOutlinePieces(
            display.sublist(start == 0 ? 0 : start - 1, end),
            object.brushPreset,
            samplesPerPiece: 1,
          ))
            path.transform(matrix).getBounds().inflate(1e-6),
        ];
      });
  final _detailPieces = <int, List<(Rect, Path)>>{};
  List<(Rect, Path)> detailPieces(int pieceIndex) =>
      _detailPieces.putIfAbsent(pieceIndex, () {
        final start = pieceIndex * samplesPerPiece;
        final end = math.min(start + samplesPerPiece, display.length);
        // Preserve the prior edge at the chunk boundary; its standalone nib
        // belongs to the previous chunk and must not be added to this one.
        final samples = display.sublist(start == 0 ? 0 : start - 1, end);
        final paths = buildInkOutlinePieces(
          samples,
          object.brushPreset,
          samplesPerPiece: 1,
        );
        final matrix = _pageTransform(object);
        return [
          for (final path in start == 0 ? paths : paths.skip(1))
            (() {
              final page = path.transform(matrix);
              return (page.getBounds(), page);
            })(),
        ];
      });
}

Float64List _pageTransform(NoteObject object) {
  final origin = objectToPage(object, Offset.zero);
  final x = objectToPage(object, const Offset(1, 0)) - origin;
  final y = objectToPage(object, const Offset(0, 1)) - origin;
  return Float64List.fromList([
    x.dx,
    x.dy,
    0,
    0,
    y.dx,
    y.dy,
    0,
    0,
    0,
    0,
    1,
    0,
    origin.dx,
    origin.dy,
    0,
    1,
  ]);
}

class _InkIntersectionBudget {
  static const maxPathOperations = 20000;
  static const maxRecoveryPairs = 1024;
  int operations = 0, recoveryPairs = 0;
  bool takeOperation() => ++operations <= maxPathOperations;
  bool takeRecoveryPair() => ++recoveryPairs <= maxRecoveryPairs;
}

// Keep only numeric identity tokens and results, never paths or notebook
// objects. Object identity is safe because every geometry field and the ink
// sample sequence are immutable. Preserve pair order for native recovery and
// its work accounting.
const _inkIntersectionCacheLimit = 4096;
final _inkIntersectionIdentity = Expando<int>();
var _nextInkIntersectionIdentity = 0;
final _inkIntersectionCache = <(int, int), (bool, int, int)>{};

int _intersectionIdentity(NoteObject object) =>
    _inkIntersectionIdentity[object] ??= ++_nextInkIntersectionIdentity;

bool? _intersects(_InkRegion a, _InkRegion b, _InkIntersectionBudget budget) {
  final key = (
    _intersectionIdentity(a.object),
    _intersectionIdentity(b.object),
  );
  if (_inkIntersectionCache.remove(key) case final hit?) {
    _inkIntersectionCache[key] = hit;
    final (intersects, operations, recoveryPairs) = hit;
    // Charge the work that the original search would have taken, even on
    // cache hits. A warm document must never change the abort boundary.
    budget.operations += operations;
    budget.recoveryPairs += recoveryPairs;
    return budget.operations <= _InkIntersectionBudget.maxPathOperations &&
            budget.recoveryPairs <= _InkIntersectionBudget.maxRecoveryPairs
        ? intersects
        : null;
  }
  final beforeOps = budget.operations, beforePairs = budget.recoveryPairs;
  final result = _intersectsUncached(a, b, budget);
  if (result != null) {
    if (_inkIntersectionCache.length >= _inkIntersectionCacheLimit) {
      _inkIntersectionCache.remove(_inkIntersectionCache.keys.first);
    }
    _inkIntersectionCache[key] = (
      result,
      budget.operations - beforeOps,
      budget.recoveryPairs - beforePairs,
    );
  }
  return result;
}

bool? _intersectsUncached(
  _InkRegion a,
  _InkRegion b,
  _InkIntersectionBudget budget,
) {
  // Bound the complexity of each native path operation; whole-stroke boolean
  // intersections grow very expensive for densely sampled, self-overlapping
  // outlines. No pixel reads, simplification, or sampling of the ink area.
  for (var i = 0; i < a.pieces.length; i++) {
    final left = a.pieces[i];
    for (var j = 0; j < b.pieces.length; j++) {
      final right = b.pieces[j];
      if (!left.$1.overlaps(right.$1)) continue;
      if (!budget.takeOperation()) return null;
      final aa = a.subBounds(i);
      final bb = b.subBounds(j);
      if (!aa.any((x) => bb.any(x.overlaps))) continue;
      try {
        if (!Path.combine(
          PathOperation.intersect,
          left.$2,
          right.$2,
        ).getBounds().isEmpty) {
          return true;
        }
      } on StateError {
        // Native PathOps can fail on finite, densely overlapping contours.
        // Rebuild only this failed pair from the exact same nib/edge pieces;
        // no pixel sampling, bbox approximation or new ownership rule.
        for (final fineLeft in a.detailPieces(i)) {
          for (final fineRight in b.detailPieces(j)) {
            if (!budget.takeRecoveryPair()) return null;
            if (!fineLeft.$1.overlaps(fineRight.$1)) continue;
            if (!budget.takeOperation()) return null;
            try {
              if (!Path.combine(
                PathOperation.intersect,
                fineLeft.$2,
                fineRight.$2,
              ).getBounds().isEmpty) {
                return true;
              }
            } on StateError {
              return null;
            }
          }
        }
      }
    }
  }
  return false;
}

// Whole-stroke ownership still requires a covered intrinsic body center.
Set<String> _completeCoveredBodyTails(
  List<_InkRegion> entries,
  Set<String> clipped,
  Set<String> removed,
  List<Offset> hull,
  MemberContext context,
  GeometryWorkBudget budget,
  ({double scale, Offset center})? Function(String id) bodyFor, {
  bool requireSeparateOutsideRuns = false,
}) {
  const maximumOutsideLength = .45;
  const maximumBoundaryReach = .25;
  final proposals = <String>{};
  for (final e in entries) {
    final id = e.object.id;
    if (!clipped.contains(id) ||
        removed.contains(id) ||
        e.covered < _minimumBodyTailCoverage * e.length) {
      continue;
    }
    final body = bodyFor(id);
    if (body == null) continue;
    final (:scale, :center) = body;
    if (!scale.isFinite ||
        scale <= 0 ||
        e.length - e.covered > maximumOutsideLength * scale) {
      continue;
    }
    final points = context.geometry[id]!;
    budget.take((points.length + 1) * hull.length);
    if (_inside(center, center, hull) == null ||
        points.any(
          (p) =>
              _inside(p, p, hull, inset: -maximumBoundaryReach * scale) == null,
        )) {
      continue;
    }
    if (requireSeparateOutsideRuns) {
      budget.take((points.length - 1) * hull.length);
      if (!_hasSeparateOutsideRuns(points, hull)) continue;
    }
    proposals.add(id);
  }
  return proposals;
}

/// A single remote continuation is not proof of a small edge overshoot.
bool _hasSeparateOutsideRuns(List<Offset> points, List<Offset> hull) {
  var runs = 0, outside = false;
  for (var i = 1; i < points.length; i++) {
    final a = points[i - 1], b = points[i];
    if (a == b) continue;
    final cut = _inside(a, b, hull);
    if (cut == null || cut.$2 - cut.$1 < 1e-8) {
      if (!outside) runs++;
      outside = true;
    } else {
      if (cut.$1 > 1e-8 && !outside) runs++;
      outside = cut.$2 < 1 - 1e-8;
      if (outside) runs++;
    }
    if (runs >= 2) return true;
  }
  return false;
}

List<NoteObject> _outsideFragments(
  _InkRegion entry,
  List<Offset> polygon, {
  required bool cleanExcursions,
}) {
  final object = entry.object, samples = entry.display;
  final groups = <List<InkPoint>>[];
  var current = <InkDisplaySample>[];
  var startsAtCut = false;
  void finish({bool endsAtCut = false}) {
    if (current.length >= 2) {
      var discard = false;
      if (cleanExcursions && startsAtCut && endsAtCut) {
        final page = current
            .map((s) => objectToPage(object, s.point.offset))
            .toList();
        // Preserve interpolated hardware-sample widths; do not recompute speed.
        final localNib =
            current
                .map(
                  (s) =>
                      s.width * inkNibMinorRatio(s.point, object.brushPreset),
                )
                .reduce(math.min) *
            math.min(object.scaleX.abs(), object.scaleY.abs());
        var length = 0.0;
        for (var i = 1; i < page.length; i++) {
          length += (page[i] - page[i - 1]).distance;
        }
        // Only remove a nib-sized excursion bracketed by actual cuts. Original
        // endpoints (including short real word tails) are never cleaned away.
        discard =
            length <= localNib &&
            page.every(
              (p) => _inside(p, p, polygon, inset: -localNib / 2) != null,
            );
      }
      if (!discard) groups.add(current.map((s) => s.point).toList());
    }
    current = [];
    startsAtCut = false;
  }

  void append(InkDisplaySample a, InkDisplaySample b, {bool fromCut = false}) {
    if (current.isEmpty) startsAtCut = fromCut;
    if (current.isEmpty ||
        (current.last.point.offset - a.point.offset).distance > 1e-8) {
      current.add(a);
    }
    current.add(b);
  }

  for (var i = 1; i < samples.length; i++) {
    final a = samples[i - 1], b = samples[i];
    final cut = _inside(
      objectToPage(object, a.point.offset),
      objectToPage(object, b.point.offset),
      polygon,
    );
    if (cut == null || cut.$2 - cut.$1 < 1e-8) {
      append(a, b);
      continue;
    }
    if (cut.$1 > 1e-8) append(a, InkDisplaySample.lerp(a, b, cut.$1));
    finish(endsAtCut: true);
    if (cut.$2 < 1 - 1e-8) {
      append(InkDisplaySample.lerp(a, b, cut.$2), b, fromCut: true);
    }
  }
  finish();
  return [
    for (var i = 0; i < groups.length; i++)
      _fragment(object, groups[i], i == 0 ? object.id : newId('ink')),
  ];
}

NoteObject _fragment(NoteObject object, List<InkPoint> points, String id) {
  final bounds = boundsOfPoints(points.map((p) => p.offset));
  final width = math.max(.01, bounds.width),
      height = math.max(.01, bounds.height);
  final center = objectToPage(
    object,
    bounds.topLeft + Offset(width / 2, height / 2),
  );
  return object.copyWith(
    id: id,
    position: center - Offset(width / 2, height / 2),
    width: width,
    height: height,
    // The cut is taken through the rendered centerline. Smoothing these
    // sampled points again would move and shorten the protected remainder.
    smoothing: 0,
    points: points.map((p) => p.translated(-bounds.topLeft)).toList(),
  );
}

/// Reserve facing delimiters for an enclosure decision, rather than letting a
/// single horizontal row own their uncovered ends. Completion still needs
/// distributed support inside the enclosure and never seeds other proposals.
({Set<String> reserved, Set<String> whole}) _pairedDelimiterDecisions(
  List<_InkRegion> entries,
  Set<String> clipped,
  Set<String> anchors,
) {
  const empty = (reserved: <String>{}, whole: <String>{});
  if (anchors.isEmpty || clipped.length < 2) return empty;
  final work = _DirectContactBudget();
  if (!work.take(entries.length)) return empty;
  final shapes = <(_InkRegion, int, double)>[];
  const maxCandidates = 32;
  for (final e in entries) {
    if (!clipped.contains(e.object.id) ||
        e.covered < .45 * e.length ||
        e.bounds.width > .38 * e.bounds.height ||
        e.display.length < 5) {
      continue;
    }
    final samples = e.display.length;
    if (!work.take(samples * (3 + samples.bitLength))) return empty;
    final points = [
      for (final s in e.display) objectToPage(e.object, s.point.offset),
    ];
    final bounds = boundsOfPoints(points);
    if (bounds.width <= 1e-8 ||
        (points.first.dy - points.last.dy).abs() < .8 * bounds.height) {
      continue;
    }
    final centerXs = [
      for (final p in points)
        if ((p.dy - bounds.center.dy).abs() <= bounds.height / 4) p.dx,
    ]..sort();
    if (centerXs.isEmpty) continue;
    final stem = centerXs[centerXs.length ~/ 2];
    final a = points.first.dx - stem, b = points.last.dx - stem;
    final hook = .075 * bounds.width;
    if (a >= hook && b >= hook) {
      shapes.add((e, 1, stem));
    } else if (a <= -hook && b <= -hook) {
      shapes.add((e, -1, stem));
    }
    if (shapes.length > maxCandidates) return empty;
  }

  final matching = <String, List<String>>{};
  final contents = <String, Set<String>>{};
  final reserved = <String>{};
  for (final (left, direction, lx) in shapes) {
    if (direction != 1) continue;
    for (final (right, side, rx) in shapes) {
      if (!work.take(1)) return empty;
      if (side != -1) continue;
      final a = left.bounds, b = right.bounds;
      final top = math.max(a.top, b.top), bottom = math.min(a.bottom, b.bottom);
      final height = math.max(a.height, b.height);
      final dx = rx - lx;
      if (bottom - top < .82 * height ||
          dx < .55 * height ||
          dx > 3.3 * height) {
        continue;
      }
      final inset = Rect.fromLTRB(lx, top, rx, bottom);
      final interior = <String>{};
      var count = 0, owned = 0;
      var upper = double.infinity, lower = double.negativeInfinity;
      for (final e in entries) {
        if (!work.take(1)) return empty;
        final id = e.object.id;
        if (id == left.object.id ||
            id == right.object.id ||
            e.length <= 0 ||
            e.bounds.height >= .60 * height ||
            !(anchors.contains(id) ||
                (clipped.contains(id) && e.covered >= .5 * e.length))) {
          continue;
        }
        final center = e.weightedCenter / e.length;
        if (!inset.contains(center)) continue;
        count++;
        if (anchors.contains(id)) {
          owned++;
        } else if (inset.contains(e.bounds.topLeft) &&
            inset.contains(e.bounds.bottomRight)) {
          interior.add(id);
        }
        upper = math.min(upper, center.dy);
        lower = math.max(lower, center.dy);
      }
      if (owned == 0) continue;
      reserved.addAll([left.object.id, right.object.id]);
      if (count < 3 || lower - upper < .30 * height) continue;
      contents[left.object.id] = interior;
      (matching[left.object.id] ??= []).add(right.object.id);
      (matching[right.object.id] ??= []).add(left.object.id);
    }
  }
  return (
    reserved: reserved,
    whole: {
      for (final pair in matching.entries)
        if (pair.value.length == 1 &&
            matching[pair.value.single]!.length == 1) ...[
          pair.key,
          ...?contents[pair.key],
        ],
    },
  );
}
