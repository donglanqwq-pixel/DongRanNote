"""Score target ownership, preserving reviewed decisions over hand-drawn geometry.

Complete enclosure and disjoint exterior may supply new labels. A crossing or
boundary touch without a reviewed decision stays unresolved: hand-drawn scopes
are not exact cutting masks. Raw inside/outside lengths remain diagnostics.
"""
import argparse
from collections import Counter
from copy import deepcopy
import gzip
import json
from pathlib import Path
import numpy as np
from ml_workspace.research.scope_geometry import PolygonRegion, PolylineSet


CIRCLE_ERROR_POLICY = {
    'id': 'circle_inside_outside_equal_v1',
    'unit': 'object_observation_error',
    'inside_miss_weight': 1,
    'outside_false_delete_weight': 1,
    'comparison': 'minimize_total_errors_on_the_same_reference_inventory',
    'ties': 'equal_quality_score',
    'outside_false_delete_veto': False,
}


def equal_weight_error_score(inside_misses, outside_false_deletions):
    """One missed circle target and one erroneous exterior edit each cost one."""
    for value in (inside_misses, outside_false_deletions):
        if type(value) is not int or value < 0:
            raise ValueError('Circle error counts must be nonnegative integers')
    return {
        'inside_misses': inside_misses,
        'outside_false_deletions': outside_false_deletions,
        'total_errors': inside_misses + outside_false_deletions,
    }


def _object_circle_errors(label, status, original=None, remaining=None):
    if status not in ('full', 'partial', 'unchanged'):
        raise ValueError('Unknown range outcome status')
    if label == 'delete_whole':
        return int(status != 'full'), 0
    if label == 'protect':
        return 0, int(status != 'unchanged')
    if label == 'delete_inside_only':
        # Keep the existing rendered-length tolerance and point semantics.
        # A crossing stroke can contribute one error on each side of the circle.
        missed = remaining['inside'] > 1e-8 or remaining['dot_inside']
        outside_lost = original['outside'] - remaining['outside'] > 1e-8
        if original['inside'] + original['outside'] <= 1e-8:
            outside_lost = not original['dot_inside'] and status != 'unchanged'
        return int(missed), int(outside_lost)
    if label in (None, 'ignore'):
        return 0, 0
    raise ValueError('Unknown scope reference label')


def score_object_errors(rows, variant='candidate', *, executed=True):
    """Score existing circle references; no relabeling or extra protected zone.

    Missing intent means the original objects remain, not that a saved forced
    executor result happened. Unresolved references remain outside the score.
    """
    if variant not in ('baseline', 'candidate') or type(executed) is not bool:
        raise ValueError('Expected a saved outcome variant and boolean execution')
    inside = outside = scored = unresolved = ignored = 0
    for row in rows:
        label = row['training_label']
        status = row['outcomes'][variant] if executed else 'unchanged'
        original = row.get('original')
        remaining = (row.get(variant) if executed and status != 'unchanged'
                     else original)
        missed, erased = _object_circle_errors(label, status, original, remaining)
        inside += missed
        outside += erased
        if label is None:
            unresolved += 1
        elif label == 'ignore':
            ignored += 1
        else:
            scored += 1
    result = equal_weight_error_score(inside, outside)
    if scored == 0:
        result['total_errors'] = None
    return dict(result, scored_object_pairs=scored,
                unresolved_object_pairs=unresolved, ignored_object_pairs=ignored)


def measure(points, regions):
    p = np.asarray(points, float)
    if p.ndim != 2 or p.shape[1] != 2 or len(p) == 0 or not np.isfinite(p).all():
        raise ValueError('Expected finite nonempty page-local XY')
    total = inside = 0.
    fully_interior = all(any(r.contains_interior(q) for r in regions) for q in p)
    for a, b in zip(p[:-1], p[1:]):
        length = float(np.linalg.norm(b-a))
        if not length:
            continue
        total += length
        spans = sorted(span for r in regions for span in r.interior_intervals(a, b))
        if fully_interior:
            # An open-interval endpoint can touch a boundary without contributing
            # exterior length. Another overlapping region may still cover it.
            fully_interior = all(any(r.contains_interior(a+(b-a)*t) for r in regions)
                                 for t in {v for span in spans for v in span})
        end = 0.
        for lo, hi in spans:
            inside += length * max(0., hi-max(lo, end))
            end = max(end, hi)
    dot_inside = total == 0 and any(r.contains_interior(p[0]) for r in regions)
    return {'inside': inside, 'outside': max(0., total-inside), 'dot_inside': dot_inside, 'fully_interior': fully_interior and total-inside<=1e-8}


