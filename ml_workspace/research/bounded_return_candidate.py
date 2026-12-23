"""Stage additive bounded-return completion after existing cleanup decisions."""
import argparse
import json
from pathlib import Path
import re

from ml_workspace.research.trace_selection_generator import replace_once


PROBES = '''
Map<String,dynamic> researchReturnTopology(NoteObject object,List<Offset> trace) {
  final hull=_hull(trace),entry=_InkRegion(object,_hull(trace));
  final points=[for(final sample in entry.display)objectToPage(object,sample.point.offset)];
  final budget=GeometryWorkBudget(limit:bodyOwnershipMaxWork);
  final stats=_boundedOutsideArcs(points,hull,budget);
  return {'bounded':stats.bounded,'open':stats.open,'runs':stats.runs,
    'owned_endpoint':stats.ownedEndpoint,'covered':entry.covered,'length':entry.length,'work':budget.used};
}
({Set<String> removed,bool exhausted,int work}) researchReturnBatch(
  List<NoteObject> objects,List<Offset> trace,Set<String> clipped, {
  Set<String> priorRemoved=const {},Set<String> reserved=const {},
  int maxWork=bodyOwnershipMaxWork,
}) {
  final hull=_hull(trace);
  final entries=[for(final object in objects)_InkRegion(object,hull)];
  final removed=Set<String>.of(priorRemoved);
  final budget=GeometryWorkBudget(limit:maxWork);
  var exhausted=false;
  try {
    removed.addAll(_completeBoundedBodyReturns(entries,clipped,removed,reserved,
      hull,{for(final object in objects)object.id:object},budget));
  } on GeometryWorkBudgetExceeded {
    exhausted=true;
  }
  return (removed:removed,exhausted:exhausted,work:budget.used);
}
'''


def stage(source, output, probes=False):
    if output.exists():
        raise FileExistsError('Use a fresh candidate directory')
    main = (source/'scribble_eraser.dart').read_text(encoding='utf-8')
    main = re.sub(r"import 'scribble_range/([^']+)';",
                  r"import 'package:lightweight_notes/core/scribble_range/\1';", main)
    main = replace_once(main, "part 'scribble_range/pass_envelope.dart';",
                        "part 'scribble_range/pass_envelope.dart';\npart 'scribble_range/bounded_return.dart';")
    main = replace_once(main, '''  removed.addAll(pendingClippedCompletion);
  final output = <NoteObject>[];''', '''  removed.addAll(pendingClippedCompletion);
  if (clipped.any((id) => !removed.contains(id))) {
    try {
      removed.addAll(_completeBoundedBodyReturns(entries,clipped,removed,reserved,
        hull,eligible,ownershipBudget));
    } on GeometryWorkBudgetExceeded {
      // Keep all original proposals and their already-fixed cleanup budget.
    }
  }
  final output = <NoteObject>[];''')
    files = {'candidate_eraser.dart': main + (PROBES if probes else '')}
    for name in re.findall(r"^part '([^']+)';", main, re.MULTILINE):
        if name == 'scribble_range/bounded_return.dart':
            text = Path(__file__).with_name('bounded_return_part.dart.in').read_text(encoding='utf-8')
        else:
            text = replace_once((source/name).read_text(encoding='utf-8'),
                "part of '../scribble_eraser.dart';", "part of '../candidate_eraser.dart';")
        files[name] = text
    output.mkdir(parents=True)
    for name, text in files.items():
        path = output/name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding='utf-8')
    (output/'manifest.json').write_text(json.dumps(dict(role='research_not_runtime',
        hypothesis='discount only bounded return arcs while preserving open word continuations and existing body thresholds',
        baseline='accepted row-band shared-strip v4',publication='late after original cleanup accounting',
        anchors='not used; original intrinsic body geometry supplies ownership',
        context='cheap per-stroke topology first; prepare original-page body context only for matches',
        research_probes=probes,
        budget='remaining original ownership budget; unknown discards new batch'),
        indent=2)+'\n', encoding='utf-8')


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--source', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--probes', action='store_true')
    args = parser.parse_args()
    stage(args.source, args.output, args.probes)
