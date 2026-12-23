part of '../scribble_eraser.dart';

enum _LargeSweepKind { area, row, matrixEquation }

/// Broad footprints and long row-wide sweeps are measured against nearby
/// handwriting. Both require several actual passes; a narrow diagonal
/// remains precise even when its bounding box is wide.
({double glyphScale, _LargeSweepKind kind})? _classifyLargeSweep(
  List<Offset> trace,
  Rect region,
  double area,
  List<NoteObject> nearby,
) {
  const minimumPasses = 4;
  if (trace.length < 2 * minimumPasses + 1) return null;
  final sizes = [for (final object in nearby) objectBounds(object).longestSide]
    ..sort();
  final scale = sizes[sizes.length ~/ 2];
  if (scale <= 0 ||
      region.longestSide < 7 * scale ||
      area < 11.3 * scale * scale) {
    return null;
  }

  final motion = estimateScribbleMotionAxis(trace);
  final horizontal = region.width >= region.height;
  final defaultAxis = horizontal ? const Offset(1, 0) : const Offset(0, 1);
  final axis = motion != null && motion.concentration >= .75
      ? motion.axis
      : defaultAxis;
  double project(Offset point) => point.dx * axis.dx + point.dy * axis.dy;
  double across(Offset point) => cross(axis, point);

  var minimum = project(trace.first), maximum = minimum;
  var crossMinimum = across(trace.first), crossMaximum = crossMinimum;
  for (final point in trace.skip(1)) {
    final position = project(point), normal = across(point);
    minimum = math.min(minimum, position);
    maximum = math.max(maximum, position);
    crossMinimum = math.min(crossMinimum, normal);
    crossMaximum = math.max(crossMaximum, normal);
  }
  final passSpan = maximum - minimum;
  final thickness = crossMaximum - crossMinimum;
  final coversArea =
      region.shortestSide >= 3.4 * scale &&
      passSpan >= 7 * scale &&
      thickness >= 3 * scale &&
      area >= 16 * scale * scale;
  // A row-wide scribble over many glyphs is also a block-scale action even
  // when it only needs to travel across the middle of the row. A shorter
  // sweep needs more transverse coverage, especially if the passes fan out.
  final coversRow =
      motion != null &&
      axis.dy.abs() <= .35 &&
      ((motion.concentration >= .90 &&
              passSpan >= 12 * scale &&
              thickness >= .75 * scale &&
              area >= 12 * scale * scale) ||
          (passSpan >= 10 * scale &&
              thickness >= 1.15 * scale &&
              area >= 11.5 * scale * scale &&
              (motion.concentration >= .90 ||
                  (motion.concentration >= .85 && thickness >= 2.5 * scale))));
  // A compact equation with a matrix can have a large footprint relative to
  // its number of columns. It needs structural proof before whole deletion.
  final couldCoverMatrix =
      motion != null &&
      motion.concentration >= .94 &&
      axis.dy.abs() <= .35 &&
      passSpan >= 7 * scale &&
      thickness >= 1.9 * scale;
  if (!(coversArea || coversRow || couldCoverMatrix)) return null;
  // The gesture can move across the page in successive local passes.
  // Count multi-character passes without requiring each to cross half
  // of the entire selection, while the cross-axis/area gates stay intact.
  const maxPassThresholdInGlyphs = 4.0;
  final minimumPassSpan = math.min(
    .45 * passSpan,
    maxPassThresholdInGlyphs * scale,
  );
  var low = project(trace.first), high = low;
  var direction = 0, passes = 0;
  for (final point in trace.skip(1)) {
    final value = project(point);
    if (direction >= 0) high = math.max(high, value);
    if (direction <= 0) low = math.min(low, value);
    if (direction <= 0 && value - low >= minimumPassSpan) {
      high = value;
      direction = 1;
      passes++;
    } else if (direction >= 0 && high - value >= minimumPassSpan) {
      low = value;
      direction = -1;
      passes++;
    }
    if (passes >= minimumPasses) {
      final kind = coversArea
          ? _LargeSweepKind.area
          : coversRow
          ? _LargeSweepKind.row
          : _LargeSweepKind.matrixEquation;
      return (glyphScale: scale, kind: kind);
    }
  }
  return null;
}

class _SweepBlock {
  _SweepBlock(this.block, this.scale);
  final ContentBlock block;
  final double scale;
  Rect get bounds => block.bounds;
}

/// Filled bands between actual adjacent passes in the motion frame. Their
/// repeated travel interval is the intersection along the motion axis; the
/// area between those passes is filled across it. A long connector contributes
/// only where the previous/next local pass also traveled, never the full gap.
class _RepeatedSweepSupport {
  _RepeatedSweepSupport(this.axis, this.windows, this.supportHull);
  final Offset axis;
  final List<Rect> windows;
  final List<Offset> supportHull;

  Offset project(Offset p) =>
      Offset(p.dx * axis.dx + p.dy * axis.dy, cross(axis, p));

  bool independentMiddle(Rect bounds, GeometryWorkBudget budget) {
    budget.take(8 * windows.length + 16 + 4 * supportHull.length);
    // A whole intrinsic block spanning both patches keeps its internal gap.
    // Projecting the outer box is conservative for every member of that block.
    final box = boundsOfPoints([
      project(bounds.topLeft),
      project(bounds.topRight),
      project(bounds.bottomRight),
      project(bounds.bottomLeft),
    ]);
    for (final window in windows) {
      final across = window.bottom >= box.top && window.top <= box.bottom;
      final along = window.right >= box.left && window.left <= box.right;
      if (across && along) return false;
    }
    // Being between actual support patches is independent of their relative
    // direction. All four corners must lie inside their conservative hull;
    // exterior fringe cannot acquire this independent-middle protection.
    return supportHull.length >= 3 &&
        [
          box.topLeft,
          box.topRight,
          box.bottomRight,
          box.bottomLeft,
        ].every((p) => _inside(p, p, supportHull) != null);
  }
}

_RepeatedSweepSupport? _repeatedSweepSupport(
  List<Offset> trace,
  double scale,
  GeometryWorkBudget budget,
) {
  // Motion, projection, extrema, turns, pass bounds and adjacent intersections.
  // Every original point participates in at most two neighboring pass bounds.
  budget.take(16 * trace.length + 8);
  final motion = estimateScribbleMotionAxis(trace);
  if (motion == null || motion.concentration < .75 || scale <= 0) return null;
  return _sweepSupportAlongAxis(trace, scale, motion.axis, budget);
}

