"""Rank weak purple/body agreement for human review; never generate truth."""
import argparse
from collections import Counter, defaultdict
import gzip
import json
import math
from pathlib import Path
import numpy as np

from ml_workspace.datasets.study import load_study
from ml_workspace.research.scope_assembly import assemble_note, PARTIAL_SCOPE_RATIO
from ml_workspace.research.scope_geometry import PolygonRegion, PolylineSet, length_in_box

BODY_PADDING_RATIO = .25
RED_RADIUS_RATIO = .03
RED_WIDTH_MULTIPLIER = 2.0
MIN_RED_INSIDE_RATIO = .05


def consistency_score(inside_ratio,coverage,gap,radius,density,closure_ratio,has_red=True):
    if not has_red:
        return None
    values=[inside_ratio,coverage,gap,radius,density,closure_ratio]
    if not all(v is not None and math.isfinite(v) for v in values) or radius<=0 or gap<0 or closure_ratio<0:
        raise ValueError('Consistency needs finite valid geometry components')
    if not all(0<=v<=1 for v in [inside_ratio,coverage,density]):
        raise ValueError(f'Fractions and density must be in [0,1]: inside={inside_ratio!r}, coverage={coverage!r}, density={density!r}')
    support=(coverage+math.exp(-gap/radius))/2
    closure=max(0,1-closure_ratio/PARTIAL_SCOPE_RATIO)
    score=inside_ratio*(.25+.75*support)-.25*density*(1-inside_ratio)*(1-support)
    return closure*float(np.clip(score,0,1))


def _box(points):
    p=np.asarray(points,float)
    return np.r_[p.min(axis=0),p.max(axis=0)]


def _overlaps(a,b,padding=0):
    return bool(np.all(a[:2]<=b[2:]+padding) and np.all(a[2:]>=b[:2]-padding))


def _load_gzip(path):
    with gzip.open(path,'rt',encoding='utf-8') as stream:
        return json.load(stream)


def _write(path,value):
    path.write_text(json.dumps(value,ensure_ascii=False,indent=2,allow_nan=False)+'\n',encoding='utf-8')


def triage_groups(analyses,queue):
    scopes={s['scope_id']:s for note in analyses for s in note['scopes']}
    groups={'source_or_association_unresolved':[],'enclosed_weak_red_support':[],
            'partial_boundaries':[],'closure_needs_review':[],'red_only_guards':[]}
    closure_seen=set()
    for row in queue:
        key=row['review_key']
        scope=scopes.get(row.get('scope_id'))
        if row['consistency'] is None:
            groups['source_or_association_unresolved'].append(key)
        if scope and scope['geometry_state']!='closed' and 'invalid_scope_geometry' not in scope['flags'] and scope['scope_id'] not in closure_seen:
            groups['closure_needs_review'].append(key);closure_seen.add(scope['scope_id'])
        if row['kind']!='body':
            continue
        if 0<row['inside_ratio']<.95:
            groups['partial_boundaries'].append(key)
        radius=scope.get('environment',{}).get('red_radius')
        if row['inside_ratio']>=.95 and row['red_coverage']<.05 and radius is not None and row['red_gap'] is not None and row['red_gap']>radius:
            groups['enclosed_weak_red_support'].append(key)
        if row['review_role']=='red_only':
            groups['red_only_guards'].append(key)
    priority=set(k for name,keys in groups.items() if name!='red_only_guards' for k in keys)
    return {'schema_version':1,'role':'review_navigation_not_truth','groups':groups,
            'priority_review_keys':[r['review_key'] for r in queue if r['review_key'] in priority],
            'priority_count':len(priority),'group_counts':{k:len(v) for k,v in groups.items()}}


def _red_paths(note,inventory,rows):
    pages={p['page_id']:p for p in note['pages']}
    by_key={a['source_key']:a for a in note['annotations']}
    result=[]
    for rid,unit in inventory['red_units'].items():
        if unit['annotation_set_id']!=note['annotation_set_id']:
            continue
        row=rows[rid]
        if row['label']!=1 or row.get('annotation_author_id')!=note['annotation_author_id']:
            raise ValueError('Red replay unit identity conflicts with annotation source')
        if not row['points']:
            result.append({'row_id':rid,'points':[],'source_keys':unit['source_keys'],'width':None})
            continue
        points=np.asarray(row['points'],float)+pages[unit['page_id']]['doc_offset']
        widths=[]
        for key in unit['source_keys']:
            obj=by_key[key]['raw_object']
            widths.append(obj['strokeWidth']*max(abs(obj.get('scaleX',1)),abs(obj.get('scaleY',1))))
        result.append({'row_id':rid,'points':points.tolist(),'source_keys':unit['source_keys'],
                       'width':float(np.median(widths)),'bbox':_box(points)})
    return result


