"""Stage native hull-excursion diagnostics without changing runtime selection."""
import argparse
import gzip
import json
from pathlib import Path
import re

from ml_workspace.research.range_scope_metrics import read
from ml_workspace.research.trace_selection_generator import replace_once


PROBE = '''
Map<String,dynamic> researchHullExcursions(NoteObject object,List<Offset> trace,{double? localScale}) {
  final hull=_hull(trace);
  if(hull.length<3) return {'state':'degenerate_hull'};
  final entry=_InkRegion(object,hull);
  final points=[for(final sample in entry.display)objectToPage(object,sample.point.offset)];
  final bodyCenter=localScale==null?null:intrinsicBodyCenter(points,localScale);
  final outside=<(double,double)>[];
  void add(double lo,double hi) {
    if(hi-lo<=1e-8) return;
    if(outside.isNotEmpty && lo<=outside.last.$2+1e-7) {
      outside[outside.length-1]=(outside.last.$1,hi);
    } else {
      outside.add((lo,hi));
    }
  }
  var arc=0.0;
  for(var i=1;i<points.length;i++) {
    final a=points[i-1],b=points[i],length=(b-a).distance;
    if(length==0) continue;
    final cut=_inside(a,b,hull);
    if(cut==null) {
      add(arc,arc+length);
    } else {
      add(arc,arc+length*cut.$1);
      add(arc+length*cut.$2,arc+length);
    }
    arc+=length;
  }
  var maximumOutsideGap=0.0;
  for(final p in points) {
    if(_inside(p,p,hull)!=null) continue;
    var gap=double.infinity;
    for(var i=0;i<hull.length;i++) {
      gap=math.min(gap,distanceToSegment(p,hull[i],hull[(i+1)%hull.length]));
    }
    maximumOutsideGap=math.max(maximumOutsideGap,gap);
  }
  return {'state':'measured','page_points':[for(final p in points)[p.dx,p.dy]],
    'hull_vertices':hull.length,'at_hull_vertex_cap':hull.length==128,
    'native_length':entry.length,'polyline_length':arc,
    'covered_fraction':entry.covered/entry.length,
    'center_inside':_inside(entry.weightedCenter/entry.length,entry.weightedCenter/entry.length,hull)!=null,
    if(bodyCenter!=null) 'intrinsic_center':[bodyCenter.dx,bodyCenter.dy],
    if(bodyCenter!=null) 'intrinsic_center_inside':_inside(bodyCenter,bodyCenter,hull)!=null,
    if(localScale!=null) 'within_existing_boundary_band':points.every(
      (p)=>_inside(p,p,hull,inset:-.25*localScale)!=null),
    'start_inside':_inside(points.first,points.first,hull)!=null,
    'end_inside':_inside(points.last,points.last,hull)!=null,
    'maximum_outside_gap':maximumOutsideGap,
    'outside_spans':[for(final span in outside){
      'start':span.$1,'end':span.$2,'length':span.$2-span.$1,
      'bounded':span.$1>1e-7 && span.$2<arc-1e-7}]};
}
'''

