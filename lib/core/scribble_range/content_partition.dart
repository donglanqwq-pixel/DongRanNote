part of 'member_geometry.dart';

/// Same intrinsic center used by the full partition, without constructing edges.
Offset intrinsicBodyCenter(
  List<Offset> points,
  double scale, {
  GeometryWorkBudget? budget,
}) {
  if (!scale.isFinite || scale < 0) {
    throw ArgumentError.value(
      scale,
      'scale',
      'Expected a finite nonnegative scale',
    );
  }
  return _asRect(
    _intrinsicBodyBox(_Item('', points, budget: budget), scale, budget: budget),
  ).center;
}

class ContentBlock {
  ContentBlock({
    required this.members,
    required this.bodies,
    required this.bounds,
    required this.kind,
  });
  final List<String> members;
  final List<String> bodies;
  final Rect bounds;
  final String kind;
}

class ContentPartition {
  ContentPartition({
    required this.blocks,
    required this.roles,
    required this.localScales,
    required this.bodyCenters,
    required this.testedEdges,
    required this.heightRejections,
  });
  final List<ContentBlock> blocks;
  final Map<String, String> roles;
  final Map<String, double> localScales;
  final Map<String, Offset> bodyCenters;
  final int testedEdges;
  final int heightRejections;
}

int _compareNumbers(List<double> a, List<double> b) {
  for (var i = 0; i < a.length; i++) {
    final c = a[i].compareTo(b[i]);
    if (c != 0) return c;
  }
  return 0;
}

Rect _asRect(List<double> b) => Rect.fromLTRB(b[0], b[1], b[2], b[3]);
List<double> _unionBoxes(Iterable<List<double>> boxes) {
  final result = [
    double.infinity,
    double.infinity,
    double.negativeInfinity,
    double.negativeInfinity,
  ];
  for (final b in boxes) {
    result[0] = math.min(result[0], b[0]);
    result[1] = math.min(result[1], b[1]);
    result[2] = math.max(result[2], b[2]);
    result[3] = math.max(result[3], b[3]);
  }
  return result;
}

double _median(Iterable<double> values) {
  final a = values.toList()..sort();
  final m = a.length ~/ 2;
  return a.length.isOdd ? a[m] : (a[m - 1] + a[m]) / 2;
}

List<double> _intrinsicBodyBox(
  _Item item,
  double scale, {
  GeometryWorkBudget? budget,
}) {
  budget?.take(8 * item.points.length + _sortCost(item.points.length));
  final box = item.box.toList();
  if (item.points.length < 3 || scale <= 0) return box;
  final p = <Offset>[item.points.first];
  for (var i = 1; i < item.points.length; i++) {
    if (_norm(item.points[i] - item.points[i - 1]) > 0) p.add(item.points[i]);
  }
  if (p.length < 3) return box;
  final direction = [
    for (var i = 1; i < p.length; i++)
      (p[i] - p[i - 1]) / _norm(p[i] - p[i - 1]),
  ];
  final angles = <double>[];
  var total = 0.0;
  for (var i = 1; i < direction.length; i++) {
    var angle = math.atan2(
      _cross(direction[i - 1], direction[i]).abs(),
      _dot(direction[i - 1], direction[i]),
    );
    if (angle < 1e-9) angle = 0;
    angles.add(angle);
    total += angle;
  }
  if (total + 1e-9 < math.pi) return box;
  final order = List.generate(angles.length, (i) => i)
    ..sort((a, b) {
      final c = p[a + 1].dy.compareTo(p[b + 1].dy);
      return c != 0 ? c : a.compareTo(b);
    });
  double quantile(double fraction) {
    final threshold = math.max(0.0, fraction * total - 1e-9);
    var sum = 0.0;
    for (final i in order) {
      sum += angles[i];
      if (sum >= threshold) return p[i + 1].dy;
    }
    return p[order.last + 1].dy;
  }

  final low = quantile(.1), high = quantile(.9);
  final height = math.max(high - low, math.min(box[3] - box[1], .35 * scale));
  final center = (low + high) / 2;
  box[1] = math.max(box[1], center - height / 2);
  box[3] = math.min(box[3], center + height / 2);
  return box;
}