def read(path):
    opener = gzip.open if str(path).endswith('.gz') else open
    with opener(path, 'rt', encoding='utf8') as stream:
        return json.load(stream)


def compare_candidates(baseline, candidate):
    """Compare saved executor candidates, not their older embedded baselines."""
    if baseline['original_geometry'] != candidate['original_geometry']:
        raise ValueError('Executor comparisons require identical original geometry')
    old_units = {u['id']: u for u in baseline['units']}
    if (len(old_units) != len(baseline['units'])
            or len(candidate['units']) != len(old_units)
            or set(old_units) != {u['id'] for u in candidate['units']}):
        raise ValueError('Executor comparison unit membership changed')
    result = deepcopy(candidate)
    for unit in result['units']:
        prior = old_units[unit['id']]
        for field in ('group', 'scope_state', 'associations'):
            if unit[field] != prior[field]:
                raise ValueError('Executor comparison scope identity changed')
        old_objects = {(o['page_id'], o['object_id']): o for o in prior['objects']}
        if (len(old_objects) != len(prior['objects'])
                or len(unit['objects']) != len(old_objects)
                or set(old_objects) != {(o['page_id'],o['object_id']) for o in unit['objects']}):
            raise ValueError('Executor comparison body membership changed')
        for obj in unit['objects']:
            old = old_objects[obj['page_id'], obj['object_id']]
            if (obj['geometry_key'] != old['geometry_key'] or obj['truth'] != old['truth']
                    or obj.get('reference') != old.get('reference')):
                raise ValueError('Executor comparison body reference changed')
            obj['baseline'] = old['candidate']
    return result


def review_index(reviewed):
    if reviewed is None:
        return {}
    if reviewed.get('role') != 'explicit_human_review':
        raise ValueError('Expected explicit human review artifact')
    rows = {}
    for row in reviewed['queue']:
        if row['review_status'] == 'pending':
            continue
        key = (row['unit'], row['page_id'], row['object_id'])
        if key in rows or row['kind'] != 'body':
            raise ValueError('Duplicate or non-body range review')
        decision = row['human_decision']
        expected = ('ignored' if decision == 'ignore' else
                    'uncertain' if decision == 'uncertain' else 'confirmed')
        if (decision not in {'delete_whole', 'delete_inside', 'protect', 'ignore', 'uncertain'}
                or row['review_status'] != expected
                or row['truth'] != (decision if expected == 'confirmed' else None)):
            raise ValueError('Inconsistent human decision and truth')
        rows[key] = row
    return rows


def target_label(truth, original, boundary_touched, review=None):
    if review is not None:
        return ({'delete_inside': 'delete_inside_only', 'ignore': 'ignore',
                 'uncertain': None}.get(review['human_decision'], review['human_decision']),
                'explicit_human_review')
    if truth in ('delete_whole', 'delete_inside_only', 'protect'):
        return truth, 'existing_reference_label'
    if truth == 'optional':
        return 'ignore', 'existing_optional_decision'
    if original['fully_interior']:
        return 'delete_whole', 'complete_enclosure'
    if original['inside'] <= 1e-8 and not original['dot_inside'] and not boundary_touched:
        return 'protect', 'disjoint_exterior'
    return None, 'boundary_needs_review'


