"""Read-only native mechanism evidence for every frozen residual pair."""
import argparse
from collections import Counter
import gzip
import json
from pathlib import Path
import subprocess

from ml_workspace.research.frozen_acceptance import ROOT, verify
from ml_workspace.research.range_execution_replay import read
from ml_workspace.research.range_call_gate_probe import stage as stage_gate
from ml_workspace.research.trace_selection_generator import replace_once

BASE = ROOT / 'ml_workspace/datasets/processed/external-continuation-20261120/frozen-acceptance-20261121'

TEST = r'''
import 'dart:convert';
import 'dart:io';
import 'dart:ui';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/geometry.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/scribble_eraser.dart' as production;
import 'instrumented/traced_eraser.dart' as probe;

List<dynamic> complete(List<NoteObject> objects)=>[
 for(final object in objects)object.toJson()..remove('id')
];
Map<String,dynamic> geometry(NoteObject object) {
 final points=[for(final s in inkDisplaySamples(object))objectToPage(object,s.point.offset)];
 var length=0.0;
 for(var i=1;i<points.length;i++)length+=(points[i]-points[i-1]).distance;
 final b=objectBounds(object);
 return {'length':length,'bounds':[b.left,b.top,b.right,b.bottom],
  'points':[for(final p in points)[p.dx,p.dy]]};
}
void main(){
 TestWidgetsFlutterBinding.ensureInitialized();
 test('all frozen residual scenes preserve complete native and saved outcomes',(){
  final input=jsonDecode(utf8.decode(gzip.decode(File(const String.fromEnvironment('TRACE_INPUT')).readAsBytesSync())));
  final output=File(const String.fromEnvironment('TRACE_OUTPUT'));expect(output.existsSync(),false);
  final rows=<Map<String,dynamic>>[];
  var observations=0;
  for(final scene in input['scenes']) {
   final objects=[for(final o in input['pages'][scene['page_key']]['objects'])NoteObject.fromJson(o)];
   final path=[for(final p in scene['points'])Offset(p[0]*1.0,p[1]*1.0)];
   final original=jsonEncode([for(final o in objects)o.toJson()]);
   final current=production.eraseScribbleInk(objects,path);
   expect(jsonEncode([for(final o in objects)o.toJson()]),original,reason:'production source mutation');
   probe.researchSelectionTrace.clear();
   final traced=probe.eraseScribbleInk(objects,path);
   expect(complete(traced.objects),complete(current.objects),reason:scene['unit']);
   expect(traced.aborted,current.aborted);
   expect(jsonEncode([for(final o in objects)o.toJson()]),original,reason:'probe source mutation');
   expect(current.aborted,scene['expected_aborted']);
   final known={for(final o in objects)o.id};
   final surviving=<String,List<NoteObject>>{};String? parent;
   for(final object in current.objects) {
    if(known.contains(object.id))parent=object.id;
    expect(parent,isNotNull);surviving.putIfAbsent(parent!,()=>[]).add(object);
   }
   final statuses=<String,String>{};
   for(final object in objects) {
    final left=surviving[object.id]??[];
    final unchanged=left.length==1&&identical(left.single,object);
    final actual={'status':left.isEmpty?'full':unchanged?'unchanged':'partial',
      'remaining_count':left.length,'remaining_fragments':unchanged?<dynamic>[]:[for(final o in left)geometry(o)]};
    expect(actual,scene['expected'][object.id],reason:'saved complete geometry ${scene['unit']} ${object.id}');
    statuses[object.id]=actual['status'] as String;
    observations++;
   }
   rows.add({'unit':scene['unit'],'page_id':scene['page_id'],'population':scene['population'],
    'complete_native_equal':true,'complete_saved_equal':true,'source_unchanged':true,
    'aborted':current.aborted,'objects_checked':objects.length,'statuses':statuses,
    'trace':List.of(probe.researchSelectionTrace)});
   if(rows.length%10==0)print('Scenes checked ${rows.length}/${input['scenes'].length}');
  }
  output.writeAsBytesSync(gzip.encode(utf8.encode(jsonEncode({'scenes':rows,'object_observations':observations}))));
 },timeout:const Timeout(Duration(minutes:20)));
}
'''