// Caller reserves the full 16*N+8 motion/projection work before this pass.
_RepeatedSweepSupport? _sweepSupportAlongAxis(
  List<Offset> trace,
  double scale,
  Offset axis,
  GeometryWorkBudget budget,
) {
  final points = <Offset>[];
  for (final p in trace) {
    final projected = Offset(p.dx * axis.dx + p.dy * axis.dy, cross(axis, p));
    if (points.isEmpty || projected != points.last) points.add(projected);
  }
  if (points.length < 2) return null;
  var minimum = points.first.dx, maximum = minimum;
  for (final p in points) {
    minimum = math.min(minimum, p.dx);
    maximum = math.max(maximum, p.dx);
  }
  final amplitude = math.min(.45 * (maximum - minimum), 4 * scale);
  if (!amplitude.isFinite || amplitude <= 0) return null;
  // Short normal turns stay in their pass pair. A continuous normal transfer
  // spanning a qualified-pass amplitude separates patches, even when the next
  // local pass continues in the same along-axis direction. Analyze original
  // segments as runs so collinear event subdivision cannot change the split.
  budget.take(8 * points.length);
  final chunks = _supportChunks(points, amplitude);
  final windows = <Rect>[];
  for (final points in chunks) {
    var low = 0, high = 0, direction = 0;
    final turns = <int>[0];
    for (var i = 1; i < points.length; i++) {
      final value = points[i].dx;
      if (direction <= 0 && value <= points[low].dx) low = i;
      if (direction >= 0 && value >= points[high].dx) high = i;
      if (direction <= 0 && value - points[low].dx >= amplitude) {
        if (direction < 0) turns.add(low);
        direction = 1;
        high = i;
      } else if (direction >= 0 && points[high].dx - value >= amplitude) {
        if (direction > 0) turns.add(high);
        direction = -1;
        low = i;
      }
    }
    if (turns.last != points.length - 1) turns.add(points.length - 1);
    Rect? previous;
    for (var i = 1; i < turns.length; i++) {
      final box = boundsOfPoints(points.getRange(turns[i - 1], turns[i] + 1));
      // A transfer predominantly across the pass axis connects separate
      // patches; it cannot fill the normal gap as another repeated sweep.
      if (box.width < amplitude - 1e-9 || box.height > box.width) {
        previous = null;
        continue;
      }
      final current = box.inflate(.80 * scale);
      if (previous != null) {
        final overlap = Rect.fromLTRB(
          math.max(previous.left, current.left),
          math.min(previous.top, current.top),
          math.min(previous.right, current.right),
          math.max(previous.bottom, current.bottom),
        );
        if (!overlap.isEmpty) windows.add(overlap);
      }
      previous = current;
    }
  }
  if (windows.isEmpty) return null;
  final count = 4 * windows.length;
  budget.take(count * (count.bitLength + 6));
  final supportHull = _hull([
    for (final window in windows) ...[
      window.topLeft,
      window.topRight,
      window.bottomRight,
      window.bottomLeft,
    ],
  ]);
  // _hull is inscribed if its existing caps apply, which can only make this
  // positive interior proof more conservative. No absence proof uses it.
  return _RepeatedSweepSupport(axis, windows, supportHull);
}

List<List<Offset>> _supportChunks(List<Offset> points, double amplitude) {
  final result = <List<Offset>>[];
  var start = 0, i = 1;
  while (i < points.length) {
    final d = points[i] - points[i - 1];
    if (d.dy.abs() <= d.dx.abs()) {
      i++;
      continue;
    }
    final first = i - 1;
    var end = i, lastNormal = first;
    var low = points[first].dy, high = low;
    var alongLow = points[first].dx, alongHigh = alongLow;
    while (end < points.length) {
      final step = points[end] - points[end - 1];
      final normalStep = step.dy.abs() > step.dx.abs();
      final nextLow = math.min(alongLow, points[end].dx);
      final nextHigh = math.max(alongHigh, points[end].dx);
      // Minor tangential tremor does not split a normal transfer. A genuine
      // along-axis pass ends it at the last normal segment, not at an event
      // count or at a resampling-dependent lookahead point.
      if (!normalStep && nextHigh - nextLow >= amplitude) break;
      alongLow = nextLow;
      alongHigh = nextHigh;
      low = math.min(low, points[end].dy);
      high = math.max(high, points[end].dy);
      if (normalStep) lastNormal = end;
      end++;
    }
    final last = lastNormal;
    if (high - low >= amplitude) {
      if (first > start) result.add(points.sublist(start, first + 1));
      start = last;
    }
    i = end;
  }
  if (start < points.length - 1) result.add(points.sublist(start));
  return result;
}

bool _supportWindowsConnected(List<Rect> windows, GeometryWorkBudget budget) {
  if (windows.length < 2) return true;
  bool touches(Rect a, Rect b) =>
      a.right >= b.left &&
      a.left <= b.right &&
      a.bottom >= b.top &&
      a.top <= b.bottom;
  budget.take(4 * windows.length);
  var chain = true;
  for (var i = 1; i < windows.length; i++) {
    if (!touches(windows[i - 1], windows[i])) {
      chain = false;
      break;
    }
  }
  if (chain) return true;
  final remaining = {for (var i = 1; i < windows.length; i++) i};
  final pending = [0];
  for (var head = 0; head < pending.length && remaining.isNotEmpty; head++) {
    budget.take(8 * remaining.length);
    for (final i in remaining.toList()) {
      if (touches(windows[pending[head]], windows[i])) {
        pending.add(i);
        remaining.remove(i);
      }
    }
  }
  return remaining.isEmpty;
}

