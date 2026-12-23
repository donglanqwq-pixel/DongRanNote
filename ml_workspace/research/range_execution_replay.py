"""Private p1-only per-observation execution fixture and object-level report."""
import argparse
from collections import Counter
import gzip
import json
from pathlib import Path

from ml_workspace.datasets.study import load_study
from ml_workspace.research.body_context import load_notebook
from ml_workspace.research.scope_geometry import PolygonRegion


def read(path):
    if str(path).endswith('.gz'):
        with gzip.open(path, 'rt', encoding='utf-8') as f:
            return json.load(f)
    return json.loads(Path(path).read_text(encoding='utf-8'))


def build_fixture(manifest):
    study = load_study(manifest)
    root = Path(manifest).resolve().parent.parent
    artifacts = study.manifest['artifacts']
    def artifact(key):
        return read(root / artifacts[key]['path'])
    proof, canonical = artifact('legacy_b1_source_proof'), artifact('canonical_targets')
    strict, corrected = artifact('strict_b3_derived_targets'), artifact('corrected_segmented_replay')
    repairs = artifact('action_normalization_repairs')
    scope_repairs = repairs.get('scope_repairs', {})
    consumed_scope_repairs = set()
    contexts = artifact('body_context')
    mapping = {p['old_id']: p['active_id'] for p in proof['old_evidence_to_active']}
    books = {
        'B1': load_notebook(root / artifacts['managed_supplementary_parent']['path'], proof['sources']['managed_parent']['member_id']),
        'B2': load_notebook(root / artifacts['managed_p1_b2_canonical_r3']['path']),
        'B3': load_notebook(root / artifacts['managed_p1_b3_annotation']['path']),
    }
    pages, scopes = {}, {}
    for group, note in books.items():
        for pi, p in enumerate(note['pages']):
            pages[p['id']] = dict(group=group, page_index=pi, width=p['width'], height=p['height'], objects=[], truths={})
    for group, tag in [('B1', '10.25'), ('B2', '10.30')]:
        for pi, p in enumerate(books[group]['pages']):
            bodies = [b for b in canonical['bodies'] if b['tag'] == tag and b['pageIndex'] == pi]
            if not bodies:
                continue
            offset = bodies[0]['bboxDoc'][1] - bodies[0]['bboxLocal'][1]
            for s in canonical['scopes']:
                if s['tag'] != tag or pi+1 not in s['pagesHuman1']:
                    continue
                sources = [mapping.get(o['id'], o['id']) if group == 'B1' else o['id'] for o in s['originObjects']]
                scopes[(p['id'], s['scopeId'])] = dict(id=s['scopeId'], sources=sources, points=[[x, y-offset] for x,y in s['pointsDoc']])
            for b in bodies:
                if group == 'B1' and b['bodyId'] not in mapping:
                    # Eight page-5 canonical IDs lack old-evidence identity; no positive observation uses that page.
                    continue
                key = mapping[b['bodyId']] if group == 'B1' else b['bodyId']
                decision = b.get('userDecision')
                truth = ('delete_inside_only' if decision == 'delete_inside_only' else
                         'optional' if decision == 'excluded_optional_intent_guess' else
                         'delete_whole' if b['targetTruth'] else
                         'protect' if b['tier'] == 'non_target' else 'unresolved')
                pages[p['id']]['truths'][key] = dict(truth=truth, scope_ids=[s['scopeId'] for s in b['scopeCandidates']], tier=b['tier'], source_id=b['bodyId'], user_decision=decision, user_decision_basis=b.get('userDecisionBasis'), label_source='canonical_targets')
    for b in strict['bodies']:
        pages[b['page_id']]['truths'][b['object_id']] = dict(truth=b['target'] or b['classification'], scope_ids=b['enclosing_scope_ids'], source_id=b['object_id'], label_source='strict_reference_enclosure')
    for s in strict['scopes']:
        decision = scope_repairs.get(s['scope_id'])
        points = s['points_doc']
        if decision:
            from ml_workspace.research.normalize_actions import reviewed_scope_points
            points = reviewed_scope_points(s, decision)
            consumed_scope_repairs.add(s['scope_id'])
        for pi in s['page_indexes']:
            p = books['B3']['pages'][pi]
            # The shared inventory uses cumulative source page heights.
            offset = sum(q['height']+24 for q in books['B3']['pages'][:pi])
            xoffset = (max(q['width'] for q in books['B3']['pages'])-p['width'])/2
            scopes[(p['id'], s['scope_id'])] = dict(id=s['scope_id'], sources=[k.split(':')[-1] for k in s['source_keys']], points=[[x-xoffset,y-offset] for x,y in points],
                source_points=[[x-xoffset,y-offset] for x,y in s['points_doc']],
                source_geometry_state=s['geometry_state'], repair=decision,
                review_required=not s['usable_for_enclosure'] and not decision)
    if consumed_scope_repairs != set(scope_repairs):
        raise ValueError('Scope repair references an unknown source scope')
    for note in books.values():
        for p in note['pages']:
            pages[p['id']]['objects'] = [o for o in p['objects'] if o['id'] in pages[p['id']]['truths']]
            if len(pages[p['id']]['objects']) != len(pages[p['id']]['truths']):
                raise ValueError('Incomplete body identity mapping')
    positive = {r['row_id']: r for r in study.rows if r['label'] == 1 and r.get('annotation_author_id') == 'p1' and r['book_group'] in books}
    confirmed = [g for g in corrected['gestures'] if g['physical_gesture_denominator_eligible']]
    replaced = {k for g in confirmed for k in g['source_row_ids']}
    units = []
    for r in positive.values():
        if r['row_id'] in replaced:
            continue
        binding = contexts['bindings'][r['row_id']]
        page_id = contexts['pages'][binding['page_key']]['page_id']
        if r['book_group']=='B1':
            pi=next(p['page_index'] for p in proof['positive_rows_to_active'] if p['row_id']==r['row_id'])
            page_id=books['B1']['pages'][pi]['id']
        units.append(dict(id=r['row_id'], group=r['book_group'], identity='stored_observation_only', source_rows=[r['row_id']], fragments=[dict(page_id=page_id, points=r['points'], ms=r['duration_ms'], target=r['has_ink_targets'])], purple_sources=[]))
    for g in confirmed:
        fragments = []
        for i,s in enumerate(g['segments']):
            if i and g['joins'][i-1]['state'] == 'exact_seam' and fragments[-1]['page_id'] == s['page_id']:
                fragments[-1]['points'].extend(s['points_page'][1:])
                fragments[-1]['ms'] = s['samples6'][-1][2] - fragments[-1]['start']
            else:
                fragments.append(dict(page_id=s['page_id'], points=list(s['points_page']), ms=s['samples6'][-1][2]-s['samples6'][0][2], start=s['samples6'][0][2], target=positive[s['source_row_id']]['has_ink_targets']))
        units.append(dict(id=g['gesture_id'], group='B1', identity=g['identity_status'], completeness=g['trajectory_completeness'], source_rows=g['source_row_ids'], fragments=fragments, purple_sources=[p['object_id'] for p in g['purple_sources']]))
    for u in units:
        associations = {}
        for f in u['fragments']:
            for (page_id,sid),s in scopes.items():
                if page_id != f['page_id']:
                    continue
                rel = PolygonRegion(s['points']).relation(f['points'])
                explicit = bool(set(u['purple_sources']) & set(s['sources']))
                if explicit or (not u['purple_sources'] and (rel['inside_ratio'] >= .05 or rel['boundary_touched'])):
                    associations[(page_id,sid)] = dict(page_id=page_id, scope_id=sid, explicit=explicit, **rel)
        u['associations'] = list(associations.values())
        u['scope_state'] = 'confirmed_purple' if u['purple_sources'] else 'single_scope_reference' if len(associations)==1 else 'multiple_scope_unresolved' if associations else 'no_scope_unresolved'
    if len(replaced) != sum(len(g['source_row_ids']) for g in confirmed):
        raise ValueError('Confirmed source rows overlap')
    if len(units) != len(positive)-len(replaced)+len(confirmed):
        raise ValueError('Incomplete source row accounting')
    payload = dict(schema=1, policy='p1 B1/B2 canonical and B3 strict-derived only; independent observations; exact seams only; no gap connector; forced execution separate from gate', pages=pages, units=units, scopes=[dict(page_id=k[0], **s) for k,s in scopes.items()], source=dict(manifest=str(manifest), corrected=artifacts['corrected_segmented_replay'], b1_limit=proof['boundaries']))
    # All range evaluation uses the author-confirmed action unit. The legacy
    # observations above are provenance input, never a scoring denominator.
    from ml_workspace.research.normalize_actions import normalize, source_segments
    payload = normalize(payload, repairs, source_segments(manifest))
    return payload