def write_new(path, value):
    if str(path).endswith('.gz'):
        with gzip.open(path, 'xt', encoding='utf-8') as stream:
            json.dump(value, stream, ensure_ascii=False, allow_nan=False)
    else:
        with path.open('x', encoding='utf-8') as stream:
            json.dump(value, stream, ensure_ascii=False, indent=2, allow_nan=False)


def prepare(output):
    checkpoint = read(BASE/'checkpoint.json.gz')
    before = verify(checkpoint)
    if output.exists():
        raise FileExistsError('Use a fresh trace directory')
    inventory = read(BASE/'range-inventory.json')
    residuals = inventory['residuals']
    assert len(residuals) == 101
    pages, scenes, unavailable = {}, [], []
    for population in ('old', 'new'):
        fixture = read(ROOT/inventory['sources'][population+'_fixture'])
        replay = read(ROOT/inventory['sources'][population+'_replay'])
        units = {u['id']:u for u in fixture['units']}
        saved = {u['id']:u for u in replay['units']}
        targets = [r for r in residuals if r['cohort'].startswith(population)]
        for uid in sorted({r['unit'] for r in targets}):
            unit = units[uid]
            requested = [r for r in targets if r['unit'] == uid]
            if len(unit['fragments']) != 1 or any(j['state']=='unobserved_gap' for j in unit.get('joins', [])):
                unavailable.extend(dict(id=r['id'],reason='not_one_observed_continuous_page_fragment') for r in requested)
                continue
            fragment = unit['fragments'][0]
            page = fragment['page_id']
            assert all(r['page_id']==page for r in requested)
            page_key = population+':'+page
            pages[page_key] = fixture['pages'][page]
            expected = {o['object_id']:o['candidate'] for o in saved[uid]['objects'] if o['page_id']==page}
            assert set(expected)=={o['id'] for o in pages[page_key]['objects']}
            scenes.append(dict(unit=uid,page_id=page,page_key=page_key,population=population,
                points=fragment['points'],expected=expected,expected_aborted=bool(saved[uid]['candidate_aborts'])))
    output.mkdir(parents=True)
    write_new(output/'before-verify.json',before)
    write_new(output/'input.json.gz',dict(pages=pages,scenes=scenes,unavailable=unavailable))
    stage_gate(ROOT/'lib/core',output/'instrumented')
    target=output/'instrumented/traced_eraser.dart'
    source=target.read_text(encoding='utf-8')
    source=replace_once(source,'  final output = <NoteObject>[];', '''  researchSelectionTrace.add({'stage':'diagnostic_rows_snapshot',
    'rows':diagnosticRows,'reserved':reserved.toList(),
    'recall_anchors':recallAnchors.toList(),'ownership_work':ownershipBudget.used,
    'continuous':continuous,'row_completed':rowCompleted});
  final output = <NoteObject>[];''')
    target.write_text(source,encoding='utf-8')
    (output/'residual_trace_test.dart').write_text(TEST,encoding='utf-8')
    return inventory,unavailable


