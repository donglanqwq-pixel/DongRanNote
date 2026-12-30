"""Measure fixed range scores behind current call gates, without changing edits."""
import argparse
from pathlib import Path

from ml_workspace.research.trace_selection_generator import generate, replace_once


SNAPSHOT = '''
  final researchContext = prepareMemberContext(eligible.values.toList());
  final researchEnds = diagnosticRows.where((row) => row['stage'] == 'row_end').toList();
  for (final entry in entries) {
    final id = entry.object.id;
    if (!clipped.contains(id) || removed.contains(id)) continue;
    final raw = (diagnosticRows.first['entries'] as List).singleWhere((e) => e['id'] == id);
    final e = Map<String,dynamic>.from(raw as Map);
    if (e['turn'] == null || researchContext == null) {
      researchSelectionTrace.add({'stage':'potential_range_score','id':id,'state':'geometry_unavailable'});
      continue;
    }
    final motion = researchContext.features({id}, [scribble]);
    if (motion == null) {
      researchSelectionTrace.add({'stage':'potential_range_score','id':id,'state':'distance_unavailable'});
      continue;
    }
    e['member_motion'] = motion[id];
    Map? best;
    for (final row in diagnosticRows.where((r) => r['stage'] == 'row')) {
      if (!(row['members'] as List).contains(id)) continue;
      final anchored = (row['anchors'] as List).isNotEmpty;
      final prior = best != null && (best['anchors'] as List).isNotEmpty;
      if (best == null || (anchored && !prior) ||
          (anchored == prior && (row['coverage'] as num) > (best['coverage'] as num))) best = row;
    }
    final features = rangeFeatures(e,best);
    researchSelectionTrace.add({'stage':'potential_range_score','id':id,'state':'measured',
      'features':features,'primary':rangeScore(features),
      'supplement':researchForestScore(researchSupplement.rangeSupplementModel,features),
      'has_row':best!=null,'reserved':reserved.contains(id),
      'vertical_reachable':e['vertical_reachable'],
      'row_ends':researchEnds,
      'original_member_budgets':diagnosticRows.where((row)=>row['stage']=='member_budget'||row['stage']=='learned_budget').toList(),
      'initial_feature_gate':researchSelectionTrace.where((row)=>row['stage']=='initial_feature_gate').toList()});
  }
'''

TEST = '''
import 'dart:convert';
import 'dart:io';
import 'dart:ui';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/scribble_eraser.dart' as production;
import 'traced_eraser.dart' as probe;

List<dynamic> geometry(List<NoteObject> objects)=>[
 for(final object in objects)object.toJson()..remove('id')
];
void main(){
 test('fixed scores behind call gates preserve current complete native outputs',(){
  final input=jsonDecode(utf8.decode(gzip.decode(File(const String.fromEnvironment('PROBE_INPUT')).readAsBytesSync())));
  final output=File(const String.fromEnvironment('PROBE_OUTPUT'));expect(output.existsSync(),false);
  final pages={for(final e in (input['pages'] as Map).entries)e.key:[for(final o in e.value['objects'])NoteObject.fromJson(o)]};
  final rows=<Map<String,dynamic>>[];
  final byUnit=<String,List<dynamic>>{};
  for(final row in input['rows'])byUnit.putIfAbsent(row['unit'],()=>[]).add(row);
  for(final group in byUnit.entries){
   final first=group.value.first,objects=pages[first['page_key']]!;
   final path=[for(final p in first['trace'])Offset(p[0]*1.0,p[1]*1.0)];
   final original=jsonEncode([for(final o in objects)o.toJson()]);
   final old=production.eraseScribbleInk(objects,path);
   probe.researchSelectionTrace.clear();
   final result=probe.eraseScribbleInk(objects,path);
   expect(geometry(result.objects),geometry(old.objects));
   expect(result.aborted,old.aborted);
   expect(jsonEncode([for(final o in objects)o.toJson()]),original);
   for(final source in group.value){
    final scores=probe.researchSelectionTrace.where((s)=>s['stage']=='potential_range_score'&&s['id']==source['object_id']).toList();
    expect(scores.length,lessThanOrEqualTo(1));
    rows.add({'unit':group.key,'object_id':source['object_id'],
      'population':source['population'],'conditional_label':source['conditional_label'],
      'current_survives':result.objects.any((o)=>o.id==source['object_id']),
      'score':scores.isEmpty?null:scores.single});
   }
  }
  output.writeAsStringSync(jsonEncode({'role':'fixed score diagnostics only, not proposed edits or training truth',
    'complete_native_outputs_equal':true,'units_checked':byUnit.length,'rows':rows}));
 });
}
'''


def stage(source, output):
    generate(source, output)
    p = output / 'traced_eraser.dart'
    text = p.read_text(encoding='utf-8')
    text = ("import 'package:lightweight_notes/core/scribble_range/range_supplement_model.g.dart' as researchSupplement;\n"
            + text)
    text = replace_once(text, '  final output = <NoteObject>[];',
                        SNAPSHOT + '\n  final output = <NoteObject>[];')
    text = replace_once(text, '      final features = context?.features(', '''
      researchSelectionTrace.add({'stage':'initial_feature_gate',
        'candidate_count':candidates.length,
        'clipped_candidate_count':candidates.where((e)=>clipped.contains(e.object.id)).length,
        'work':context==null?null:candidates.fold<int>(0,(sum,e)=>sum+
          memberDistanceWork(e.page.length, scribble.length - 1)),
        'clipped_work':context==null?null:candidates.where((e)=>clipped.contains(e.object.id)).fold<int>(0,(sum,e)=>sum+
          memberDistanceWork(e.page.length, scribble.length - 1)),
        'limit':memberMaxDistanceChecks});
      final features = context?.features(''')
    predictor = (source / 'scribble_range/range_predictor.dart').read_text(encoding='utf-8')
    function = predictor[predictor.index('double _score('):predictor.index('double _quantize(')]
    text += '\n' + function.replace('double _score(', 'double researchForestScore(')
    p.write_text(text, encoding='utf-8')
    (output / 'probe_test.dart').write_text(TEST, encoding='utf-8')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--source', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    stage(args.source, args.output)