def prepare(manifest, output):
    payload = build_fixture(manifest)
    with gzip.open(output,'xt',encoding='utf-8') as f:
        json.dump(payload,f,separators=(',',':'),allow_nan=False)
    print(json.dumps(dict(actions=len(payload['units']),
        groups=dict(Counter(u['group'] for u in payload['units'])),
        normalization=payload['normalization']['statuses'])))


def summarize(input_path, result_path, output):
    data, result = read(input_path), read(result_path)
    summary = {}
    changes, residuals, protected_changes, unresolved_changes, inside_only = [], [], [], [], []
    scope_map={(s['page_id'],s['id']):s for s in data['scopes']}
    for group in ['B1','B2','B3']:
        rows = [r for r in result['units'] if r['group']==group]
        counts = Counter()
        for r in rows:
            counts['units'] += 1
            counts['gate_standard_positive'] += r['gate_standard']
            for o in r['objects']:
                original=result.get('original_geometry',{}).get(o.get('geometry_key'),o.get('original'))
                if o['baseline']!=o['candidate']:
                    changes.append(dict(unit=r['id'],group=group,object_id=o['object_id'],truth=o['truth'],baseline=o['baseline'],candidate=o['candidate'],original=original))
                for variant in ['baseline','candidate']:
                    v=o[variant]
                    fragments=v['remaining_fragments'] if v['status']!='unchanged' else [original]
                    if o['truth']=='delete_whole' and v['status']!='full':
                        residuals.append(dict(unit=r['id'],group=group,object_id=o['object_id'],variant=variant,status=v['status'],fragments=fragments))
                    if v['status']!='unchanged':
                        item=dict(unit=r['id'],group=group,object_id=o['object_id'],variant=variant,status=v['status'],original=original)
                        if o['truth']=='protect': protected_changes.append(item)
                        elif o['truth'] not in ['delete_whole','delete_inside_only','optional']: unresolved_changes.append(dict(truth=o['truth'],**item))
                    if o['truth']=='delete_inside_only':
                        sid=o['reference']['scope_ids'][0]
                        region=PolygonRegion(scope_map[(o['page_id'],sid)]['points'])
                        def lengths(parts):
                            inside=outside=0
                            for p in parts:
                                rel=region.relation(p['points'])
                                inside+=rel['inside_length'];outside+=rel['total_length']-rel['inside_length']
                            return dict(inside=inside,outside=outside)
                        inside_only.append(dict(unit=r['id'],object_id=o['object_id'],variant=variant,original=lengths([original]),remaining=lengths(fragments)))
                for variant in ['baseline','candidate']:
                    v=o[variant]
                    counts[f'{variant}:{o["truth"]}:{v["status"]}']+=1
                    if o['truth']=='delete_whole' and v['status']!='full':
                        pieces=v['remaining_fragments'] if v['status']!='unchanged' else [original]
                        counts[f'{variant}:whole_target_remaining_small_fragments']+=sum(x['length']<=12 for x in pieces)
        summary[group]=dict(counts)
    output = Path(output)
    diagnostics=[]
    for r in result['units']:
        truths={o['object_id']:o['truth'] for o in r['objects']}
        for e in r.get('owned_member_diagnostics',[]):
            diagnostics.append(dict(unit=r['id'],truth=truths[e['object_id']],
                connected_whole_target_ids=[k for k in e['component_object_ids'] if truths.get(k)=='delete_whole'],**e))
    report=dict(summary=summary,changes=changes,residuals=residuals,protected_changes=protected_changes,unresolved_changes=unresolved_changes,inside_only=inside_only,owned_member_diagnostics=diagnostics,confirmed=[r for r in result['units'] if r['identity']=='user_confirmed_per_scope'])
    with gzip.open(output,'xt',encoding='utf-8') as f: json.dump(report,f,ensure_ascii=False,separators=(',',':'))
    output.with_suffix('').with_suffix('.md').write_text('# p1 per-gesture/object execution\n\n'+json.dumps(summary,ensure_ascii=False,indent=2)+'\n\nUnits retain all page body objects. Canonical `protect` changes are damage; B3 `unassigned`/`boundary_unresolved` changes are unresolved, not asserted false positives. Small residual means displayed centerline length <=12 page units, a diagnostic size only. Neighbor-line/word-tail identities require visual review; the report exposes every changed protected/unassigned object and its bounds. Inside-only centerline geometry is reported separately. Counts are object-unit pairs, not corpus-union recall.\n',encoding='utf-8')
    print(json.dumps(summary))


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('action',choices=['prepare','summarize'])
    parser.add_argument('--manifest',default='ml_workspace/datasets/labels/erase-study-current.json')
    parser.add_argument('--input')
    parser.add_argument('--result')
    parser.add_argument('--output',required=True)
    a=parser.parse_args()
    if a.action=='prepare': prepare(a.manifest,a.output)
    else: summarize(a.input,a.result,a.output)


if __name__=='__main__':
    main()