def summarize(output, inventory, unavailable, native_name='native-traces.json.gz', version=2):
    native=read(output/native_name)
    scenes={(s['unit'],s['page_id']):s for s in native['scenes']}
    findings=[]
    for residual in inventory['residuals']:
        row=dict(residual)
        scene=scenes.get((row['unit'],row['page_id']))
        if scene is None:
            row['native_state']='unavailable'
            row['reason']=next(u['reason'] for u in unavailable if u['id']==row['id'])
            findings.append(row)
            continue
        oid=row['object_id']
        trace=scene['trace']
        base=next((t for t in trace if t['stage']=='base_geometric_ownership'),None)
        final=next((t for t in trace if t['stage']=='final_result'),None)
        large=next((t for t in trace if t['stage']=='large_sweep_branch' and t['selected'] is not None),None)
        large_blocks=[t for t in trace if t['stage']=='large_block_vote' and oid in t.get('members',[])]
        snapshot=next((t for t in trace if t['stage']=='diagnostic_rows_snapshot'),None)
        diag=snapshot['rows'] if snapshot else []
        entry=next((e for d in diag if d['stage']=='before_rows' for e in d['entries'] if e['id']==oid),None)
        scores=[t for t in trace if t['stage']=='potential_range_score' and t['id']==oid]
        proposals=[t['stage'] for t in trace if oid in t.get('proposed',[])]
        rows=[d for d in diag if d['stage']=='row' and oid in d.get('members',[])]
        row.update(native_state='checked',native_status=scene['statuses'][oid],
            trace_reference=dict(path=native_name,unit=row['unit'],page_id=row['page_id']),
            mechanism_flags=dict(
                base_state='whole' if base and oid in base['whole'] else 'partial' if base and oid in base['partial'] else 'unselected' if base else 'not_entered_large_sweep' if large else 'base_snapshot_unavailable',
                final_selection='whole' if final and oid in final['whole'] else 'partial' if final and oid in final['partial'] else 'unselected' if final else 'whole' if large and oid in large['selected'] else 'unselected' if large else 'unselected' if snapshot and snapshot.get('return_path')=='early_unchanged' else 'final_snapshot_unavailable',
                execution_branch='large_sweep:'+large['kind'] if large else 'geometric_ownership_and_completion',
                large_block_memberships=len(large_blocks),
                large_block_core_memberships=sum(oid in b['core'] for b in large_blocks),
                large_block_vote_references=[i for i,t in enumerate(trace) if t['stage']=='large_block_vote' and oid in t.get('members',[])],
                diagnostic_snapshot_state='collected' if snapshot else 'not_entered_large_sweep' if large else 'not_collected',
                entry_present=entry is not None if snapshot else None,
                vertical_reachable=entry.get('vertical_reachable') if entry else None,
                turn_available=entry.get('turn') is not None if entry else None,
                production_member_motion_available=entry.get('member_motion') is not None if entry else None,
                row_memberships=len(rows) if snapshot else None,
                anchored_row_memberships=sum(bool(d['anchors']) for d in rows) if snapshot else None,
                proposal_stages=proposals,
                reserved=oid in snapshot['reserved'] if snapshot else None,
                potential_score_state=scores[0]['state'] if scores else 'not_entered_large_sweep' if large else 'not_measured_by_partial_only_probe'),
            potential_score=scores[0] if scores else None,
            production_budget_rows=[d for d in diag if d['stage'] in ('member_budget','learned_budget','row_end')],
            initial_feature_gates=[t for t in trace if t['stage']=='initial_feature_gate'])
        assert row['native_status']==row['status']
        findings.append(row)
    after=verify(read(BASE/'checkpoint.json.gz'))
    summary=dict(residual_pairs=len(findings),checked_pairs=sum(r['native_state']=='checked' for r in findings),
        unavailable_pairs=len(unavailable),scenes_checked=len(scenes),object_observations=native['object_observations'],
        complete_native_outputs_equal=True,complete_saved_outputs_equal=True,source_objects_unchanged=True,
        cohorts=dict(Counter(r['cohort'] for r in findings)),
        execution_branches=dict(Counter(r['mechanism_flags']['execution_branch'] for r in findings if r['native_state']=='checked')),
        base_states=dict(Counter(r['mechanism_flags']['base_state'] for r in findings if r['native_state']=='checked')),
        potential_score_states=dict(Counter(r['mechanism_flags']['potential_score_state'] for r in findings if r['native_state']=='checked')),
        proposal_pairs=sum(bool(r['mechanism_flags']['proposal_stages']) for r in findings if r['native_state']=='checked'),
        prior_causes=dict(Counter(r['cause'] for r in findings)),
        preserved_boundary_unresolved=sum(r['label_basis'].get('replay_previous_truth')=='boundary_unresolved' for r in findings),
        before_verify=read(output/'before-verify.json'),after_verify=after,
        labels_changed=False,causes_reassigned=False,training_run=False,production_budget_changed=False)
    write_new(output/f'after-verify-v{version}.json',after)
    write_new(output/f'findings-v{version}.json',dict(summary=summary,rows=findings,unavailable=unavailable))
    print(json.dumps(summary))