/// Independent content is protected even when a long transfer prevents the
/// full gesture from entering the large-sweep branch. Two orthogonal frames
/// find actual repeated patches without requiring global directional purity.
/// This only preserves existing objects; local clipping elsewhere stays intact.
Set<String>? _narrowPatchProtectedMembers(
  Iterable<NoteObject> source,
  List<Offset> trace,
  Rect region,
  List<NoteObject> nearby,
  Set<String> originalWhole,
  GeometryWorkBudget budget,
) {
  // Two separate two-pass patches need at least three samples each.
  if (trace.length < 6 || nearby.isEmpty) return {};
  budget.take(nearby.length * (nearby.length.bitLength + 1) + trace.length);
  final sizes = [for (final o in nearby) objectBounds(o).longestSide]..sort();
  final scale = sizes[sizes.length ~/ 2];
  if (scale <= 0) return {};
  final motion = estimateScribbleMotionAxis(trace);
  if (motion == null) return {};
  final axis = motion.axis;
  budget.take(16 * trace.length + 8);
  final first = _sweepSupportAlongAxis(trace, scale, axis, budget);
  budget.take(16 * trace.length + 8);
  final second = _sweepSupportAlongAxis(
    trace,
    scale,
    Offset(-axis.dy, axis.dx),
    budget,
  );
  final windows = [
    if (first != null) ...first.windows,
    if (second != null)
      for (final b in second.windows)
        Rect.fromLTRB(-b.bottom, b.left, -b.top, b.right),
  ];
  if (_supportWindowsConnected(windows, budget)) return {};
  final count = 4 * windows.length;
  budget.take(count * (count.bitLength + 6));
  final support = _RepeatedSweepSupport(
    axis,
    windows,
    _hull([
      for (final b in windows) ...[
        b.topLeft,
        b.topRight,
        b.bottomRight,
        b.bottomLeft,
      ],
    ]),
  );
  final context = prepareMemberContext(source.toList(), region: region);
  if (context == null) return null;
  final partition = _prepareOwnership(context, budget);
  final blocks = <_SweepBlock>[], middle = <_SweepBlock>[];
  for (final block in partition.blocks) {
    final core = block.bodies.isEmpty ? block.members : block.bodies;
    budget.take(block.members.length + core.length * core.length.bitLength);
    final scales = [for (final id in core) partition.localScales[id]!]..sort();
    final localScale = scales[scales.length ~/ 2];
    if (!region.inflate(localScale).overlaps(block.bounds.inflate(1e-8))) {
      continue;
    }
    final candidate = _SweepBlock(block, localScale);
    blocks.add(candidate);
    if (block.bodies.isNotEmpty &&
        block.bounds.longestSide >= .35 * scale &&
        support.independentMiddle(block.bounds, budget)) {
      middle.add(candidate);
    }
  }
  if (middle.isEmpty) return {};
  budget.take(8 * context.geometry.length + middle.length);
  final middleMembers = {for (final b in middle) ...b.block.members};
  final directBodies = {
    for (final id in originalWhole)
      if (partition.roles[id] == 'body' && !middleMembers.contains(id)) id,
  };
  return {
    for (final b in middle)
      if (!_belongsToSupportedRow(b, blocks, directBodies, budget))
        ...b.block.members,
  };
}