ContentPartition partitionContent(
  Map<String, List<Offset>> strokes, {
  GeometryWorkBudget? budget,
}) {
  budget ??= GeometryWorkBudget();
  final items = strokes.entries
      .map((e) => _Item(e.key, e.value, budget: budget))
      .toList();
  budget.take(_sortCost(items.length) + 3 * items.length);
  // Python's stable geometry sort: exact geometry ties retain input order.
  final originalOrder = {for (var i = 0; i < items.length; i++) items[i]: i};
  items.sort((a, b) {
    final c = _compareNumbers(a.box, b.box);
    return c != 0 ? c : originalOrder[a]!.compareTo(originalOrder[b]!);
  });
  final roleEvidence = <String, _RoleEvidence>{};
  final scalesById = _intrinsicLocalScales(
    strokes,
    budget: budget,
    roleEvidence: roleEvidence,
  );
  final scales = [for (final i in items) scalesById[i.id]!];
  final pageScale = _referenceScale(items.map((i) => i.extent), budget: budget);
  final bodyBoxes = [
    for (var i = 0; i < items.length; i++)
      _intrinsicBodyBox(items[i], scales[i], budget: budget),
  ];
  final centers = {
    for (var i = 0; i < items.length; i++)
      items[i].id: _asRect(bodyBoxes[i]).center,
  };
  if (pageScale == 0) {
    return ContentPartition(
      blocks: [
        for (final i in items)
          ContentBlock(
            members: [i.id],
            bodies: [],
            bounds: _asRect(i.box),
            kind: 'mark',
          ),
      ],
      roles: {for (final i in items) i.id: 'mark'},
      localScales: scalesById,
      bodyCenters: centers,
      testedEdges: 0,
      heightRejections: 0,
    );
  }
  final roles = <String>[];
  for (var i = 0; i < items.length; i++) {
    budget.take(items.length);
    final item = items[i];
    final double evidencePreliminary;
    final List<double> evidenceSpan;
    if (roleEvidence[item.id] case final evidence?) {
      final (:preliminary, :span, :supportCount, pageScale: _) = evidence;
      // Keep the original work accounting so reuse cannot alter authorization
      // or the boundary at which optional geometry gives up.
      if (supportCount > 0) budget.take(_sortCost(supportCount));
      budget.take(_spanWork(item.points.length));
      evidencePreliminary = preliminary;
      evidenceSpan = span;
    } else {
      final support = [
        for (final j in items)
          if (j.extent > 0 &&
              _gap(item.box, j.box) <= 1.5 * math.max(item.extent, j.extent))
            j.extent,
      ];
      evidencePreliminary = support.isNotEmpty
          ? _referenceScale(support, budget: budget)
          : (item.extent > 0 ? item.extent : pageScale);
      evidenceSpan = _orientedSpan(item.points, budget: budget);
    }
    roles.add(
      _bodyRole(item, scales[i], evidencePreliminary, evidenceSpan, pageScale),
    );
  }
  final bodies = [
    for (var i = 0; i < items.length; i++)
      if (roles[i] == 'body') i,
  ];
  final parents = List.generate(items.length, (i) => i);
  final groups = {
    for (final i in bodies) i: [i],
  };
  int root(int i) {
    while (parents[i] != i) {
      parents[i] = parents[parents[i]];
      i = parents[i];
    }
    return i;
  }

  final edges = <({double priority, int i, int j, List<double> key})>[];
  for (var pos = 0; pos < bodies.length; pos++) {
    final i = bodies[pos], a = bodyBoxes[bodies[pos]];
    for (final j in bodies.skip(pos + 1)) {
      budget.take(1);
      final b = bodyBoxes[j];
      final scale = math.min(scales[i], scales[j]);
      final overlap = math.min(a[3], b[3]) - math.max(a[1], b[1]);
      double priority;
      if (overlap >= 0 && math.min(a[2], b[2]) >= math.max(a[0], b[0])) {
        priority = _compareNumbers(a, b) == 0 ? -2 : -1;
      } else {
        final gap = math.max(0.0, math.max(a[0], b[0]) - math.min(a[2], b[2]));
        if (overlap < .25 * math.min(a[3] - a[1], b[3] - b[1]) ||
            gap > 1.5 * scale) {
          continue;
        }
        priority = (gap + ((a[1] + a[3] - b[1] - b[3]) / 2).abs()) / scale;
      }
      // Incrementally reserve key construction and the eventual edge sort.
      budget.take(17 * (_sortCost(edges.length + 1) - _sortCost(edges.length)));
      final endpoints = [
        [...items[i].box, ...a],
        [...items[j].box, ...b],
      ]..sort(_compareNumbers);
      edges.add((
        priority: priority,
        i: i,
        j: j,
        key: [priority, ...endpoints[0], ...endpoints[1]],
      ));
    }
  }
  final indexedEdges = edges.indexed.toList()
    ..sort((a, b) {
      final c = _compareNumbers(a.$2.key, b.$2.key);
      return c != 0 ? c : a.$1.compareTo(b.$1);
    });
  Map<int, int>? atomicOwner;
  final atomicHeights = <int, double>{};
  var rejected = 0;
  for (final indexed in indexedEdges) {
    final edge = indexed.$2;
    if (edge.priority >= 0 && atomicOwner == null) {
      budget.take(3 * bodies.length);
      atomicOwner = {for (final k in bodies) k: root(k)};
      for (final entry in groups.entries) {
        final b = _unionBoxes(entry.value.map((i) => bodyBoxes[i]));
        atomicHeights[entry.key] = b[3] - b[1];
      }
    }
    final a = root(edge.i), b = root(edge.j);
    if (a == b) continue;
    final mergedLength = groups[a]!.length + groups[b]!.length;
    budget.take(8 * mergedLength + _sortCost(mergedLength));
    final merged = [...groups[a]!, ...groups[b]!];
    final bounds = _unionBoxes(merged.map((i) => bodyBoxes[i]));
    final median = edge.priority < 0
        ? _median(merged.map((i) => items[i].box[3] - items[i].box[1]))
        : _median(
            merged
                .map((i) => atomicOwner![i]!)
                .toSet()
                .map((k) => atomicHeights[k]!),
          );
    if (bounds[3] - bounds[1] > 2 * median + 1e-10 * pageScale) {
      rejected++;
      continue;
    }
    parents[b] = a;
    groups[a] = merged;
    groups.remove(b);
  }
  final bodyGroups = groups.values.toList();
  final attachments = List.generate(bodyGroups.length, (_) => <int>[]);
  final paths = <int, _PolylineSet>{};
  for (var i = 0; i < items.length; i++) {
    if (roles[i] != 'mark') continue;
    final candidates = <({double distance, int k})>[];
    for (var k = 0; k < bodyGroups.length; k++) {
      final group = bodyGroups[k];
      budget.take(8 * group.length + 3 * _sortCost(group.length));
      final median = _median(
        group.map((j) => items[j].box[3] - items[j].box[1]),
      );
      final box = _unionBoxes(group.map((j) => items[j].box));
      if (math.max(box[3], items[i].box[3]) -
              math.min(box[1], items[i].box[1]) >
          2 * median) {
        continue;
      }
      final allowed =
          .75 * math.min(scales[i], _median(group.map((j) => scales[j])));
      final near =
          [for (final j in group) (j: j, gap: _gap(items[i].box, items[j].box))]
              .where((v) => v.gap <= allowed)
              .toList()
            ..sort((a, b) => a.gap.compareTo(b.gap));
      var distance = double.infinity;
      for (final n in near) {
        if (n.gap > distance) continue;
        final path = paths.putIfAbsent(n.j, () {
          budget!.take(3 * items[n.j].points.length);
          return _PolylineSet([items[n.j].points]);
        });
        budget.take(
          4 *
              items[i].points.length *
              math.max(1, items[n.j].points.length - 1),
        );
        // Only distances within the existing attachment radius can affect
        // this group. Reuse that exact radius to bound the closest-point query;
        // distances beyond it are never used as attachment evidence.
        distance = math.min(
          distance,
          path.minimum(items[i].points, maximum: math.min(allowed, distance)),
        );
      }
      if (distance <= allowed) candidates.add((distance: distance, k: k));
    }
    budget.take(_sortCost(candidates.length));
    candidates.sort((a, b) {
      final c = a.distance.compareTo(b.distance);
      return c != 0 ? c : a.k.compareTo(b.k);
    });
    if (candidates.isNotEmpty &&
        (candidates.length == 1 ||
            candidates[1].distance - candidates[0].distance >
                1e-9 * pageScale)) {
      attachments[candidates[0].k].add(i);
    }
  }
  final attached = attachments.expand((g) => g).toSet();
  final result = <ContentBlock>[];
  for (var k = 0; k < bodyGroups.length; k++) {
    budget.take(
      _sortCost(bodyGroups[k].length) +
          _sortCost(bodyGroups[k].length + attachments[k].length) +
          4 * (bodyGroups[k].length + attachments[k].length),
    );
    final group = bodyGroups[k].toList()..sort();
    final members = [...group, ...attachments[k]]..sort();
    result.add(
      ContentBlock(
        members: members.map((i) => items[i].id).toList(),
        bodies: group.map((i) => items[i].id).toList(),
        bounds: _asRect(_unionBoxes(members.map((i) => items[i].box))),
        kind: 'body',
      ),
    );
  }
  for (var i = 0; i < items.length; i++) {
    if (roles[i] != 'body' && !attached.contains(i)) {
      result.add(
        ContentBlock(
          members: [items[i].id],
          bodies: [],
          bounds: _asRect(items[i].box),
          kind: roles[i],
        ),
      );
    }
  }
  budget.take(items.length + 4 * _sortCost(result.length));
  final orderedResult = result.indexed.toList()
    ..sort((a, b) {
      final x = a.$2.bounds, y = b.$2.bounds;
      final c = _compareNumbers(
        [x.left, x.top, x.right, x.bottom],
        [y.left, y.top, y.right, y.bottom],
      );
      return c != 0 ? c : a.$1.compareTo(b.$1);
    });
  return ContentPartition(
    blocks: orderedResult.map((v) => v.$2).toList(),
    roles: {for (var i = 0; i < items.length; i++) items[i].id: roles[i]},
    localScales: scalesById,
    bodyCenters: centers,
    testedEdges: edges.length,
    heightRejections: rejected,
  );
}