def _body_paths(note,cache):
    result=[]
    for page in note['pages']:
        key=page['body_context_key']
        if key not in cache:
            raise ValueError('Annotation body page is missing; provide the explicit page supplement')
        for stroke in cache[key]['strokes']:
            points=np.asarray(stroke['points'],float)+page['doc_offset']
            result.append({'body_key':page['page_id']+':'+stroke['object_id'],
                           'object_id':stroke['object_id'],'page_id':page['page_id'],'page_index':page['page_index'],
                           'source_index':stroke['source_index'],'points':points,'bbox':_box(points),
                           'locked':stroke['locked'],'opacity':stroke['opacity']})
    return result


def review_note(note,inventory,rows,cache):
    assembled=assemble_note(note)
    reds=_red_paths(note,inventory,rows)
    bodies=_body_paths(note,cache)
    scopes,queue,relations=[],[],[]
    supported_red=set()
    for scope in assembled['scopes']:
        record={**scope,'red_links':[],'body_relations':[]}
        common={'scope_id':scope['scope_id'],'annotation_set_id':note['annotation_set_id'],
                'annotation_author_id':note['annotation_author_id'],'body_group':note['body_group'],
                'source_keys':scope['source_keys'],'review_status':'pending','truth':None}
        try:
            region=PolygonRegion(scope['points_doc'])
        except ValueError as error:
            record['flags']=sorted(set(record['flags']+['invalid_scope_geometry']))
            record['scope_consistency']=None
            queue.append({**common,'kind':'scope','body_key':None,'consistency':None,
                          'reasons':record['flags'],'diagnostic':str(error)})
            scopes.append(record)
            continue
        diagonal=scope['bbox_diagonal']
        bounds=_box(scope['points_doc'])
        boundary=PolylineSet([scope['points_doc']+[scope['points_doc'][0]]])
        supporting=[]
        for red in reds:
            if not red['points']:
                continue
            tolerance=max(RED_WIDTH_MULTIPLIER*red['width'],RED_RADIUS_RATIO*diagonal)
            if not _overlaps(red['bbox'],bounds,tolerance):
                continue
            relative=region.relation(red['points'])
            gap=boundary.minimum_distance(red['points'])
            support=relative['inside_ratio']>=MIN_RED_INSIDE_RATIO or relative['boundary_touched']
            if not support and gap>tolerance:
                continue
            record['red_links'].append({'row_id':red['row_id'],'inside_ratio':relative['inside_ratio'],
                                        'boundary_touched':relative['boundary_touched'],'boundary_gap':gap,
                                        'supplies_support':bool(support)})
            if support:
                supporting.append(red);supported_red.add(red['row_id'])
        if not supporting:
            record['flags']=sorted(set(record['flags']+['no_supporting_red_unit']))
        red_set=PolylineSet([r['points'] for r in supporting])
        radius=max(RED_WIDTH_MULTIPLIER*float(np.median([r['width'] for r in supporting])),RED_RADIUS_RATIO*diagonal) if supporting else None
        combined=[scope['points_doc']]+[r['points'] for r in supporting]
        region_box=_box(np.vstack(combined))
        padding=BODY_PADDING_RATIO*diagonal
        query_box=region_box+[-padding,-padding,padding,padding]
        neighbors=[b for b in bodies if _overlaps(b['bbox'],query_box)]
        local_length=sum(length_in_box(b['points'],query_box) for b in neighbors)
        density=local_length/(local_length+2*diagonal) if local_length else 0.0
        record['environment']={'neighbor_count':len(neighbors),'clipped_body_length':local_length,
                               'density':density,'query_box':query_box.tolist(),'red_radius':radius}
        for body in neighbors:
            relative=region.relation(body['points'])
            inside=relative['inside_ratio']
            gap=red_set.minimum_distance(body['points']) if supporting else None
            covered=red_set.coverage(body['points'],radius) if supporting else 0.0
            if inside<=0 and not relative['boundary_touched'] and (gap is None or gap>radius):
                continue
            score=consistency_score(inside,covered,gap,radius,density,scope['closure_ratio'],bool(supporting))
            if 'ambiguous_link_component_not_joined' in scope['flags']:
                score=None
            role='inside_candidate' if inside>=.5 else 'partial_boundary' if inside>0 or relative['boundary_touched'] else 'red_only'
            reasons=[]
            if inside<1:
                reasons.append('partial_or_outside_scope')
            if supporting and covered<.05 and gap>radius:
                reasons.append('weak_red_support')
            if scope['geometry_state']!='closed':
                reasons.append('partial_or_uncertain_closure')
            if not supporting:
                reasons.append('no_supporting_red_unit')
            if body['locked'] or body['opacity']<=0:
                reasons.append('body_not_currently_erasable_or_visible')
            item={**common,'kind':'body','body_key':body['body_key'],'object_id':body['object_id'],
                  'page_id':body['page_id'],'page_index':body['page_index'],'review_role':role,
                  'inside_ratio':inside,'inside_length':relative['inside_length'],'total_length':relative['total_length'],
                  'boundary_touched':relative['boundary_touched'],'red_coverage':covered,'red_gap':gap,
                  'density':density,'closure_ratio':scope['closure_ratio'],'consistency':score,
                  'reasons':sorted(set(reasons+scope['flags']))}
            relations.append(item);queue.append(item);record['body_relations'].append(body['body_key'])
        scores=[r['consistency'] for r in relations if r['scope_id']==scope['scope_id'] and r['consistency'] is not None]
        record['scope_consistency']=min(scores) if scores else None
        if not record['body_relations'] or not supporting or scope['flags']:
            queue.append({**common,'kind':'scope','body_key':None,'consistency':None,
                          'reasons':record['flags'] or ['no_body_candidates']})
        scopes.append(record)
    for red in reds:
        if red['row_id'] not in supported_red:
            queue.append({'kind':'red_without_scope','red_row_id':red['row_id'],'scope_id':None,'body_key':None,
                          'annotation_set_id':note['annotation_set_id'],'annotation_author_id':note['annotation_author_id'],
                          'body_group':note['body_group'],'source_keys':red['source_keys'],'consistency':None,
                          'review_status':'pending','truth':None,'reasons':['no_usable_scope_support']})
    return {'annotation_set_id':note['annotation_set_id'],'assembly':{k:v for k,v in assembled.items() if k!='scopes'},
            'scopes':scopes,'relations':relations,'queue':queue}