Set<String> _selectLargeSweepBlocks(
  MemberContext context,
  ContentPartition partition,
  List<Offset> trace,
  List<Offset> hull,
  Rect region,
  SpatialIndex search,
  double glyphScale,
  bool isRow,
  GeometryWorkBudget budget,
  List<NoteObject> sourceObjects,
) {
  bool centerFollowsTrace(String id, double radius) {
    final center = partition.bodyCenters[id]!;
    budget.take(trace.length);
    for (var i = 1; i < trace.length; i++) {
      if (distanceToSegment(center, trace[i - 1], trace[i]) <= radius) {
        return true;
      }
    }
    return false;
  }

  final passEnvelopes = <double, List<List<Offset>>?>{};
  final selected = <String>{};
  final middleBlocks = <_SweepBlock>[];
  final repeatedSupport = _repeatedSweepSupport(trace, glyphScale, budget);
  final bodyAnchors = <_SweepBlock>[];
  final nearbyBlocks = <_SweepBlock>[];
  for (final block in partition.blocks) {
    budget.take(block.members.length);
    final core = block.bodies.isEmpty ? block.members : block.bodies;
    final scales = [for (final id in core) partition.localScales[id]!]..sort();
    budget.take(scales.length * scales.length.bitLength);
    final scale = scales[scales.length ~/ 2];
    if (!region.inflate(scale).overlaps(block.bounds.inflate(1e-8))) continue;
    final candidate = _SweepBlock(block, scale);
    nearbyBlocks.add(candidate);
    if (!region.overlaps(block.bounds.inflate(1e-8))) continue;
    // An isolated speck can size itself as a local body. Independent content
    // also needs the existing .35-body-extent proof at the surrounding glyph
    // scale; ambiguous point-sized debris keeps the large-area cleanup.
    if (block.bodies.isNotEmpty &&
        block.bounds.longestSide >= .35 * glyphScale &&
        repeatedSupport != null &&
        repeatedSupport.independentMiddle(block.bounds, budget)) {
      middleBlocks.add(candidate);
    }

    var length = 0.0, covered = 0.0, strongestMember = 0.0;
    final bodyVotes = <String, double>{};
    for (final id in core) {
      final points = context.geometry[id]!;
      final measured = _measureBlockCoverage(points, hull, budget);
      final memberLength = measured.length == 0
          ? math.max(1, .05 * scale)
          : measured.length;
      final memberCovered = measured.length == 0
          ? measured.covered * memberLength
          : measured.covered;
      length += memberLength;
      covered += memberCovered;
      final memberCoverage = memberCovered / memberLength;
      strongestMember = math.max(strongestMember, memberCoverage);
      final localScale = partition.localScales[id]!;
      if (block.bodies.isNotEmpty &&
          (memberCoverage >= .65 ||
              (memberCoverage >= .08 &&
                  centerFollowsTrace(id, .80 * localScale)))) {
        bodyVotes[id] = memberCoverage;
      }
    }
    final body = block.bodies.isNotEmpty;
    final majoritySwept = bodyVotes.length * 2 > core.length;
    // A gap between passes can miss several pieces of a tight row grouping.
    // Require two genuine votes, and proximity for every unswept body.
    final bracketedByTrace =
        bodyVotes.length >= 2 &&
        bodyVotes.length * 2 == core.length &&
        core.every(
          (id) =>
              bodyVotes.containsKey(id) ||
              centerFollowsTrace(id, .72 * partition.localScales[id]!),
        );

    final wholeBlockCovered =
        (majoritySwept || bracketedByTrace) &&
        covered >= .18 * length &&
        strongestMember >= .20;
    // A global hull can fill a deliberate indentation between long sweeps.
    // Check only proposed multi-body expansion; isolated marks keep their
    // original ownership. Existing near-trace contact avoids this extra work.
    if (block.bodies.length > 1 &&
        (wholeBlockCovered || bodyVotes.isNotEmpty) &&
        !core.any(
          (id) => centerFollowsTrace(
            id,
            .80 * math.max(glyphScale, partition.localScales[id]!),
          ),
        )) {
      final envelopes = passEnvelopes.putIfAbsent(
        scale,
        () => _adjacentPassEnvelopes(trace, scale, budget),
      );
      if (envelopes != null &&
          !_hasPassEnvelopeSupport(
            block.members,
            context.geometry,
            envelopes,
            budget,
          )) {
        continue;
      }
    }
    if (!body) {
      if (covered >= .50 * length) selected.addAll(block.members);
    } else if (wholeBlockCovered &&
        // A row block can include the next formula or an untouched suffix.
        // Its swept majority cannot own bodies beyond the horizontal reach.
        (!isRow ||
            core.every((id) {
              final x = partition.bodyCenters[id]!.dx;
              return x >= region.left && x <= region.right;
            })) &&
        (covered >= .55 * length ||
            core.every(
              (id) =>
                  bodyVotes.containsKey(id) ||
                  centerFollowsTrace(id, .72 * partition.localScales[id]!),
            ))) {
      selected.addAll(block.members);
      if (scale > 0) bodyAnchors.add(candidate);
    } else if (bodyVotes.isNotEmpty) {
      // A row grouping can bridge two separate formulas. Give only strongly
      // swept bodies their own selection; attached marks must prefer one of
      // those bodies over every surviving body in the original block.
      final ownedBodies = {
        for (final vote in bodyVotes.entries)
          if (wholeBlockCovered || vote.value >= .55) vote.key,
      };
      selected.addAll(ownedBodies);
      if (ownedBodies.isEmpty) continue;
      for (final id in block.members) {
        if (partition.roles[id] != 'mark') continue;
        final points = context.geometry[id]!;
        var ownedDistance = double.infinity, otherDistance = double.infinity;
        for (final bodyId in core) {
          final distance = memberCenterlineGap(
            points,
            context.geometry[bodyId]!,
            budget,
          );
          if (ownedBodies.contains(bodyId)) {
            ownedDistance = math.min(ownedDistance, distance);
          } else {
            otherDistance = math.min(otherDistance, distance);
          }
        }
        final localScale = partition.localScales[id]!;
        if (ownedDistance <= .65 * localScale &&
            ownedDistance + .12 * localScale < otherDistance) {
          selected.add(id);
        }
      }
    }
  }

  // Fine blocks need not be independent content: aligned neighboring pieces
  // may be a subscript or a word fragment. Reuse the original paired-row
  // geometry, taking only frozen original proposals as direct row evidence.
  final independentMembers = <String>{};
  if (middleBlocks.isNotEmpty) {
    // The disjoint partition bounds each member traversal by geometry.length:
    // gap set, direct set, two removals, and anchor filtering. Reserve these
    // before constructing/publishing any ownership proposal.
    budget.take(
      5 * context.geometry.length + bodyAnchors.length + middleBlocks.length,
    );
    final middleMembers = {for (final b in middleBlocks) ...b.block.members};
    final directBodies = {
      for (final id in selected)
        if (partition.roles[id] == 'body' && !middleMembers.contains(id)) id,
    };
    for (final block in middleBlocks) {
      if (!_belongsToSupportedRow(block, nearbyBlocks, directBodies, budget)) {
        independentMembers.addAll(block.block.members);
      }
    }
    selected.removeAll(independentMembers);
    // A preserved block is not evidence for completing another symbol. The
    // attachment snapshot above precedes all inferred completion proposals.
    bodyAnchors.removeWhere(
      (anchor) => anchor.block.members.any(independentMembers.contains),
    );
  }

  if (isRow) {
    selected.addAll(
      _completeLongRowSymbols(
        context,
        partition,
        search,
        hull,
        region,
        glyphScale,
        nearbyBlocks,
        bodyAnchors,
        selected,
      ),
    );
  }
  selected.addAll(
    _completeLargePrefixSymbols(
      context,
      partition,
      search,
      trace,
      region,
      glyphScale,
      bodyAnchors,
      nearbyBlocks,
      selected,
    ),
  );

  // Two swept blocks on the same row can own compact marks within that row,
  // including those just outside the gesture. This is a bounded one-pass
  // completion; an inferred mark cannot pull another line into the scope.
  Map<String, NoteObject>? rowSourceObjects;
  final nibContacts = <String, bool>{};
  bool nibTouchesTrace(String id) => nibContacts.putIfAbsent(id, () {
    if (rowSourceObjects == null) {
      budget.take(context.source.length);
      rowSourceObjects = {
        for (final object in context.source) object.id: object,
      };
    }
    return boundedNibTouchesTrace(
      rowSourceObjects![id]!,
      context.geometry[id]!,
      trace,
      budget,
    );
  });
  final rowBands = <(Rect, Rect, double)>[];
  for (final (index, first) in bodyAnchors.indexed) {
    for (final second in bodyAnchors.skip(index + 1)) {
      budget.take(1);
      final a = first.bounds, b = second.bounds;
      final scale = math.min(first.scale, second.scale);
      final sharedHeight =
          math.min(a.bottom, b.bottom) - math.max(a.top, b.top);
      final gap = math.max(a.left, b.left) - math.min(a.right, b.right);
      if (sharedHeight <= 0 ||
          sharedHeight < .50 * math.min(a.height, b.height) ||
          gap > 1.65 * scale) {
        continue;
      }
      final band = a.expandToInclude(b);
      rowBands.add((
        Rect.fromLTRB(
          band.left - .70 * scale,
          band.top - .20 * scale,
          band.right + .70 * scale,
          band.bottom + .20 * scale,
        ),
        Rect.fromLTRB(
          band.left,
          math.max(a.top, b.top) - .20 * scale,
          band.right,
          math.min(a.bottom, b.bottom) + .20 * scale,
        ),
        (first.scale + second.scale) / 2,
      ));
    }
  }
  for (final candidate in nearbyBlocks) {
    final block = candidate.block;
    if (block.kind == 'structure' || selected.contains(block.members.first)) {
      continue;
    }
    final bounds = candidate.bounds;
    for (final (band, sharedBand, scale) in rowBands) {
      budget.take(1);
      if (bounds.longestSide > .55 * scale ||
          bounds.left < band.left ||
          bounds.right > band.right ||
          bounds.top < band.top ||
          bounds.bottom > band.bottom) {
        continue;
      }
      // An isolated mark needs the height shared by both supporting blocks.
      // Actual nib contact preserves directly swept superscripts. Existing
      // body ownership is independent of this extra mark-completion check.
      if (block.bodies.isEmpty &&
          (bounds.top < sharedBand.top || bounds.bottom > sharedBand.bottom) &&
          !block.members.any(nibTouchesTrace)) {
        continue;
      }
      // The paired row, not raw hull dilation, grants the extension. A
      // compact exponent can sit roughly one local character above the sweep.
      final maximumReach = 1.25 * scale;
      budget.take(2 * hull.length);
      if (_inside(bounds.topLeft, bounds.topLeft, hull, inset: -maximumReach) ==
              null ||
          _inside(
                bounds.bottomRight,
                bounds.bottomRight,
                hull,
                inset: -maximumReach,
              ) ==
              null) {
        continue;
      }

      for (final id in block.members) {
        if (!_hasCompetingRetainedRow(
          context,
          partition,
          search,
          id,
          selected,
          hull,
          scale,
          budget,
          proposed: block.members,
        )) {
          selected.add(id);
        }
      }
      break;
    }
  }
  _completeStructuralCaps(
    context,
    nearbyBlocks,
    hull,
    glyphScale,
    budget,
    selected,
  );
  selected.addAll({
    ..._completeStackedSummationLimits(
      context,
      partition,
      search,
      hull,
      glyphScale,
      selected,
    ),
    if (!isRow) ...{
      ..._completeGrazedCrossbars(
        context,
        partition,
        nearbyBlocks,
        search,
        hull,
        glyphScale,
        selected,
      ),
      ..._completeEnclosedMarks(
        context,
        partition,
        nearbyBlocks,
        search,
        hull,
        glyphScale,
        selected,
      ),
      ..._completeDashedBoundaries(
        context,
        partition,
        nearbyBlocks,
        search,
        hull,
        glyphScale,
        selected,
      ),
    },
  });
  selected.addAll(
    _completeOwnedMatrixFences(
      context,
      partition,
      nearbyBlocks,
      search,
      hull,
      region,
      glyphScale,
      selected,
      budget,
      sourceObjects,
    ),
  );
  // Later symbol completion cannot re-add a protected middle member.
  selected.removeAll(independentMembers);
  final structureDecision = _largeStructureDecisions(
    context,
    partition,
    search,
    nearbyBlocks,
    glyphScale,
    selected,
    sourceObjects,
    budget,
    hull,
    region,
    independentMembers,
  );
  selected.addAll(structureDecision.whole);
  selected.removeAll(structureDecision.shared);

  return selected;
}