def repair_early_snapshots(output):
    """Recheck only scenes whose original base trace lacked the final snapshot."""
    before=verify(read(BASE/'checkpoint.json.gz'))
    original_dir=BASE/'residual-native-trace-v1'
    original_native=read(original_dir/'native-traces.json.gz')
    affected={
        (scene['unit'],scene['page_id']) for scene in original_native['scenes']
        if any(t['stage']=='base_geometric_ownership' for t in scene['trace'])
        and not any(t['stage']=='diagnostic_rows_snapshot' for t in scene['trace'])
    }
    source_input=read(original_dir/'input.json.gz')
    scenes=[s for s in source_input['scenes'] if (s['unit'],s['page_id']) in affected]
    assert len(scenes)==len(affected) and scenes
    if output.exists():
        raise FileExistsError('Use a fresh early-snapshot directory')
    output.mkdir(parents=True)
    write_new(output/'before-verify.json',before)
    write_new(output/'input.json.gz',dict(
        pages={s['page_key']:source_input['pages'][s['page_key']] for s in scenes},
        scenes=scenes,unavailable=[]))
    stage_gate(ROOT/'lib/core',output/'instrumented')
    target=output/'instrumented/traced_eraser.dart'
    source=target.read_text(encoding='utf-8')
    snapshot="""  researchSelectionTrace.add({'stage':'diagnostic_rows_snapshot',
    'rows':diagnosticRows,'reserved':reserved.toList(),
    'recall_anchors':recallAnchors.toList(),'ownership_work':ownershipBudget.used,
    'continuous':continuous,'row_completed':rowCompleted});
"""
    source=replace_once(source,'  final output = <NoteObject>[];',
        snapshot+'  final output = <NoteObject>[];')
    early=snapshot.replace("'rows':diagnosticRows", "'return_path':'early_unchanged','rows':diagnosticRows")
    source=replace_once(source,
        '  if (removed.isEmpty && clipped.isEmpty) return unchanged(entries.length);',
        '  if (removed.isEmpty && clipped.isEmpty) {\n'+early+
        '    return unchanged(entries.length);\n  }')
    target.write_text(source,encoding='utf-8')
    (output/'residual_trace_test.dart').write_text(TEST,encoding='utf-8')
    run_native(output)
    supplemental=read(output/'native-traces.json.gz')
    replacements={(s['unit'],s['page_id']):s for s in supplemental['scenes']}
    assert set(replacements)==affected
    for key, scene in replacements.items():
        previous=next(s for s in original_native['scenes'] if (s['unit'],s['page_id'])==key)
        assert scene['statuses']==previous['statuses']
        assert scene['aborted']==previous['aborted']
        assert sum(t['stage']=='diagnostic_rows_snapshot' for t in scene['trace'])==1
    merged=dict(original_native)
    merged['scenes']=[replacements.get((s['unit'],s['page_id']),s) for s in original_native['scenes']]
    merged['provenance']={
        'original_native':str(original_dir/'native-traces.json.gz'),
        'supplemental_native':'native-traces.json.gz',
        'supplemental_scene_keys':[dict(unit=u,page_id=p) for u,p in sorted(affected)],
        'only_affected_scenes_replayed':True}
    write_new(output/'merged-native-traces.json.gz',merged)
    inventory=read(BASE/'range-inventory.json')
    summarize(output,inventory,[],native_name='merged-native-traces.json.gz',version=3)
    findings=read(output/'findings-v3.json')
    affected_rows=[r for r in findings['rows'] if (r['unit'],r['page_id']) in affected]
    correction=dict(
        supplemental_scenes=len(affected),supplemental_object_observations=supplemental['object_observations'],
        affected_residual_pairs=len(affected_rows),
        entries_present=sum(r['mechanism_flags']['entry_present'] is True for r in affected_rows),
        entries_absent=sum(r['mechanism_flags']['entry_present'] is False for r in affected_rows),
        row_memberships=dict(Counter(r['mechanism_flags']['row_memberships'] for r in affected_rows)),
        member_motion_available=sum(r['mechanism_flags']['production_member_motion_available'] is True for r in affected_rows),
        learned_budget_states=dict(Counter(str(d['allowed']) for r in affected_rows for d in r['production_budget_rows'] if d['stage']=='learned_budget')),
        member_budget_states=dict(Counter(str(d['allowed']) for r in affected_rows for d in r['production_budget_rows'] if d['stage']=='member_budget')),
        rows=[dict(id=r['id'],mechanism_flags=r['mechanism_flags'],production_budget_rows=r['production_budget_rows']) for r in affected_rows])
    write_new(output/'correction-summary.json',correction)
    print(json.dumps({k:v for k,v in correction.items() if k!='rows'}))


def run_native(output):
    command=['flutter','test','--no-pub',str(output/'residual_trace_test.dart'),
        '--dart-define=TRACE_INPUT='+str(output/'input.json.gz'),
        '--dart-define=TRACE_OUTPUT='+str(output/'native-traces.json.gz'),'--reporter=expanded']
    with (output/'native-test.log').open('x',encoding='utf-8') as log:
        result=subprocess.run(command,cwd=ROOT,stdout=log,stderr=subprocess.STDOUT,shell=True)
    write_new(output/'execution.json',dict(command=command,exit_code=result.returncode))
    if result.returncode:
        verify(read(BASE/'checkpoint.json.gz'))
        raise SystemExit(result.returncode)