TEST = '''
import 'dart:convert';
import 'dart:io';
import 'dart:ui';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/scribble_range/member_context.dart';
import 'package:lightweight_notes/core/scribble_range/member_geometry.dart';
import 'probe_eraser.dart';

void main() {
 test('native excursion distinguishes bounded return from open word tails',() {
  const hull=[Offset(0,0),Offset(10,0),Offset(10,10),Offset(0,10)];
  Map<String,dynamic> probe(List<InkPoint> points)=>researchHullExcursions(
   createInkStroke(points,const BrushPreset(kind:BrushKind.ballpoint,width:1,smoothing:0,
    pressureEnabled:false,speedEnabled:false,tiltEnabled:false)),hull);
  final closed=probe(const [InkPoint(2,5),InkPoint(12,5,time:16),InkPoint(2,5,time:32)]);
  expect(closed['covered_fraction'],closeTo(.8,1e-9));
  expect(closed['outside_spans'],hasLength(1));
  expect(closed['outside_spans'][0]['bounded'],true);
  expect(closed['outside_spans'][0]['length'],closeTo(4,1e-9));
  final open=probe(const [InkPoint(-2,5),InkPoint(5,5,time:16),InkPoint(12,5,time:32)]);
  expect(open['outside_spans'],hasLength(2));
  expect((open['outside_spans'] as List).every((s)=>s['bounded']==false),true);
 });
 test('describe old residuals with exact original native display geometry',() {
  final input=jsonDecode(utf8.decode(gzip.decode(File(const String.fromEnvironment('EXCURSION_INPUT')).readAsBytesSync())));
  final output=File(const String.fromEnvironment('EXCURSION_OUTPUT'));
  expect(output.existsSync(),false);
  final bodies=<(String,String),({double scale,Offset center})>{};
  final contextAvailable=<String>{};
  final contextErrors=<String,String>{};
  if(input['pages']!=null) {
   for(final entry in (input['pages'] as Map).entries) {
    final objects=[for(final raw in entry.value['objects'])NoteObject.fromJson(raw)]
     .where((o)=>o.type==ObjectType.ink && !o.locked && o.points.isNotEmpty && o.opacity>0 && (o.color>>24)!=0).toList();
    final context=prepareMemberContext(objects);
    if(context==null) {contextErrors[entry.key]='context_unavailable';continue;}
    final needed={for(final row in input['rows'])if(row['page_key']==entry.key)row['object_id'] as String};
    try {
     final found=intrinsicBodyGeometry(context.geometry,needed,GeometryWorkBudget(limit:100000000));
     contextAvailable.add(entry.key);
     for(final e in found.entries)bodies[(entry.key,e.key)]=e.value;
    } on GeometryWorkBudgetExceeded {
     contextErrors[entry.key]='diagnostic_body_budget_exceeded';
    }
   }
  }
  final rows=<Map<String,dynamic>>[];
  for(final row in input['rows']) {
   final object=NoteObject.fromJson(row['object']);
   final before=jsonEncode(object.toJson());
   final path=[for(final p in row['trace'])Offset(p[0]*1.0,p[1]*1.0)];
   final body=bodies[(row['page_key'],row['object_id'])];
   final scale=(row['local_scale'] as num?)?.toDouble() ?? body?.scale;
   final result=researchHullExcursions(object,path,localScale:scale);
   expect(result['state'],'measured');
   expect(result.remove('page_points'),row['original_points']);
   expect(jsonEncode(object.toJson()),before);
   rows.add({for(final entry in (row as Map).entries)
    if(!['object','original_points','trace'].contains(entry.key))entry.key:entry.value,
    'context_available':input['pages']==null || contextAvailable.contains(row['page_key']),
    'intrinsic_body':input['pages']==null?row['role']=='body':body!=null,
    if(scale!=null)'local_scale':scale,
    ...result});
  }
  expect(rows.length,input['expected_rows']);
  output.writeAsStringSync(jsonEncode({'role':'native_excursion_descriptor_not_a_runtime_gate',
   'source_geometry_equal':true,'canonical_truth_modified':false,'rows':rows,'skipped':input['skipped'],
   'context_errors':contextErrors}));
  print('Native excursion descriptors: ${rows.length}; skipped ${input['skipped'].length}');
 });
}
'''


def partial_population(root):
    pages, rows, skipped = {}, [], []
    inputs = {
        'old': Path('ml_workspace/datasets/processed/erase-intent-v3/action-normalization-20261118/adjusted-actions-v1.json.gz'),
        'new': root/'reserved-range-audit-v1/fixture.json.gz',
    }
    for kind, path in inputs.items():
        fixture = read(path)
        replay = read(root/f'row-band-shared-strip-v4/{kind}-replay.json.gz')
        labels = {(r['unit'],r['page_id'],r['object_id']):r for r in
                  read(root/f'ownership-candidate-v1/{kind}-scope-metrics.json.gz')['objects']}
        units = {u['id']:u for u in fixture['units']}
        for unit in replay['units']:
            candidates = [obj for obj in unit['objects'] if obj['candidate']['status']=='partial']
            if not candidates:
                continue
            raw = units[unit['id']]
            if len(raw['fragments']) != 1:
                skipped.extend(dict(unit=unit['id'],object_id=o['object_id'],
                    reason='multiple_real_fragments_not_joined') for o in candidates)
                continue
            fragment = raw['fragments'][0]
            pid = fragment['page_id']
            key = f'{kind}:{pid}'
            pages[key] = fixture['pages'][pid]
            objects = {obj['id']:obj for obj in pages[key]['objects']}
            for obj in candidates:
                if obj['page_id'] != pid:
                    raise ValueError('Partial outcome belongs to another page')
                geometry = replay['original_geometry'][obj['geometry_key']]
                label = labels.get((unit['id'],pid,obj['object_id']))
                rows.append(dict(unit=unit['id'],group=unit['group'],population=kind,
                    object_id=obj['object_id'],page_key=key,outcome='partial',
                    conditional_label=label['training_label'] if label else 'unscored',
                    label_source=label['label_source'] if label else 'unscored',
                    object=objects[obj['object_id']],trace=fragment['points'],
                    original_points=geometry['points']))
    return rows, skipped, pages


