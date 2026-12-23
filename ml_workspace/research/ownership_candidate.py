"""Reproduce ownership v4 from its pre-v4 baseline without editing runtime.

The current runtime already contains this accepted correction. Historical
reproduction requires the matching earlier baseline source snapshot.
"""
import argparse
from pathlib import Path
import re

from ml_workspace.research.trace_selection_generator import replace_once


COMPETING_ROW = '''
// Generic upper-row recall must not borrow a body from a different line when
// retained same-row ink competes. Members of the same proposed symbol do not
// compete with each other; directly covered ink keeps its existing proof.
bool _hasCompetingRetainedRow(
  MemberContext context, ContentPartition partition, SpatialIndex search,
  String id, Set<String> owned, List<Offset> hull, double scale,
  GeometryWorkBudget budget, {Iterable<String> proposed = const <String>[]}
) {
  final points = context.geometry[id]!;
  final coverage = _measureBlockCoverage(points, hull, budget);
  if (coverage.covered > 1e-8) return false;
  budget.take(proposed.length);
  final proposedIds = proposed is Set<String> ? proposed : proposed.toSet();
  final bounds = boundsOfPoints(points);
  var ownedAligned = false, retainedAligned = false;
  for (final peer in search.query(bounds.inflate(1.5 * scale))) {
    budget.take(1);
    if (peer == id || partition.roles[peer] != 'body' || proposedIds.contains(peer)) {
      continue;
    }
    budget.take(context.geometry[peer]!.length);
    final other = boundsOfPoints(context.geometry[peer]!);
    final overlap = math.min(bounds.bottom, other.bottom) - math.max(bounds.top, other.top);
    final aligned = overlap > 0 && overlap >= .5 * math.min(bounds.height, other.height);
    if (!aligned) continue;
    if (owned.contains(peer)) {
      ownedAligned = true;
    } else if (other.height <= 2 * scale) {
      retainedAligned = true;
    }
  }
  return retainedAligned && !ownedAligned;
}
'''


def revise_sweep(source):
    source = replace_once(source, '    if (!body) {', '''
    final wholeBlockCovered = (majoritySwept || bracketedByTrace) &&
        covered >= .18 * length && strongestMember >= .20;
    if (!body) {''')
    source = replace_once(source, '''    } else if ((majoritySwept || bracketedByTrace) &&
        covered >= .18 * length &&
        strongestMember >= .20) {''', '''    } else if (wholeBlockCovered &&
        (covered >= .55 * length || core.every((id) =>
            bodyVotes.containsKey(id) ||
            centerFollowsTrace(id, .72 * partition.localScales[id]!)))) {''')
    source = replace_once(source, '          if (vote.value >= .55) vote.key,',
                          '          if (wholeBlockCovered || vote.value >= .55) vote.key,')
    source = replace_once(source, '      selected.addAll(block.members);\n      break;', '''
      for (final id in block.members) {
        if (!_hasCompetingRetainedRow(context, partition, search, id,
            selected, hull, scale, budget, proposed: block.members)) {
          selected.add(id);
        }
      }
      break;''')
    source = replace_once(source, '    final completed = {\n      ...rowMarks,', '''
    final stemDots = recallDetachedStemDots(context, search, directlySwept, hull, work);
    final completed = {
      ...rowMarks,''')
    source = replace_once(source, '      ...recallDetachedStemDots(context, search, directlySwept, hull, work),',
                          '      ...stemDots,')
    source = replace_once(source, '    return completed;', '''
    // Detached-stem recall has already checked competing surviving centerlines.
    // A weaker row-bbox veto must not overrule that independent ownership proof.
    return completed.where((id) => stemDots.contains(id) || !_hasCompetingRetainedRow(
      context, partition, search, id, directlySwept, hull, glyphScale, work,
      proposed: completed)).toSet();''')
    return source+COMPETING_ROW


def stage(source_root, output):
    if output.exists():
        raise FileExistsError('Use a fresh candidate directory')
    main = (source_root/'scribble_eraser.dart').read_text(encoding='utf-8')
    main = re.sub(r"import 'scribble_range/([^']+)';",
                  r"import 'package:lightweight_notes/core/scribble_range/\1';", main)
    files = {'candidate_eraser.dart': main}
    for name in ('block_sweep.dart', 'block_structure.dart'):
        content = (source_root/'scribble_range'/name).read_text(encoding='utf-8')
        if name == 'block_sweep.dart':
            content = revise_sweep(content)
        files['scribble_range/'+name] = replace_once(content,
            "part of '../scribble_eraser.dart';", "part of '../candidate_eraser.dart';")
    output.mkdir(parents=True)
    for name, content in files.items():
        target = output/name
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(content, encoding='utf-8')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--source', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    stage(args.source, args.output)