/// A one-hop row relationship, using the same alignment and gap as the
/// existing paired-row completion. A nearer surviving row competes; inferred
/// pieces never become anchors for an outward chain.
bool _belongsToSupportedRow(
  _SweepBlock candidate,
  List<_SweepBlock> blocks,
  Set<String> directBodies,
  GeometryWorkBudget budget,
) {
  var ownedGap = double.infinity, keptGap = double.infinity;
  var ambiguityMargin = 0.0;
  for (final peer in blocks) {
    budget.take(1 + peer.block.bodies.length);
    if (identical(candidate, peer) || peer.block.bodies.isEmpty) continue;
    final a = candidate.bounds, b = peer.bounds;
    final scale = math.min(candidate.scale, peer.scale);
    final overlap = math.min(a.bottom, b.bottom) - math.max(a.top, b.top);
    final gap = math.max(
      0.0,
      math.max(a.left, b.left) - math.min(a.right, b.right),
    );
    if (overlap <= 0 ||
        overlap < .50 * math.min(a.height, b.height) ||
        gap > 1.65 * scale) {
      continue;
    }
    if (peer.block.bodies.every(directBodies.contains)) {
      if (gap < ownedGap) {
        ownedGap = gap;
        ambiguityMargin = .12 * scale;
      }
    } else {
      keptGap = math.min(keptGap, gap);
    }
  }
  return ownedGap.isFinite && keptGap > ownedGap + ambiguityMargin;
}

({double length, double covered}) _measureBlockCoverage(
  List<Offset> points,
  List<Offset> hull,
  GeometryWorkBudget budget,
) {
  budget.take(points.length * hull.length);
  var length = 0.0, covered = 0.0;
  for (var i = 1; i < points.length; i++) {
    final segmentLength = (points[i] - points[i - 1]).distance;
    if (segmentLength == 0) continue;
    length += segmentLength;
    final cut = _inside(points[i - 1], points[i], hull);
    if (cut != null) covered += segmentLength * (cut.$2 - cut.$1);
  }
  if (length == 0 && _inside(points.first, points.first, hull) != null) {
    covered = 1;
  }
  return (length: length, covered: covered);
}

/// Use the existing geometric attachment rules on firmly swept members of a
/// long row. These rules complete whole marks and never inspect nib contact.
Set<String> _completeLongRowSymbols(
  MemberContext context,
  ContentPartition partition,
  SpatialIndex search,
  List<Offset> hull,
  Rect region,
  double glyphScale,
  List<_SweepBlock> nearbyBlocks,
  List<_SweepBlock> bodyAnchors,
  Set<String> selected,
) {
  // One short-mark pass and the three independent symbol checks share a cap.
  final work = GeometryWorkBudget(
    limit: 3 * _DirectContactBudget.maxComparisons,
  );
  try {
    final directlySwept = <String>{};
    for (final id in selected) {
      final measured = _measureBlockCoverage(context.geometry[id]!, hull, work);
      if (measured.length == 0
          ? measured.covered == 1
          : measured.covered >= .65 * measured.length) {
        directlySwept.add(id);
      }
    }
    bool hasSweptParallelMark(Rect mark) {
      if (mark.width <= 0 || mark.width < 3 * mark.height) return false;
      for (final other in search.query(mark.inflate(.70 * glyphScale))) {
        work.take(1);
        if (!directlySwept.contains(other) ||
            partition.roles[other] != 'mark') {
          continue;
        }
        final points = context.geometry[other]!;
        work.take(points.length);
        final peer = boundsOfPoints(points);
        final smallerWidth = math.min(mark.width, peer.width);
        final overlap =
            math.min(mark.right, peer.right) - math.max(mark.left, peer.left);
        final separation =
            math.max(mark.top, peer.top) - math.min(mark.bottom, peer.bottom);
        if (peer.width >= 3 * peer.height &&
            math.max(mark.width, peer.width) <= 1.6 * smallerWidth &&
            overlap >= .70 * smallerWidth &&
            separation > 0 &&
            separation <= .70 * glyphScale) {
          return true;
        }
      }
      return false;
    }

    final rowMarks = <String>{};
    for (final candidate in nearbyBlocks) {
      for (final id in candidate.block.members) {
        if (selected.contains(id) || partition.roles[id] != 'mark') continue;
        final points = context.geometry[id]!;
        work.take(points.length);
        final bounds = boundsOfPoints(points);
        if (bounds.longestSide > .90 * glyphScale) continue;
        final reach = .15 * glyphScale;
        final center = bounds.center;
        work.take(hull.length);
        if (_inside(center, center, hull, inset: -reach) == null) continue;
        work.take(bodyAnchors.length);
        final nearOwnedBody = bodyAnchors.any(
          (anchor) => anchor.bounds.inflate(.35 * glyphScale).contains(center),
        );
        final measured = _measureBlockCoverage(points, hull, work);
        if (measured.covered <= 0 || measured.covered < .06 * measured.length) {
          continue;
        }
        // A wholly swept short bar may be separated from nearby bodies.
        // Its matched companion (for example in =) can still own the pair.
        if (nearOwnedBody ||
            (measured.covered >= .97 * measured.length &&
                hasSweptParallelMark(bounds))) {
          rowMarks.add(id);
        }
      }
    }
    final upperMembers = recallUpperRowMembers(
      context,
      search,
      directlySwept,
      selected,
      hull,
      region,
      work,
    );

    final stemDots = recallDetachedStemDots(
      context,
      search,
      directlySwept,
      hull,
      work,
    );
    final completed = {
      ...rowMarks,
      ...stemDots,
      ...upperMembers,
      ...recallThreeMarkSymbols(
        context,
        partition,
        search,
        directlySwept,
        hull,
        work,
      ),
    };
    final signs = {
      for (final id in selected.followedBy(upperMembers))
        if (partition.roles[id] == 'mark') id,
    };
    if (signs.isNotEmpty) {
      try {
        completed.addAll(
          recallUpperRowMembers(
            context,
            search,
            directlySwept,
            {...selected, ...completed},
            hull,
            region,
            GeometryWorkBudget(limit: _DirectContactBudget.maxComparisons),
            signedExponentMarkers: signs,
          ),
        );
      } on GeometryWorkBudgetExceeded {
        // The independent compound-symbol check does not veto basic results.
      }
    }

    // Detached-stem recall has already checked competing surviving centerlines.
    // A weaker row-bbox veto must not overrule that independent ownership proof.
    return completed
        .where(
          (id) =>
              stemDots.contains(id) ||
              !_hasCompetingRetainedRow(
                context,
                partition,
                search,
                id,
                directlySwept,
                hull,
                glyphScale,
                work,
                proposed: completed,
              ),
        )
        .toSet();
  } on GeometryWorkBudgetExceeded {
    return {};
  }
}