String _bodyRole(
  _Item item,
  double scale,
  double preliminary,
  List<double> span,
  double pageScale,
) {
  bool structure(double scale) =>
      span[0] > 3 * scale + 1e-10 * pageScale &&
      span[1] <= .35 * span[0] + 1e-10 * pageScale;
  if (structure(preliminary) || structure(scale)) return 'structure';
  return item.extent < .35 * scale || item.box[3] - item.box[1] < .35 * scale
      ? 'mark'
      : 'body';
}

/// Exact body role, scale and center without merging page blocks. This is
/// sufficient for clipping completion when there are no neighboring anchors.
Map<String, ({double scale, Offset center})> intrinsicBodyGeometry(
  Map<String, List<Offset>> strokes,
  Set<String> ids,
  GeometryWorkBudget budget,
) {
  final evidence = <String, _RoleEvidence>{};
  final scales = _intrinsicLocalScales(
    strokes,
    requestedIds: ids,
    budget: budget,
    roleEvidence: evidence,
  );
  final result = <String, ({double scale, Offset center})>{};
  for (final id in ids) {
    // A zero-extent mark cannot supply its own body geometry.
    final role = evidence[id];
    if (role == null) continue;
    final item = _Item(id, strokes[id]!, budget: budget);
    final scale = scales[id]!;
    if (_bodyRole(item, scale, role.preliminary, role.span, role.pageScale) !=
        'body') {
      continue;
    }
    result[id] = (
      scale: scale,
      center: _asRect(_intrinsicBodyBox(item, scale, budget: budget)).center,
    );
  }
  return result;
}