def run(manifest,inventory_path,body_context,body_supplement,output):
    output=Path(output)
    if output.exists() and (not output.is_dir() or any(output.iterdir())):
        raise FileExistsError('Use a new empty weak-scope review directory')
    study=load_study(manifest)
    inventory=_load_gzip(inventory_path)
    context=_load_gzip(body_context)
    extra=_load_gzip(body_supplement)
    if context['coordinates']!='page_local' or extra['coordinates']!='page_local' or set(context['pages'])&set(extra['pages']):
        raise ValueError('Body evidence coordinate frames or page identities conflict')
    cache={**context['pages'],**extra['pages']}
    rows={r['row_id']:r for r in study.rows}
    results=[]
    roles=study.manifest.get('research_policy',{}).get('roles')
    for note in inventory['sets']:
        if roles is not None:
            if note['annotation_author_id'] not in roles:
                raise ValueError('Scope inventory author has no declared evaluation role')
            if roles[note['annotation_author_id']]!='nonstandard_test':
                continue
        print('reviewing '+note['annotation_set_id'],flush=True)
        results.append(review_note(note,inventory,rows,cache))
    queue=[r for note in results for r in note['queue']]
    queue.sort(key=lambda r:(-1 if r['consistency'] is None else r['consistency'],r['annotation_set_id'],r.get('scope_id') or '',r.get('body_key') or ''))
    for i,r in enumerate(queue,1):
        r['review_order']=i
        r['review_id']=f'weak-review-{i:05d}'
        r['review_key']=('red-unit:'+r['red_row_id'] if r['kind']=='red_without_scope' else
                         r['scope_id']+'|'+('body:'+r['body_key'] if r['body_key'] is not None else 'scope'))
    if len({r['review_key'] for r in queue})!=len(queue):
        raise ValueError('Review identities must be unique independently of ranking')
    summary={'schema_version':1,'role':'annotation_consistency_not_probability','canonical_truth_modified':False,
             'annotation_sets':len(results),'purple_source_objects':sum(r['assembly']['purple_source_count'] for r in results),
             'derived_scopes':sum(len(r['scopes']) for r in results),'body_relations':sum(len(r['relations']) for r in results),
             'queue_items':len(queue),'unresolved_queue_items':sum(r['consistency'] is None for r in queue),
             'scope_flags':dict(Counter(flag for n in results for s in n['scopes'] for flag in s['flags'])),
             'pending_truth_items':len(queue),'truth_decisions':0}
    output.mkdir(parents=True,exist_ok=True)
    _write(output/'scope-analysis.json',results)
    _write(output/'review-queue.json',queue)
    _write(output/'summary.json',summary)
    _write(output/'triage-groups.json',triage_groups(results,queue))
    return summary


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    for name in ('manifest','inventory','body-context','body-supplement','output'):
        parser.add_argument('--'+name,type=Path,required=True)
    args=parser.parse_args()
    print(json.dumps(run(args.manifest,args.inventory,args.body_context,args.body_supplement,args.output),indent=2))


if __name__=='__main__':
    main()