/// A compact prefix such as ∴ can sit just left of a fully owned row. Two
/// marks must be close to the actual red passes; the third remains bounded
/// by the symbol, its row, and the scale of the swept handwriting.
Set<String> _completeLargePrefixSymbols(
  MemberContext context,
  ContentPartition partition,
  SpatialIndex search,
  List<Offset> trace,
  Rect region,
  double glyphScale,
  List<_SweepBlock> bodyAnchors,
  List<_SweepBlock> nearbyBlocks,
  Set<String> selected,
) {
  if (bodyAnchors.isEmpty) return {};
  final work = GeometryWorkBudget(limit: _DirectContactBudget.maxComparisons);
  final regionWithMargin = region.inflate(glyphScale);
  final distances = <String, double>{};
  final bodyBands = <_SweepBlock, Rect>{};
  Rect bodyBand(_SweepBlock row) => bodyBands.putIfAbsent(row, () {
    Rect? band;
    for (final id in row.block.bodies) {
      final points = context.geometry[id]!;
      work.take(points.length);
      final bounds = boundsOfPoints(points);
      band = band?.expandToInclude(bounds) ?? bounds;
    }
    return band!;
  });
  double traceDistance(String id) => distances.putIfAbsent(id, () {
    final center = partition.bodyCenters[id]!;
    work.take(trace.length);
    var distance = double.infinity;
    for (var i = 1; i < trace.length; i++) {
      distance = math.min(
        distance,
        distanceToSegment(center, trace[i - 1], trace[i]),
      );
    }
    return distance;
  });
  try {
    final baseMarks = <String>{};
    for (final id in search.query(regionWithMargin)) {
      work.take(1);
      if (partition.roles[id] == 'mark' && partition.localScales[id]! > 0) {
        baseMarks.add(id);
      }
    }
    final symbols = isolatedThreeMarkSymbols(
      context,
      partition,
      search,
      baseMarks,
      work,
      maxBaseSkew: .30,
      maxSeparationInPageUnits: 1.45 * glyphScale,
      accept: (symbol, footprint, separation) {
        final members = [symbol.left, symbol.right, symbol.apex];
        if (members.every(selected.contains)) return false;
        if (separation > 1.25 * glyphScale &&
            members.where(selected.contains).length < 2) {
          return false;
        }
        final maxReach = math.min(1.65 * separation, 1.25 * glyphScale);
        var nearPasses = 0;
        for (final id in members) {
          final distance = traceDistance(id);
          if (distance > maxReach) return false;
          if (distance <= .65 * separation) nearPasses++;
        }
        if (nearPasses < 2) return false;
        final centerY = footprint.center.dy;
        bool sameBand(Rect band) =>
            band.top <= centerY && band.bottom >= centerY;
        var ownedGap = double.infinity;
        for (final row in bodyAnchors) {
          work.take(1);
          // A mark tentatively attached to a body block cannot set the
          // prefix boundary of its own symbol.
          final band = bodyBand(row);
          final rightGap = band.left - footprint.right;
          if (sameBand(band) &&
              rightGap >= -glyphScale * .20 &&
              rightGap <= 3 * separation) {
            ownedGap = math.min(ownedGap, math.max(0, rightGap));
          }
        }
        if (!ownedGap.isFinite) return false;
        final competingReach = ownedGap + .12 * glyphScale;
        for (final other in nearbyBlocks) {
          work.take(1);
          if (other.block.bodies.isEmpty) continue;
          final band = bodyBand(other);
          if (!sameBand(band)) continue;
          final gap = math.max(
            0,
            math.max(band.left - footprint.right, footprint.left - band.right),
          );
          if (gap > competingReach) continue;
          work.take(other.block.bodies.length);
          if (other.block.bodies.any((id) => !selected.contains(id))) {
            return false;
          }
        }
        return true;
      },
    );
    return {
      for (final symbol in symbols) ...[symbol.left, symbol.right, symbol.apex],
    };
  } on GeometryWorkBudgetExceeded {
    return {};
  }
}

