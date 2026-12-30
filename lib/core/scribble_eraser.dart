import 'scribble_range/member_geometry.dart';
import 'scribble_range/member_context.dart';
import 'scribble_range/nib_contact.dart';
import 'scribble_range/range_predictor.dart';
import 'scribble_range/range_recall.dart';

import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'package:lightweight_notes/core/convex_hull.dart';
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
  late final source = eligible.values.toList();
  final search = index ?? (SpatialIndex()..rebuild(eligible.values));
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
    final context = prepareMemberContext(source, region: region);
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
  final ink = _InkComponents(entries);
  var comparisons = 0;
  final intersectionBudget = _InkIntersectionBudget();
  for (var i = 0; i < entries.length; i++) {
    for (final id in search.query(entries[i].bounds)) {
      final object = eligible[id];
      if (object == null) continue;
      if (ink.alreadyChecked(i, id)) continue;
      if (!entries[i].bounds.overlaps(objectBounds(object))) continue;
      if (++comparisons > 20000) return aborted(entries.length);
      final other = inspect(object);
      if (other == null) return aborted(examined.length);
      // Bounding boxes are only a broad phase. A group ID or overlapping empty
      // rectangle cannot connect two otherwise separate characters.
      final connected = _intersects(entries[i], other, intersectionBudget);
      if (connected == null) return aborted(examined.length);
      if (connected) ink.connect(i, other);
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
  for (final component in ink.groups) {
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
        if (!e.enclosed(-allowance)) continue;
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
        if (e.enclosed(inset)) enclosed.add(e.object.id);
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
    if (e.enclosed(-allowance)) completed.add(e.object.id);
  }
  if (!completionBudget.exhausted) removed.addAll(completed);
  // Supplementary completion must never bootstrap another extension. Only
  // direct geometric ownership can anchor recall beyond the initial query.
  final recallAnchors = Set<String>.of(removed);
  late final learnedGeometryWork = entries
      .where((e) => !recallAnchors.contains(e.object.id))
      .fold<int>(0, (n, e) => n + 2 * e.page.length * hull.length);
  final learnedGeometryAllowed =
      allowLearned &&
      entries.length <= 256 &&
      learnedGeometryWork <= _DirectContactBudget.maxComparisons;
  final delimiters = _pairedDelimiterDecisions(entries, clipped, recallAnchors);
  final reserved = Set<String>.of(delimiters.reserved)..addAll(protectedMiddle);
  MemberContext? members(List<_InkRegion> strokes) => prepareMemberContext(
    source,
    region: region,
    requiredIds: {for (final e in strokes) e.object.id},
    projected: (object) => examined[object.id]?.page,
  );

  // A row can include neighbors outside the contact graph. Only the ordinary
  // range and recall passes use exactly the same set of required members.
  late final context = members(entries);
  final modelRows = learnedGeometryAllowed ? <_RangeRow>[] : null;
  final rowCompleted = _completeRowBoundaryStrokes(
    entries,
    eligible,
    search,
    inspect,
    removed,
    hull,
    modelRows,
    members,
    ownershipBudget,
    reserved,
  );
  if (rowCompleted &&
      modelRows != null &&
      modelRows.fold<int>(0, (n, row) => n + row.members.length) <= 256) {
    final candidates = <_InkRegion>[], extra = <_InkRegion>[];
    for (final e in entries) {
      final id = e.object.id;
      if (removed.contains(id) || reserved.contains(id)) continue;
      if (e.verticallyReachable) {
        candidates.add(e);
      } else if (clipped.contains(id)) {
        extra.add(e);
      }
    }
    if (candidates.isNotEmpty || extra.isNotEmpty) {
      // Share a gesture index only when both batches fit the original estimate.
      // Otherwise the primary alone may still fit the metered distance query.
      final ids = {for (final e in candidates) e.object.id};
      if (extra.isNotEmpty) {
        final segments = scribble.length - 1;
        final work = candidates
            .followedBy(extra)
            .fold<int>(
              0,
              (n, e) => n + memberDistanceWork(e.page.length, segments),
            );
        if (work <= memberMaxDistanceChecks) {
          ids.addAll(extra.map((e) => e.object.id));
        }
      }
      final features = context?.features(ids, [scribble]);
      if (features != null && features.isNotEmpty) {
        // Keep the frozen scorer's schema at its boundary. Only strokes with
        // measured motion need turn geometry; the two votes remain independent.
        final input = <Map<String, dynamic>>[
          {
            'stage': 'before_rows',
            'entries': [
              for (final e in entries)
                if (features[e.object.id] case final motion?)
                  e.modelInput(
                    clipped: clipped.contains(e.object.id),
                    motion: motion,
                  ),
            ],
          },
          for (final row in modelRows)
            if (row.members.any((e) => ids.contains(e.object.id)))
              row.modelInput(),
          {'stage': 'row_end'},
        ];
        removed.addAll(learnedWholeProposals(input, removed));
        if (ids.length > candidates.length) {
          pendingClippedCompletion.addAll(
            learnedWholeProposals(input, removed, clippedNonVerticalOnly: true),
          );
        }
      }
    }
  }
  if (rowCompleted && context != null) {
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
  if (recallAnchors.isEmpty) {
    final candidates = {
      for (final e in entries)
        if (clipped.contains(e.object.id) &&
            e.covered >= _minimumBodyTailCoverage * e.length)
          e.object.id,
    };
    if (candidates.isNotEmpty) {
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
  if (continuous) {
    removed.addAll(
      delimiters.whole.where((id) => !protectedMiddle.contains(id)),
    );
  }
  if (removed.isEmpty && clipped.isEmpty) return unchanged(entries.length);
  // Bound the supplementary cleanup for the whole action, not per object. If
  // too costly, keep every ordinary clipped fragment independent of input order.
  final excursionWork = clipped
      .where((id) => !removed.contains(id))
      .fold<int>(
        0,
        // A segment can emit two outside pieces, each with two endpoints.
        (n, id) =>
            n + 4 * (examined[id]!.display.length - 1) * (hull.length + 1),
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
  final output = <NoteObject>[];
  var affected = 0;
  for (final object in objects) {
    if (removed.contains(object.id)) {
      affected++;
    } else if (clipped.contains(object.id)) {
      final fragments = _outsideFragments(
        examined[object.id]!,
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
class _RangeRow {
  _RangeRow(this.members, this.anchors, this.coverage);

  final List<_InkRegion> members;
  final Set<String> anchors;
  final double coverage;

  Map<String, dynamic> modelInput() => {
    'stage': 'row',
    'member_bounds': {for (final e in members) e.object.id: e.modelBounds},
    'members': [for (final e in members) e.object.id],
    'coverage': coverage,
    'anchors': anchors.toList(),
  };
}

/// An already-owned member anchors the row. Completion can grow vertically
/// through a clipped glyph, but cannot cross the scribble's horizontal reach.
/// Short punctuation needs accepted members on both sides and stays within
/// their vertical envelope. Budget exhaustion leaves the prior erase intact.
bool _completeRowBoundaryStrokes(
  List<_InkRegion> entries,
  Map<String, NoteObject> eligible,
  SpatialIndex search,
  _InkRegion? Function(NoteObject) inspect,
  Set<String> removed,
  List<Offset> hull,
  List<_RangeRow>? modelRows,
  MemberContext? Function(List<_InkRegion>) members,
  GeometryWorkBudget ownershipBudget,
  Set<String> reserved,
) {
  if (removed.isEmpty) return false;
  final horizontalReach = boundsOfPoints(hull);
  final rowEntries = List<_InkRegion>.of(entries);
  final rows = _InkComponents(rowEntries);
  var rowFailed = false, rowChecks = 0;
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
      if (rows.alreadyChecked(i, id)) continue;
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
      rows.connect(i, other);
    }
  }

  final rowProposals = <String>{};
  late final rowContext = members(rowEntries);
  ContentPartition? partition;
  bool permitsOwnership(_InkRegion e, _RangeRow row) {
    if (reserved.contains(e.object.id) || rowFailed) return false;
    try {
      // Preserve the logical cost of checking every member of the original row.
      ownershipBudget.take(row.members.length);
      ownershipBudget.take(3 * eligible.length);
      final context = rowContext;
      if (context == null) {
        rowFailed = true;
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
      final current = partition ??= _prepareOwnership(context, ownershipBudget);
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
          block.members.any(row.anchors.contains) ||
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
      return !allOutside;
    } on GeometryWorkBudgetExceeded {
      rowFailed = true;
      return false;
    }
  }

  final centeredGlyphRows = <String, int>{};
  final rowBudget = _DirectContactBudget();
  final splitBudget = _DirectContactBudget();
  final glyphBudget = _DirectContactBudget();
  if (!rowFailed) {
    for (final (wholeGroup, shortMarks) in rows.groups.expand(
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
      final anchors = {
        for (final e in group)
          if (removed.contains(e.object.id)) e.object.id,
      };
      final row = _RangeRow(group, anchors, covered / total);
      modelRows?.add(row);
      if (covered < total * _rowMinimumCoverage || anchors.isEmpty) continue;
      final heights = group.map((e) => e.bounds.height).toList()..sort();
      final median = heights[heights.length ~/ 2];
      final box = group
          .map((e) => e.bounds)
          .reduce((a, b) => a.expandToInclude(b));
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
        if (reachable && permitsOwnership(e, row)) {
          rowProposals.add(e.object.id);
          accepted.add(e);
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
        if (e.verticallyReachable) {
          if (!permitsOwnership(e, row)) continue;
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
        if (left && right && permitsOwnership(e, row)) {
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
  if (rowFailed || rowBudget.exhausted || splitBudget.exhausted) return false;
  // Glyph overflow excludes only the optional glyphs and further expansion.
  removed.addAll(rowProposals);
  return !glyphBudget.exhausted;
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
  final fullWork = entry.display.length * hull.length;
  if (fullWork <= budget.remaining) {
    budget.take(fullWork);
    return entry.verticallyReachable;
  }
  // Use actual display bounds, including smoothing and object transforms.
  // Charge the point scan, hull bounds and four complete polygon checks.
  final proofWork = entry.display.length + 5 * hull.length;
  if (!budget.take(proofWork)) return null;
  final allowance = Offset(
    0,
    entry.bounds.height * _rowVerticalCompletionRatio,
  );
  final bounds = boundsOfPoints(entry.page);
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
    if (e.reaches(Offset(allowance, 0))) proposals.add(e.object.id);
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
  final rows = _InkComponents(group);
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
        rows.connect(i, group[j]);
      }
    }
  }
  for (final row in rows.groups) {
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
  for (var i = 1; i < entry.page.length; i++) {
    final a = entry.page[i - 1], b = entry.page[i];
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
  final result = sortedConvexHull(unique);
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
    final a = entry.page[math.max(0, i - 1)], b = entry.page[i];
    // Closed endpoint support has the same meaning in either stored direction.
    if (_inside(a, b, hull, inset: startRadius, endInset: endRadius) != null) {
      return true;
    }
  }
  return false;
}

/// Both contact and row searches grow as they discover neighboring strokes.
/// Preserve first-seen order, including the order of disconnected groups.
class _InkComponents {
  _InkComponents(this.entries)
    : _positions = {
        for (var i = 0; i < entries.length; i++) entries[i].object.id: i,
      },
      _parents = List.generate(entries.length, (i) => i);

  final List<_InkRegion> entries;
  final Map<String, int> _positions;
  final List<int> _parents;

  int _root(int i) {
    while (_parents[i] != i) {
      _parents[i] = _parents[_parents[i]];
      i = _parents[i];
    }
    return i;
  }

  bool alreadyChecked(int i, String id) {
    final j = _positions[id];
    return j != null && (j <= i || _root(i) == _root(j));
  }

  void connect(int i, _InkRegion other) {
    final id = other.object.id;
    var j = _positions[id];
    if (j == null) {
      j = entries.length;
      _positions[id] = j;
      entries.add(other);
      _parents.add(j);
    }
    _parents[_root(j)] = _root(i);
  }

  Iterable<List<_InkRegion>> get groups {
    final result = <int, List<_InkRegion>>{};
    for (var i = 0; i < entries.length; i++) {
      (result[_root(i)] ??= []).add(entries[i]);
    }
    return result.values;
  }
}

class _InkRegion {
  _InkRegion(this.object, this.polygon) {
    display = inkDisplaySamples(object);
    page = [
      for (final sample in display) objectToPage(object, sample.point.offset),
    ];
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
  final List<Offset> polygon;
  late final List<Offset> page;
  late final bool verticallyReachable = reaches(
    Offset(0, bounds.height * _rowVerticalCompletionRatio),
  );

  bool reaches(Offset delta) =>
      page.every((p) => _inside(p - delta, p + delta, polygon) != null);

  bool enclosed(double inset) =>
      page.every((p) => _inside(p, p, polygon, inset: inset) != null);

  late final double nibWidth;
  double length = 0, covered = 0;
  Offset weightedCenter = Offset.zero;
  late final Rect bounds = objectBounds(object);
  List<double> get modelBounds => [
    bounds.left,
    bounds.top,
    bounds.right,
    bounds.bottom,
  ];

  Map<String, dynamic> modelInput({
    required bool clipped,
    required List<double> motion,
  }) => {
    'id': object.id,
    'length': length,
    'covered': covered,
    'bounds': modelBounds,
    'clipped': clipped,
    'turn': rangeTurnGeometry(page, polygon),
    'vertical_reachable': verticallyReachable,
    'member_motion': motion,
  };

  late final Float64List _matrix = _pageTransform(object);
  static const samplesPerPiece = 16;
  late final List<(Rect, Path)> pieces = [
    for (final path in buildInkOutlinePieces(
      display,
      object.brushPreset,
      samplesPerPiece: samplesPerPiece,
    ))
      (() {
        final page = path.transform(_matrix);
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
        return [
          for (final path in buildInkOutlinePieces(
            display.sublist(start == 0 ? 0 : start - 1, end),
            object.brushPreset,
            samplesPerPiece: 1,
          ))
            path.transform(_matrix).getBounds().inflate(1e-6),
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
        return [
          for (final path in start == 0 ? paths : paths.skip(1))
            (() {
              final page = path.transform(_matrix);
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
  final fragments = <NoteObject>[];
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
      if (!discard) {
        // These are rendered centerline samples. Smoothing them again would
        // move the protected remainder.
        fragments.add(
          inkFragment(
            object,
            current.map((s) => s.point).toList(),
            first: fragments.isEmpty,
            smoothing: 0,
          ),
        );
      }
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
    final cut = _inside(entry.page[i - 1], entry.page[i], polygon);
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
  return fragments;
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
    final points = e.page;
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
