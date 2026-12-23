"""Attribute full-executor gates on fixed positive and boundary controls."""
import argparse
import gzip
import json
from pathlib import Path
import re

from ml_workspace.research.range_scope_metrics import read
from ml_workspace.research.trace_selection_generator import replace_once


TEST = '''
import 'dart:convert';
import 'dart:io';
import 'dart:ui';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/geometry.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'gate_eraser.dart';

Map<String,dynamic> geometry(NoteObject object) {
 final points=[for(final s in inkDisplaySamples(object))objectToPage(object,s.point.offset)];
 var length=0.0;
 for(var i=1;i<points.length;i++)length+=(points[i]-points[i-1]).distance;
 final b=objectBounds(object);
 return {'length':length,'bounds':[b.left,b.top,b.right,b.bottom],
  'points':[for(final p in points)[p.dx,p.dy]]};
}
void main() {
 test('bounded return gate attribution preserves every complete outcome',() {
  final input=jsonDecode(utf8.decode(gzip.decode(File(const String.fromEnvironment('GATE_INPUT')).readAsBytesSync())));
  final output=File(const String.fromEnvironment('GATE_OUTPUT'));
  expect(output.existsSync(),false);
  final rows=<Map<String,dynamic>>[];
  for(final row in input['cases']) {
   final objects=[for(final raw in row['objects'])NoteObject.fromJson(raw)];
   final before=jsonEncode([for(final o in objects)o.toJson()]);
   final path=[for(final p in row['points'])Offset(p[0]*1.0,p[1]*1.0)];
   researchBoundedGates.clear();
   final result=eraseScribbleInk(objects,path);
   expect(result.aborted,false);
   final known={for(final o in objects)o.id};
   final surviving=<String,List<NoteObject>>{};String? parent;
   for(final object in result.objects) {
    if(known.contains(object.id))parent=object.id;
    expect(parent,isNotNull);surviving.putIfAbsent(parent!,()=>[]).add(object);
   }
   for(final original in objects) {
    final left=surviving[original.id]??[];
    final unchanged=left.length==1&&identical(left.single,original);
    final actual={'status':left.isEmpty?'full':unchanged?'unchanged':'partial',
     'remaining_count':left.length,'remaining_fragments':unchanged?<dynamic>[]:[for(final o in left)geometry(o)]};
    expect(actual,row['expected'][original.id]);
   }
   expect(jsonEncode([for(final o in objects)o.toJson()]),before);
   rows.add({'unit':row['unit'],'target':row['target'],'complete_geometry_equal':true,
    'trace':List.of(researchBoundedGates)});
  }
  output.writeAsStringSync(jsonEncode({'role':'read_only_gate_attribution','cases':rows}));
  print('Full geometry matched for ${rows.length} gate controls');
 });
}
'''


def stage(root, candidate, output):
    if output.exists():
        raise FileExistsError('Use a fresh gate-probe directory')
    main = (candidate/'candidate_eraser.dart').read_text(encoding='utf-8')
    main = replace_once(main, 'const bodyOwnershipMaxWork = 8000000;',
        'final researchBoundedGates=<Map<String,dynamic>>[];\nconst bodyOwnershipMaxWork = 8000000;')
    main = replace_once(main, '  removed.addAll(pendingClippedCompletion);', '''  researchBoundedGates.add({'stage':'late_gate',
    'continuous':continuous,'row_completed':rowCompleted,
    'clipped':clipped.toList(),'removed':removed.toList(),
    'existing_pending':pendingClippedCompletion.toList(),
    'reserved':reserved.toList(),'anchors':recallAnchors.toList(),
    'ownership_work':ownershipBudget.used});
  removed.addAll(pendingClippedCompletion);''')
    files = {'gate_eraser.dart': main}
    for name in re.findall(r"^part '([^']+)';", main, re.MULTILINE):
        text = replace_once((candidate/name).read_text(encoding='utf-8'),
                            "part of '../candidate_eraser.dart';", "part of '../gate_eraser.dart';")
        if name == 'scribble_range/bounded_return.dart':
            text = replace_once(text, '    final stats = _boundedOutsideArcs(context.geometry[id]!, hull, budget);', '''    final stats = _boundedOutsideArcs(context.geometry[id]!, hull, budget);
    researchBoundedGates.add({'stage':'stats','id':id,
      'covered':entry.covered,'length':entry.length,'bounded':stats.bounded,
      'open':stats.open,'runs':stats.runs,'owned_endpoint':stats.ownedEndpoint});''')
            text = replace_once(text, '  final proposals = <String>{};', '''  researchBoundedGates.add({'stage':'body_candidates','candidates':candidates.keys.toList(),
    'bodies':{for(final e in bodies.entries)e.key:{'scale':e.value.scale,
      'center':[e.value.center.dx,e.value.center.dy]}}});
  final proposals = <String>{};''')
            text = replace_once(text, '  return proposals;',
                "  researchBoundedGates.add({'stage':'proposals','ids':proposals.toList()});\n  return proposals;")
        files[name] = text
    matches = read(root/'partial-excursion-controls-v1/discount-predicate-v1.json')['matching']
    sources = {
        'old': read(Path('ml_workspace/datasets/processed/erase-intent-v3/action-normalization-20261118/adjusted-actions-v1.json.gz')),
        'new': read(root/'reserved-range-audit-v1/fixture.json.gz'),
    }
    replays = {kind:read(candidate/f'{kind}-replay.json.gz') for kind in sources}
    cases = []
    for match in matches:
        kind = match['population']
        fixture, replay = sources[kind], replays[kind]
        unit = next(u for u in fixture['units'] if u['id'] == match['unit'])
        if len(unit['fragments']) != 1:
            raise ValueError('Never join missing physical motion in this probe')
        fragment = unit['fragments'][0]
        expected = next(u for u in replay['units'] if u['id'] == unit['id'])
        cases.append(dict(unit=unit['id'],target=match['object_id'],points=fragment['points'],
            objects=fixture['pages'][fragment['page_id']]['objects'],
            expected={o['object_id']:o['candidate'] for o in expected['objects']}))
    output.mkdir(parents=True)
    for name, text in files.items():
        path = output/name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding='utf-8')
    (output/'gate_test.dart').write_text(TEST, encoding='utf-8')
    with gzip.open(output/'input.json.gz', 'wt', encoding='utf-8') as stream:
        json.dump(dict(cases=cases), stream)


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    for key in ('root', 'candidate', 'output'):
        parser.add_argument('--'+key, type=Path, required=True)
    args = parser.parse_args()
    stage(args.root, args.candidate, args.output)
