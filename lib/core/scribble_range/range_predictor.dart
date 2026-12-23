import 'dart:math' as math;

import 'range_model.g.dart';
import 'range_supplement_model.g.dart';

double rangeScore(List<double> x) => _score(rangeModel, x);

double _score(Map<String, dynamic> model, List<double> x) {
  var raw = (model['base'] as num).toDouble();
  for (final tree in model['trees']) {
    var i = 0;
    while (tree[i][4] != true) {
      final n = tree[i];
      final value = x[n[0] as int];
      final left = value.isNaN
          ? n[6] == true
          : value <= (n[1] as num).toDouble();
      i = left ? n[2] as int : n[3] as int;
    }
    raw += (tree[i][5] as num).toDouble();
  }
  return 1 / (1 + math.exp(-raw));
}

double _quantize(double value) => (value * 1000000).roundToDouble() / 1000000;
List<double> rangeFeatures(Map e, Map? row) {
  final b = (e['bounds'] as List).cast<num>();
  final w = math.max(.1, b[2] - b[0]), h = math.max(.1, b[3] - b[1]);
  final cy = (b[1] + b[3]) / 2;
  double coverage = 0,
      memberCount = 0,
      anchorCount = 0,
      ratio = 0,
      relative = 0,
      overlap = 0,
      distance = 0;
  double turnDistance = 0;
  final turn = e['turn'] as Map;
  final turnCenter = turn['center'] as List?;
  var hasTurnAnchor = false;
  if (row != null) {
    final boxes = (row['member_bounds'] as Map);
    final heights = [
      for (final id in row['members'])
        ((boxes[id][3] as num) - (boxes[id][1] as num)).toDouble(),
    ]..sort();
    final n = heights.length;
    final median = math.max(
      .1,
      n.isOdd ? heights[n ~/ 2] : (heights[n ~/ 2 - 1] + heights[n ~/ 2]) / 2,
    );
    final top = [
      for (final id in row['members']) (boxes[id][1] as num).toDouble(),
    ].reduce(math.min);
    final bottom = [
      for (final id in row['members']) (boxes[id][3] as num).toDouble(),
    ].reduce(math.max);
    coverage = (row['coverage'] as num).toDouble();
    memberCount = (row['members'] as List).length.toDouble();
    anchorCount = (row['anchors'] as List).length.toDouble();
    ratio = (bottom - top) / median;
    relative = h / median;
    if (anchorCount > 0) {
      final at = [
        for (final id in row['anchors']) (boxes[id][1] as num).toDouble(),
      ].reduce(math.min);
      final ab = [
        for (final id in row['anchors']) (boxes[id][3] as num).toDouble(),
      ].reduce(math.max);
      overlap = math.max(0, math.min(ab, b[3]) - math.max(at, b[1])) / h;
      distance = (cy - (at + ab) / 2).abs() / median;
      if (turnCenter != null) {
        hasTurnAnchor = true;
        turnDistance = ((turnCenter[1] as num) - (at + ab) / 2).abs() / median;
      }
    }
  }
  return [
    (e['covered'] as num) / math.max(.1, (e['length'] as num)),
    math.log(1 + (e['length'] as num)),
    math.log(1 + w),
    math.log(1 + h),
    w / h,
    e['vertical_reachable'] == true ? 1 : 0,
    coverage,
    math.log(1 + memberCount),
    math.log(1 + anchorCount),
    ratio,
    relative,
    overlap,
    distance,
    e['removed'] == true ? 1 : 0,
    e['clipped'] == true ? 1 : 0,
    _quantize(math.log(1 + (turn['total'] as num) / math.pi)),
    _quantize((turn['fraction'] as num).toDouble()),
    hasTurnAnchor ? 1 : 0,
    _quantize(turnDistance),
    ...(e['member_motion'] as List).cast<double>(),
  ];
}

Set<String> learnedWholeProposals(
  List<Map<String, dynamic>> trace,
  Set<String> alreadyRemoved, {
  bool clippedNonVerticalOnly = false,
}) {
  final ends = trace.where((t) => t['stage'] == 'row_end').toList();
  if (ends.length != 1 ||
      [
        'row_failed',
        'row_budget',
        'split_budget',
        'glyph_budget',
      ].any((k) => ends.single[k] == true)) {
    return {};
  }
  final before = trace.where((t) => t['stage'] == 'before_rows').single;
  final entries = before['entries'] as List;
  // Bound the optional inference work; discard the entire addition on overflow.
  if (entries.length > 256) return {};
  final proposals = <String>{};
  final totalMemberships = trace
      .where((t) => t['stage'] == 'row')
      .fold<int>(0, (n, t) => n + (t['members'] as List).length);
  if (totalMemberships > 256) return {};
  for (final e in entries) {
    if (e['removed'] == true ||
        alreadyRemoved.contains(e['id']) ||
        e['member_motion'] == null ||
        (clippedNonVerticalOnly
            ? e['vertical_reachable'] == true || e['clipped'] != true
            : e['vertical_reachable'] != true)) {
      continue;
    }
    Map? best;
    for (final row in trace.where((t) => t['stage'] == 'row')) {
      if (!(row['members'] as List).contains(e['id'])) continue;
      final anchored = (row['anchors'] as List).isNotEmpty;
      final prior = best != null && (best['anchors'] as List).isNotEmpty;
      if (best == null ||
          (anchored && !prior) ||
          (anchored == prior &&
              (row['coverage'] as num) > (best['coverage'] as num))) {
        best = row;
      }
    }
    final f = rangeFeatures(e, best);
    if (f.any((x) => !x.isFinite)) return {};
    final acceptedByRangeModel =
        rangeScore(f) >= (rangeModel['threshold'] as num);
    // A second model may complete an existing edit or an anchored row;
    // it cannot claim an isolated member without independent support.
    final hasGeometrySupport =
        e['clipped'] == true ||
        (best != null && (best['anchors'] as List).isNotEmpty);
    if (acceptedByRangeModel ||
        (hasGeometrySupport &&
            _score(rangeSupplementModel, f) >=
                (rangeSupplementModel['threshold'] as num))) {
      proposals.add(e['id'] as String);
    }
  }
  return proposals;
}