def evaluate(fixture, replay, reviewed=None):
    scopes = {(s['page_id'], s['id']):s for s in fixture['scopes']}
    geometries = replay['original_geometry']
    eligible = {(pid,o['id']) for pid,page in fixture['pages'].items() for o in page['objects']
                if not o.get('locked',False) and o.get('opacity',1)>0
                and ((o.get('color',0xff000000) >> 24) & 255)>0}
    cache = {}
    touch_cache = {}
    counters = {}
    records = []
    skipped = Counter()
    reviews = review_index(reviewed)
    consumed = set()
    input_units = {u['id']: u for u in fixture.get('units', [])}
    seen_units = set()
    for unit in replay['units']:
        if unit['id'] in seen_units:
            raise ValueError('Duplicate replay unit')
        seen_units.add(unit['id'])
        object_keys = [(o['page_id'],o['object_id']) for o in unit['objects']]
        if len(set(object_keys)) != len(object_keys):
            raise ValueError('Duplicate replay body object')
        if unit['scope_state'] not in ('single_scope_reference','confirmed_purple'):
            skipped[unit['scope_state']] += 1
            continue
        associations = {}
        for a in unit['associations']:
            associations.setdefault(a['page_id'],set()).add(a['scope_id'])
        page_regions = {}
        for pid, ids in associations.items():
            polys = [scopes[pid,s]['points'] for s in sorted(ids)]
            page_regions[pid] = ([PolygonRegion(p) for p in polys],
                                np.concatenate([np.asarray(p) for p in polys]))
        counts = counters.setdefault(unit['group'],Counter())
        counts['units'] += 1
        for obj in unit['objects']:
            if (obj['page_id'],obj['object_id']) not in eligible: continue
            pid = obj['page_id']
            if pid not in page_regions:
                continue
            geometry = geometries[obj['geometry_key']]
            regions, boundary = page_regions[pid]
            bounds = geometry['bounds']
            key=(obj['geometry_key'],tuple(sorted(associations[pid])))
            if key not in cache:
                if bounds[2] < boundary[:,0].min() or bounds[0] > boundary[:,0].max() or bounds[3] < boundary[:,1].min() or bounds[1] > boundary[:,1].max():
                    cache[key]={'inside':0.,'outside':geometry['length'],'dot_inside':False,'fully_interior':False}
                else:
                    cache[key]=measure(geometry['points'],regions)
            original=cache[key]
            review_key = (unit['id'], pid, obj['object_id'])
            review = reviews.get(review_key)
            if review is not None:
                expected = [f"{pid}:{obj['object_id']}"] + [f'{pid}:{s}' for s in sorted(associations[pid])]
                if sorted(review['source_keys']) != sorted(expected):
                    raise ValueError('Reviewed source membership no longer matches replay')
                consumed.add(review_key)
            if key not in touch_cache:
                touch_cache[key] = (not original['fully_interior'] and
                                   any(r.relation(geometry['points'])['boundary_touched'] for r in regions))
            touched = touch_cache[key]
            truth = obj['truth']
            reference = obj.get('reference', {})
            if (truth in ('delete_whole','delete_inside_only','optional')
                    and 'scope_ids' in reference
                    and not set(reference['scope_ids']) & associations[pid]):
                truth = 'outside_current_scope'
            training_label, label_source = target_label(truth, original, touched, review)
            counts[(training_label or 'unresolved')+'_pairs'] += 1
            counts['label_source:'+label_source] += 1
            counts['geometric_inside_length'] += original['inside']
            evidence = None
            if training_label is None:
                paths = [f['points'] for f in input_units.get(unit['id'], {}).get('fragments', [])
                         if f['page_id'] == pid and f['points']]
                red = PolylineSet(paths)
                total = original['inside'] + original['outside']
                evidence = {'inside_fraction': original['inside']/total if total else float(original['dot_inside']),
                            'boundary_touched': touched,
                            'red_distance': red.minimum_distance(geometry['points']) if paths else None}
                # Evidence for review, not an invented universal boundary tolerance.
            variants={}
            for variant in ('baseline','candidate'):
                outcome=obj[variant]
                if outcome['status']=='unchanged':
                    left=original
                else:
                    values=[measure(f['points'],regions) for f in outcome['remaining_fragments']]
                    left={'inside':sum(v['inside'] for v in values),'outside':sum(v['outside'] for v in values),'dot_inside':any(v['dot_inside'] for v in values)}
                counts[variant+':geometric_inside_remaining_length'] += left['inside']
                counts[variant+':geometric_outside_length_removed'] += max(0.,original['outside']-left['outside'])
                if training_label == 'delete_whole':
                    counts[variant+':whole_fully_deleted_pairs'] += outcome['status']=='full'
                    counts[variant+':target_remaining_length'] += left['inside']+left['outside']
                    counts[variant+':whole_residual_pairs'] += outcome['status']!='full'
                elif training_label == 'protect':
                    counts[variant+':protected_changed_pairs'] += outcome['status']!='unchanged'
                    counts[variant+':protected_length_removed'] += max(0., original['inside']+original['outside']-left['inside']-left['outside'])
                elif training_label == 'delete_inside_only':
                    counts[variant+':inside_only_remaining_length'] += left['inside']
                    counts[variant+':inside_only_outside_removed'] += max(0.,original['outside']-left['outside'])
                    counts[variant+':inside_only_wrong_whole_pairs'] += outcome['status']=='full'
                elif training_label is None:
                    counts[variant+':unresolved_changed_pairs'] += outcome['status']!='unchanged'
                missed, erased = _object_circle_errors(
                    training_label, outcome['status'], original, left)
                counts[variant+':circle_inside_miss_pairs'] += missed
                counts[variant+':circle_outside_false_delete_pairs'] += erased
                variants[variant]=left
            records.append({'unit':unit['id'],'group':unit['group'],'page_id':pid,'object_id':obj['object_id'],
                            'source_keys':[f"{pid}:{obj['object_id']}"]+[f'{pid}:{s}' for s in sorted(associations[pid])],
                            'previous_truth':obj['truth'],'reference':reference,'label_source':label_source,'training_label':training_label,
                            'review_status':'unresolved' if training_label is None else 'ignored' if training_label=='ignore' else 'accepted',
                            'boundary_evidence':evidence,'original':original,
                            'outcomes':{v:obj[v]['status'] for v in ('baseline','candidate')},**variants})
    if consumed != set(reviews):
        raise ValueError('Human decisions were not all consumed by eligible, uniquely associated objects')
    scores = {}
    for group, counts in counters.items():
        scores[group] = {}
        scored_pairs = sum(counts[label+'_pairs'] for label in
                           ('delete_whole', 'delete_inside_only', 'protect'))
        for variant in ('baseline', 'candidate'):
            score = equal_weight_error_score(
                counts[variant+':circle_inside_miss_pairs'],
                counts[variant+':circle_outside_false_delete_pairs'])
            if scored_pairs == 0:
                score['total_errors'] = None
            scores[group][variant] = dict(
                score, scored_object_pairs=scored_pairs,
                unresolved_object_pairs=counts['unresolved_pairs'],
                ignored_object_pairs=counts['ignore_pairs'])
    return {'policy':'reviewed_scope_v3: explicit review > existing object decisions > unambiguous geometry; unreviewed boundaries unresolved',
            'evaluation_policy':dict(CIRCLE_ERROR_POLICY), 'equal_weight_scores':scores,
            'consumed_review_count':len(consumed),
            'units':'rendered centerline page units; per-object/per-observation pairs',
            'summary':{k:dict(v) for k,v in counters.items()},'skipped_units':dict(skipped),'objects':records}