def stage(source, root, output, partials=False):
    if output.exists():
        raise FileExistsError('Use a new probe directory')
    residuals = read(root/'old-precise-residuals-v2.json')['rows']
    fixture = read(Path('ml_workspace/datasets/processed/erase-intent-v3/action-normalization-20261118/adjusted-actions-v1.json.gz'))
    replay = read(root/'row-band-shared-strip-v4/old-replay.json.gz')
    units = {unit['id']: unit for unit in fixture['units']}
    outcomes = {unit['id']: unit for unit in replay['units']}
    rows, skipped = [], []
    for row in residuals:
        unit = units[row['unit']]
        if len(unit['fragments']) != 1:
            skipped.append(dict(unit=row['unit'], object_id=row['object_id'],
                                reason='multiple_real_fragments_not_joined'))
            continue
        fragment = unit['fragments'][0]
        pid = fragment['page_id']
        obj = next(obj for obj in fixture['pages'][pid]['objects'] if obj['id'] == row['object_id'])
        stored = next(obj for obj in outcomes[row['unit']]['objects'] if obj['object_id'] == row['object_id'])
        rows.append(dict(unit=row['unit'], object_id=row['object_id'], role=row['role'],
            local_scale=row['scale'], outcome=stored['candidate']['status'],
            retained_fraction=row['retained_length_fraction'],
            object=obj, trace=fragment['points'],
            original_points=replay['original_geometry'][stored['geometry_key']]['points']))
    pages = None
    if partials:
        rows, skipped, pages = partial_population(root)
    output.mkdir(parents=True)
    main = (source/'scribble_eraser.dart').read_text(encoding='utf-8')
    main = re.sub(r"import 'scribble_range/([^']+)';",
                  r"import 'package:lightweight_notes/core/scribble_range/\1';", main)
    (output/'probe_eraser.dart').write_text(main+PROBE, encoding='utf-8')
    for name in re.findall(r"^part '([^']+)';", main, re.MULTILINE):
        target = output/name
        target.parent.mkdir(parents=True, exist_ok=True)
        text = replace_once((source/name).read_text(encoding='utf-8'),
                            "part of '../scribble_eraser.dart';", "part of '../probe_eraser.dart';")
        target.write_text(text, encoding='utf-8')
    (output/'probe_test.dart').write_text(TEST, encoding='utf-8')
    with gzip.open(output/'input.json.gz', 'wt', encoding='utf-8') as stream:
        json.dump(dict(rows=rows, expected_rows=len(rows), skipped=skipped,
                       **({'pages':pages} if pages is not None else {})), stream)
    (output/'manifest.json').write_text(json.dumps(dict(role='read_only_native_descriptor',
        population='all_existing_partial_outcomes' if partials else 'old_strict_residuals',
        targets=len(rows)+len(skipped) if partials else len(residuals), measured=len(rows), skipped=skipped,
        production_modified=False, hypothesis='separate bounded returning excursions from open word tails before changing completion'),
        indent=2)+'\n', encoding='utf-8')


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--source', type=Path, required=True)
    parser.add_argument('--root', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--partials', action='store_true')
    args = parser.parse_args()
    stage(args.source, args.root, args.output, args.partials)