ROUTE_COUNTS = {
    'large_sweep_not_selected': 23,
    'outside_completion_entries': 1,
    'neither_vertical_nor_clipped_candidate': 37,
    'vertical_initial_distance_budget_denied': 2,
    'partial_member_motion_budget_denied': 5,
    'production_motion_without_valid_row_end': 15,
    'both_fixed_range_scores_below_threshold': 12,
    'supplement_geometry_support_not_authorized': 6,
}


def observation_key(row):
    return row['unit'], row['page_id'], row['object_id']


def unique_index(rows, key, name, expected=None):
    result={}
    for row in rows:
        identity=key(row)
        if identity in result:
            raise ValueError(f'Duplicate {name} key: {identity}')
        result[identity]=row
    if expected is not None and set(result)!=set(expected):
        raise ValueError(f'{name} coverage mismatch: missing={set(expected)-set(result)}, extra={set(result)-set(expected)}')
    return result


def classify_routes(inventory, findings, native, scores, predicates):
    """Apply the approved mutually exclusive observational route conditions."""
    expected=unique_index(inventory['residuals'],observation_key,'inventory')
    if len(expected)!=101:
        raise ValueError('Expected all 101 frozen residual pairs')
    rows=unique_index(findings['rows'],observation_key,'findings',expected)
    scored=unique_index(scores['rows'],observation_key,'scores',expected)
    partial_keys={k for k,r in rows.items() if r['status']=='partial'}
    partial=unique_index(predicates['rows'],observation_key,'partial predicates',partial_keys)
    scenes=unique_index(native['scenes'],lambda s:(s['unit'],s['page_id']),'native scenes',
        {(k[0],k[1]) for k in expected})
    primary_threshold=scores['primary_threshold']
    supplement_threshold=scores['supplement_threshold']
    if (primary_threshold!=predicates['range_primary_threshold'] or
            supplement_threshold!=predicates['range_supplement_threshold']):
        raise ValueError('Fixed range threshold sources disagree')
    results=[]
    for key,row in rows.items():
        original=expected[key]
        if row['cause']!=original['cause'] or row['label_basis']!=original['label_basis']:
            raise ValueError('Original label or cause drift')
        scene=scenes[key[:2]]
        oid=key[2]
        trace=scene['trace']
        if not all(scene[k] for k in ('complete_native_equal','complete_saved_equal','source_unchanged')):
            raise ValueError('Native equivalence evidence missing')
        assert scene['statuses'][oid]==row['status']==scored[key]['original_status']
        snapshots=[t for t in trace if t['stage']=='diagnostic_rows_snapshot']
        assert len(snapshots)<=1
        snapshot=snapshots[0] if snapshots else None
        diag=snapshot['rows'] if snapshot else []
        before=[d for d in diag if d['stage']=='before_rows']
        assert not snapshot or len(before)==1
        entries=unique_index(before[0]['entries'],lambda e:e['id'],'native entries') if before else {}
        entry=entries.get(oid)
        large=[t for t in trace if t['stage']=='large_sweep_branch' and t['selected'] is not None]
        assert len(large)<=1
        large_path=bool(large)
        ends=[d for d in diag if d['stage']=='row_end']
        valid_end=len(ends)==1 and all(ends[0].get(k) is False for k in
            ('row_failed','row_budget','split_budget','glyph_budget'))
        memberships=[d for d in diag if d['stage']=='row' and oid in d['members']]
        motion=entry is not None and entry.get('member_motion') is not None
        clipped=entry is not None and entry['clipped'] is True
        vertical=entry is not None and entry['vertical_reachable'] is True
        member_budgets=[d for d in diag if d['stage']=='member_budget']
        initial=[t for t in trace if t['stage']=='initial_feature_gate']
        score=scored[key]
        actual=score['state']=='actual_feature_vector_scored'
        support=clipped or any(d['anchors'] for d in memberships)
        if actual:
            assert motion and score['completed_row_evidence']==valid_end
            assert score['geometry_support']==bool(support)
            assert score['vertical_reachable']==vertical and score['clipped']==clipped
            assert score['primary_accepted']==(score['primary']>=primary_threshold)
            assert score['supported_supplement_accepted']==(bool(support) and score['supplement']>=supplement_threshold)
            assert not score['primary_accepted'] and not score['supported_supplement_accepted']
            assert score['features'][-len(entry['member_motion']):]==entry['member_motion']
        assert motion==actual
        if motion and valid_end:
            assert score['entry_count']<=256 and score['row_membership_count']<=256
            assert entry['removed'] is False and score['removed_at_entry'] is False
            assert oid not in snapshot['reserved'] and score['reserved'] is False
            assert vertical or clipped
        routes={
            'large_sweep_not_selected':large_path,
            'outside_completion_entries':bool(snapshot and entry is None),
            'neither_vertical_nor_clipped_candidate':bool(entry is not None and row['status']=='unchanged' and not vertical and not clipped),
            'vertical_initial_distance_budget_denied':bool(entry is not None and row['status']=='unchanged' and vertical and not motion),
            'partial_member_motion_budget_denied':bool(entry is not None and row['status']=='partial' and not motion),
            'production_motion_without_valid_row_end':bool(motion and not valid_end),
            'both_fixed_range_scores_below_threshold':bool(motion and valid_end and actual and score['primary']<primary_threshold and score['supplement']<supplement_threshold),
            'supplement_geometry_support_not_authorized':bool(motion and valid_end and actual and score['primary']<primary_threshold and score['supplement']>=supplement_threshold and not support),
        }
        matched=[name for name,applies in routes.items() if applies]
        if len(matched)!=1:
            raise ValueError(f'Conflicting or unexplained route {key}: {matched}')
        route=matched[0]
        budget_detail=None
        if large_path:
            assert snapshot is None and oid not in large[0]['selected'] and row['status']=='unchanged'
        if route=='outside_completion_entries':
            assert snapshot is not None and oid not in entries and score['state']=='not_in_completion_entries'
        if route=='neither_vertical_nor_clipped_candidate':
            assert not motion and not entry['removed'] and oid not in snapshot['reserved']
        if route=='vertical_initial_distance_budget_denied':
            assert not clipped and len(member_budgets)==1 and member_budgets[0]['allowed'] is False
            assert len(initial)==1 and initial[0]['work']==477087 and initial[0]['limit']==300000
        if route=='partial_member_motion_budget_denied':
            assert clipped and valid_end
            predicate=partial[key]
            potential=row['potential_score']
            assert potential is not None and potential['state']=='measured'
            assert potential['primary']==predicate['range_primary'] and potential['supplement']==predicate['range_supplement']
            if predicate['runtime_predicate_finding']=='recorded_shared_budget_blocks_potentially_accepted_completion':
                assert len(member_budgets)==1 and member_budgets[0]['allowed'] is False
                assert len(initial)==1 and initial[0]['work']>initial[0]['limit']==300000
                assert predicate['potential_score_passes_either_fixed_threshold'] is True
                assert potential['primary']>=primary_threshold or potential['supplement']>=supplement_threshold
                budget_detail='initial_budget_denied_potential_fixed_score_pass'
            else:
                assert predicate['runtime_predicate_finding']=='combined_distance_budget_denies_nonvertical_query_potential_scores_also_reject'
                combined=predicate['nonvertical_combined_work']
                assert not vertical and combined['combined_work']==309127 and combined['limit']==300000
                assert combined['allowed'] is False and oid in combined['additional_ids']
                assert len(initial)==1 and initial[0]['work']==combined['initial_work']==186914
                assert len(member_budgets)==1 and member_budgets[0]['allowed'] is True
                assert potential['primary']<primary_threshold and potential['supplement']<supplement_threshold
                assert predicate['potential_score_passes_either_fixed_threshold'] is False
                budget_detail='combined_budget_denied_potential_fixed_scores_also_below_threshold'
        if route=='supplement_geometry_support_not_authorized':
            assert not clipped and all(not d['anchors'] for d in memberships)
        if row['status']=='partial' and motion:
            assert partial[key]['production_member_motion_available'] is True
            assert partial[key]['completed_row_evidence']==valid_end
            assert partial[key]['range_primary']==score['primary'] and partial[key]['range_supplement']==score['supplement']
        results.append(dict(
            **{k:row[k] for k in ('id','unit','page_id','object_id','cohort','label_basis','cause','status')},
            runtime_route=route,budget_detail=budget_detail,
            stage_facts=dict(large_sweep=large[0] if large else None,
                diagnostic_snapshot_present=snapshot is not None,entry=entry,
                row_end=ends,row_memberships=memberships,
                initial_feature_gates=initial,member_budgets=member_budgets,
                valid_row_end=valid_end,production_motion_available=motion,
                geometry_support=bool(support) if entry else None,
                large_block_memberships=row['mechanism_flags']['large_block_memberships'],
                large_block_core_memberships=row['mechanism_flags']['large_block_core_memberships']),
            actual_feature_score=dict(score,source_description=
                'production feature vector captured; fixed model score replayed offline') if actual else score,
            partial_runtime_predicate=partial.get(key),
            completion_score_gate_preconditions_satisfied=bool(motion and valid_end),
            trace_reference=dict(path='residual-early-snapshot-v1/merged-native-traces.json.gz',unit=key[0],page_id=key[1])))
    counts=dict(Counter(r['runtime_route'] for r in results))
    if counts!=ROUTE_COUNTS:
        raise ValueError(f'Route counts differ from approved observations: {counts}')
    assert Counter(r['status'] for r in results if r['runtime_route']=='production_motion_without_valid_row_end')=={'partial':9,'unchanged':6}
    assert Counter(r['status'] for r in results if r['runtime_route']=='both_fixed_range_scores_below_threshold')=={'partial':9,'unchanged':3}
    assert Counter(r['budget_detail'] for r in results if r['runtime_route']=='partial_member_motion_budget_denied')=={
        'initial_budget_denied_potential_fixed_score_pass':4,
        'combined_budget_denied_potential_fixed_scores_also_below_threshold':1}
    return dict(role='observed_frozen_range_completion_runtime_routes',
        summary=dict(pairs=len(results),runtime_routes=counts,
            actual_production_motion_vectors=sum(r['stage_facts']['production_motion_available'] for r in results),
            completion_score_gate_precondition_pairs=sum(r['completion_score_gate_preconditions_satisfied'] for r in results),
            labels_changed=False,causes_reassigned=False,flutter_run=False),rows=results)