// Generic upper-row recall must not borrow a body from a different line when
// retained same-row ink competes. Members of the same proposed symbol do not
// compete with each other; directly covered ink keeps its existing proof.
bool _hasCompetingRetainedRow(
  MemberContext context,
  ContentPartition partition,
  SpatialIndex search,
  String id,
  Set<String> owned,
  List<Offset> hull,
  double scale,
  GeometryWorkBudget budget, {
  Iterable<String> proposed = const <String>[],
}) {
  final points = context.geometry[id]!;
  final coverage = _measureBlockCoverage(points, hull, budget);
  if (coverage.covered > 1e-8) return false;
  budget.take(proposed.length);
  final proposedIds = proposed is Set<String> ? proposed : proposed.toSet();
  if (_hasRetainedVerticalDots(
    context,
    partition,
    search,
    id,
    owned,
    proposedIds,
    hull,
    scale,
    budget,
  )) {
    return true;
  }
  final bounds = boundsOfPoints(points);
  var ownedAligned = false, retainedAligned = false;
  for (final peer in search.query(bounds.inflate(1.5 * scale))) {
    budget.take(1);
    if (peer == id ||
        partition.roles[peer] != 'body' ||
        proposedIds.contains(peer)) {
      continue;
    }
    budget.take(context.geometry[peer]!.length);
    final other = boundsOfPoints(context.geometry[peer]!);
    final overlap =
        math.min(bounds.bottom, other.bottom) - math.max(bounds.top, other.top);
    final aligned =
        overlap > 0 && overlap >= .5 * math.min(bounds.height, other.height);
    if (!aligned) continue;
    if (owned.contains(peer)) {
      ownedAligned = true;
    } else if (other.height <= 2 * scale) {
      retainedAligned = true;
    }
  }
  return retainedAligned && !ownedAligned;
}

// A row completion cannot borrow a dot from a separate, unswept vertical
// three-mark symbol. Geometry establishes the symbol before ownership checks.
bool _hasRetainedVerticalDots(
  MemberContext context,
  ContentPartition partition,
  SpatialIndex search,
  String id,
  Set<String> owned,
  Set<String> proposed,
  List<Offset> hull,
  double scale,
  GeometryWorkBudget budget,
) {
  if (partition.roles[id] != 'mark' || scale <= 0) return false;
  final boxes = <String, Rect>{};
  final lengths = <String, double>{};
  Rect box(String key) => boxes.putIfAbsent(key, () {
    final points = context.geometry[key]!;
    budget.take(points.length);
    return boundsOfPoints(points);
  });
  bool compact(String key, double step) {
    if (box(key).longestSide > .52 * step) return false;
    final length = lengths.putIfAbsent(key, () {
      final points = context.geometry[key]!;
      budget.take(points.length);
      var result = 0.0;
      for (var i = 1; i < points.length; i++) {
        result += (points[i] - points[i - 1]).distance;
      }
      return result;
    });
    return length <= .62 * step;
  }

  final bounds = box(id);
  if (bounds.longestSide > .52 * scale) return false;
  final peers = <String>[];
  for (final other in search.query(bounds.inflate(2.2 * scale))) {
    budget.take(1);
    if (other != id && partition.roles[other] == 'mark') peers.add(other);
  }
  final symbols = <Set<String>>[];
  for (var i = 0; i < peers.length; i++) {
    for (final other in peers.skip(i + 1)) {
      budget.take(1);
      final members = [id, peers[i], other]
        ..sort((a, b) => box(a).center.dy.compareTo(box(b).center.dy));
      final a = box(members[0]).center,
          b = box(members[1]).center,
          c = box(members[2]).center;
      final first = (b - a).distance, second = (c - b).distance;
      final step = math.min(first, second);
      if (step <= 0 ||
          math.max(first, second) > 2 * step ||
          c.dy - a.dy < 2 * (c.dx - a.dx).abs() ||
          distanceToSegment(b, a, c) > .20 * step ||
          members.any(
            (key) =>
                math.max(first, second) > 1.1 * partition.localScales[key]! ||
                !compact(key, step),
          )) {
        continue;
      }
      final footprint = box(members[0])
          .expandToInclude(box(members[1]))
          .expandToInclude(box(members[2]))
          .inflate(.12 * step);
      var isolated = true;
      for (final peer in search.query(footprint)) {
        budget.take(1);
        // Surrounding glyphs and matrix brackets can overlap the symbol's
        // box without being another dot. Only another mark makes this triple
        // ambiguous; directly swept companions still veto retention below.
        if (!members.contains(peer) &&
            partition.roles[peer] == 'mark' &&
            context.geometry.containsKey(peer) &&
            footprint.overlaps(box(peer).inflate(1e-8))) {
          isolated = false;
          break;
        }
      }
      if (isolated) symbols.add(members.toSet());
    }
  }
  if (symbols.length != 1) return false;
  for (final peer in symbols.single) {
    if (peer == id) continue;
    if (owned.contains(peer) ||
        proposed.contains(peer) ||
        _measureBlockCoverage(context.geometry[peer]!, hull, budget).covered >
            1e-8) {
      return false;
    }
  }
  return true;
}