def main():
    p=argparse.ArgumentParser(description=__doc__)
    for k in ('input','result','output'):p.add_argument('--'+k,type=Path,required=True)
    p.add_argument('--reviewed',type=Path,help='Explicit human scope/object decisions; never runtime input')
    p.add_argument('--baseline-result',type=Path,help='Use this saved candidate as baseline, instead of the embedded experimental baseline')
    a=p.parse_args()
    if a.output.exists():raise FileExistsError('Use a new derived report path')
    replay=read(a.result)
    if a.baseline_result:
        replay=compare_candidates(read(a.baseline_result),replay)
    report=evaluate(read(a.input),replay,read(a.reviewed) if a.reviewed else None)
    report['sources']={'input':str(a.input),'candidate_result':str(a.result),
                       'baseline_result':str(a.baseline_result) if a.baseline_result else 'embedded_baseline',
                       'reviewed':str(a.reviewed) if a.reviewed else None}
    with gzip.open(a.output,'xt',encoding='utf8') as f:json.dump(report,f,separators=(',',':'),allow_nan=False)
    print(json.dumps({'evaluation_policy':report['evaluation_policy'],
                      'equal_weight_scores':report['equal_weight_scores'],
                      'summary':report['summary'],'skipped_units':report['skipped_units']},indent=2))

if __name__=='__main__':main()
