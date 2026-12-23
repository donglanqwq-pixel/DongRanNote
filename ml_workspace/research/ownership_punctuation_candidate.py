"""Reproduce the retained-dot experiment from a pre-integration source snapshot.

The current runtime already includes this correction. An explicitly supplied
pre-integration snapshot is required; staging must never duplicate the helper.
"""
import argparse
from pathlib import Path
import re

from ml_workspace.research.trace_selection_generator import replace_once


RETAINED_DOTS = '''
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
      final a = box(members[0]).center, b = box(members[1]).center,
          c = box(members[2]).center;
      final first = (b - a).distance, second = (c - b).distance;
      final step = math.min(first, second);
      if (step <= 0 || math.max(first, second) > 2 * step ||
          c.dy - a.dy < 2 * (c.dx - a.dx).abs() ||
          distanceToSegment(b, a, c) > .20 * step ||
          members.any((key) =>
            math.max(first, second) > 1.1 * partition.localScales[key]! ||
            !compact(key, step))) continue;
      final footprint = box(members[0]).expandToInclude(box(members[1]))
          .expandToInclude(box(members[2])).inflate(.12 * step);
      var isolated = true;
      for (final peer in search.query(footprint)) {
        budget.take(1);
        // Surrounding glyphs and matrix brackets can overlap the symbol's
        // box without being another dot. Only another mark makes this triple
        // ambiguous; directly swept companions still veto retention below.
        if (!members.contains(peer) && partition.roles[peer] == 'mark' &&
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
    if (owned.contains(peer) || proposed.contains(peer) ||
        _measureBlockCoverage(context.geometry[peer]!, hull, budget).covered > 1e-8) {
      return false;
    }
  }
  return true;
}
'''


def stage(source_root, output):
    source_root, output = Path(source_root), Path(output)
    if output.exists():
        raise FileExistsError('Use a fresh candidate directory')
    main = (source_root / 'scribble_eraser.dart').read_text(encoding='utf-8')
    main = re.sub(r"import 'scribble_range/([^']+)';",
                  r"import 'package:lightweight_notes/core/scribble_range/\1';", main)
    sweep = (source_root / 'scribble_range/block_sweep.dart').read_text(encoding='utf-8')
    if '_hasRetainedVerticalDots(' in sweep:
        raise ValueError('Retained-dot ownership is already integrated; use a pre-integration source snapshot')
    sweep = replace_once(sweep,
        '  final proposedIds = proposed is Set<String> ? proposed : proposed.toSet();',
        '''  final proposedIds = proposed is Set<String> ? proposed : proposed.toSet();
  if (_hasRetainedVerticalDots(context, partition, search, id, owned,
      proposedIds, hull, scale, budget)) return true;''')
    files = {'candidate_eraser.dart': main,
        'scribble_range/block_sweep.dart': sweep + RETAINED_DOTS,
        'scribble_range/block_structure.dart':
            (source_root / 'scribble_range/block_structure.dart').read_text(encoding='utf-8')}
    output.mkdir(parents=True)
    for name, content in files.items():
        if name.startswith('scribble_range/'):
            content = replace_once(content, "part of '../scribble_eraser.dart';",
                                   "part of '../candidate_eraser.dart';")
        target = output / name
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(content, encoding='utf-8')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--source', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    stage(args.source, args.output)