/// Shared structure needs content on its actual interior side. Unknown hooks
/// can use a paired occupied fence; proximity alone is not ownership evidence.
({Set<String> whole, Set<String> shared}) _largeStructureDecisions(
  MemberContext context,
  ContentPartition partition,
  SpatialIndex search,
  List<_SweepBlock> blocks,
  double glyphScale,
  Set<String> selected,
  List<NoteObject> source,
  GeometryWorkBudget budget,
  List<Offset> hull,
  Rect region,
  Set<String> independentMembers,
) {
  final structures = [
    for (final b in blocks)
      if (b.block.kind == 'structure' && b.block.members.any(selected.contains))
        b,
  ];
  if (structures.isEmpty) return (whole: <String>{}, shared: <String>{});
  budget.take(6 * source.length);
  final metadata = <Rect>[];
  for (final object in source) {
    if (context.geometry.containsKey(object.id) ||
        object.opacity <= 0 ||
        (object.color >> 24) == 0) {
      continue;
    }
    if (object.type != ObjectType.text &&
        !(object.type == ObjectType.ink && object.locked)) {
      continue;
    }
    final bounds = objectBounds(object);
    if (object.type == ObjectType.ink &&
        bounds.longestSide > 3 * glyphScale &&
        bounds.shortestSide <= .35 * bounds.longestSide) {
      continue;
    }
    metadata.add(bounds);
  }
  final boundsCache = <String, Rect>{};
  Rect objectBox(String id) => boundsCache.putIfAbsent(id, () {
    budget.take(context.geometry[id]!.length);
    return boundsOfPoints(context.geometry[id]!);
  });
  final facingCache = <String, int>{};
  int opening(_SweepBlock b) =>
      facingCache.putIfAbsent(b.block.members.single, () {
        return _polylineBracketFacing(
          context.geometry[b.block.members.single]!,
          b.bounds,
          budget,
        );
      });
  ({Rect bounds, String peer})? pairedInterior(
    _SweepBlock structure,
    int facing,
  ) {
    ({Rect bounds, String peer})? found;
    final a = structure.bounds;
    for (final peer in blocks) {
      budget.take(1);
      final b = peer.bounds;
      if (identical(peer, structure) ||
          peer.block.kind != 'structure' ||
          b.height <= b.width ||
          a.height <= a.width) {
        continue;
      }
      final peerOnRight = b.center.dx > a.center.dx;
      if (facing != 0 && (peerOnRight ? facing < 0 : facing > 0)) continue;
      final peerFacing = opening(peer);
      if (peerFacing != 0 && (peerOnRight ? peerFacing > 0 : peerFacing < 0)) {
        continue;
      }
      final top = math.max(a.top, b.top), bottom = math.min(a.bottom, b.bottom);
      final height = math.max(a.height, b.height);
      final width = (b.center.dx - a.center.dx).abs();
      if (bottom - top < .82 * height ||
          width < .65 * height ||
          width > 2.5 * height) {
        continue;
      }
      final interior = peerOnRight
          ? Rect.fromLTRB(a.right, top, b.left, bottom)
          : Rect.fromLTRB(b.right, top, a.left, bottom);
      if (interior.isEmpty) continue;
      final bodies = search.query(interior);
      budget.take(4 * bodies.length);
      final cells = <int>{};
      for (final id in bodies) {
        if (partition.roles[id] != 'body') continue;
        final center = partition.bodyCenters[id]!;
        if (!interior.contains(center)) continue;
        cells.add(
          (center.dx >= interior.center.dx ? 1 : 0) |
              (center.dy >= interior.center.dy ? 2 : 0),
        );
      }
      // Reuse the matrix enclosure's occupied-column/row proof. Two merely
      // nearby long lines cannot assign a direction to each other.
      if (cells.length != 4) continue;
      if (found != null) {
        return null; // Competing enclosures do not establish one owner.
      }
      found = (bounds: interior, peer: peer.block.members.single);
    }
    return found;
  }

  bool exterior(List<Offset> points, Rect box) {
    if (!box.overlaps(region)) return true;
    budget.take((points.length + 1) * hull.length);
    if (points.any((p) => _inside(p, p, hull) != null)) return false;
    for (var i = 1; i < points.length; i++) {
      if (_inside(points[i - 1], points[i], hull) != null) return false;
    }
    return true;
  }

  final outsideCache = <String, bool>{};
  bool retainedOutside(String id) => outsideCache.putIfAbsent(id, () {
    return independentMembers.contains(id) ||
        exterior(context.geometry[id]!, objectBox(id));
  });
  final preserved = <String>{}, completed = <String>{};
  final enclosures = <String, ({Rect bounds, String peer})?>{};
  for (final structure in structures) {
    if (structure.bounds.height < structure.bounds.width) continue;
    enclosures[structure.block.members.single] = pairedInterior(
      structure,
      opening(structure),
    );
  }
  // Freeze direct selections for every enclosure. A completed cell cannot
  // provide a new row anchor or qualify a second enclosure.
  for (final structure in structures) {
    final id = structure.block.members.single;
    final enclosure = enclosures[id];
    if (enclosure == null || !selected.contains(enclosure.peer)) continue;
    final inside = enclosure.bounds;
    final candidates = search.query(inside);
    budget.take(6 * candidates.length);
    final cells = [
      for (final member in candidates)
        if (partition.roles[member] == 'body' &&
            inside.contains(partition.bodyCenters[member]!))
          member,
    ];
    final anchors = [
      for (final cell in cells)
        if (selected.contains(cell)) cell,
    ];
    final pending = [
      for (final cell in cells)
        if (!selected.contains(cell)) cell,
    ];
    if (pending.isEmpty ||
        anchors.length < 2 ||
        anchors.length * 2 <= cells.length) {
      continue;
    }
    budget.take(8 * pending.length * anchors.length + cells.length);
    // Reserve the complete row proof and all bounds before a short-circuit,
    // so source order cannot choose which cell gets the remaining budget.
    for (final cell in cells) {
      objectBox(cell);
    }
    bool sameSweptRow(String cell) {
      if (independentMembers.contains(cell)) return false;
      final box = objectBox(cell);
      return anchors.any((anchor) {
        final peer = objectBox(anchor);
        final overlap =
            math.min(box.bottom, peer.bottom) - math.max(box.top, peer.top);
        return overlap >= .50 * math.min(box.height, peer.height);
      });
    }

    // A wholly untouched row keeps its shared fence. A missed cell in an
    // already swept row belongs to this same occupied matrix target.
    if (pending.every(sameSweptRow)) completed.addAll(pending);
  }
  budget.take(selected.length + completed.length);
  final effectiveSelected = {...selected, ...completed};
  for (final structure in structures) {
    final box = structure.bounds;
    final vertical = box.height >= box.width;
    final facing = vertical ? opening(structure) : 0;
    final interior = vertical
        ? enclosures[structure.block.members.single]?.bounds
        : null;
    if (vertical && facing == 0 && interior == null) continue;
    bool associated(Rect body, double scale) {
      final overlap = vertical
          ? math.min(box.bottom, body.bottom) - math.max(box.top, body.top)
          : math.min(box.right, body.right) - math.max(box.left, body.left);
      final extent = vertical ? body.height : body.width;
      final center = vertical ? body.center.dy : body.center.dx;
      final start = vertical ? box.top : box.left,
          end = vertical ? box.bottom : box.right;
      if (center <= start ||
          center >= end ||
          overlap <= 0 ||
          overlap < .25 * math.min(extent, vertical ? box.height : box.width)) {
        return false;
      }
      if (interior != null && !interior.contains(body.center)) return false;
      if (vertical &&
          ((facing > 0 && body.center.dx < box.left) ||
              (facing < 0 && body.center.dx > box.right))) {
        return false;
      }
      // An underline supports the content above it, not an unrelated line below.
      if (!vertical && body.center.dy >= box.center.dy) return false;
      final gap = vertical
          ? math.max(
              0.0,
              math.max(box.left - body.right, body.left - box.right),
            )
          : math.max(
              0.0,
              math.max(box.top - body.bottom, body.top - box.bottom),
            );
      return interior != null || gap <= 1.5 * math.min(glyphScale, scale);
    }

    final nearby = search.query(interior ?? box.inflate(1.5 * glyphScale));
    budget.take(12 * (nearby.length + metadata.length));
    var removedBody = false, retainedBody = false;
    for (final id in nearby) {
      if (partition.roles[id] != 'body' ||
          !associated(objectBox(id), partition.localScales[id]!)) {
        continue;
      }
      if (effectiveSelected.contains(id)) {
        removedBody = true;
      } else if (retainedOutside(id)) {
        retainedBody = true;
      }
    }
    if (!retainedBody) {
      retainedBody = metadata.any((b) => associated(b, glyphScale));
    }
    if (removedBody && retainedBody) preserved.addAll(structure.block.members);
  }
  return (whole: completed, shared: preserved);
}