def summarize_routes(output):
    before=verify(read(BASE/'checkpoint.json.gz'))
    source_paths=dict(inventory=BASE/'range-inventory.json',
        findings=BASE/'residual-early-snapshot-v1/findings-v3.json',
        native=BASE/'residual-early-snapshot-v1/merged-native-traces.json.gz',
        scores=BASE/'range-actual-feature-scores-v1.json',
        predicates=BASE/'partial-runtime-predicates-v2.json')
    inputs={name:read(path) for name,path in source_paths.items()}
    result=classify_routes(**inputs)
    # Exercise duplicate and missing joins through the actual validator.
    mutation_checks={}
    for kind,mutated_rows in (
        ('duplicate',inputs['findings']['rows']+[inputs['findings']['rows'][0]]),
        ('missing',inputs['findings']['rows'][:-1])):
        changed=dict(inputs)
        changed['findings']=dict(inputs['findings'],rows=mutated_rows)
        try:
            classify_routes(**changed)
        except ValueError:
            mutation_checks[kind+'_key_rejected']=True
        else:
            raise ValueError(f'{kind} mutation was not rejected')
    result['sources']={name:str(path.relative_to(ROOT)) for name,path in source_paths.items()}
    result['before_verify']=before
    result['after_verify']=verify(read(BASE/'checkpoint.json.gz'))
    result['mutation_checks']=mutation_checks
    write_new(output,result)
    print(json.dumps(dict(output=str(output),**result['summary'],mutation_checks=mutation_checks)))


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output',type=Path)
    mode=parser.add_mutually_exclusive_group()
    mode.add_argument('--repair-early-snapshots',action='store_true')
    mode.add_argument('--summarize-routes',action='store_true')
    args=parser.parse_args()
    if args.summarize_routes:
        summarize_routes((args.output or BASE/'runtime-route-classification-v1.json').resolve())
        return
    if args.repair_early_snapshots:
        repair_early_snapshots((args.output or BASE/'residual-early-snapshot-v1').resolve())
        return
    output=(args.output or BASE/'residual-native-trace-v1').resolve()
    inventory,unavailable=prepare(output)
    run_native(output)
    summarize(output,inventory,unavailable)


if __name__=='__main__':
    main()

