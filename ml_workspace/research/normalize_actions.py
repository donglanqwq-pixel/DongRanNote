"""Normalize author-confirmed one-circle/one-pointer actions before evaluation.

Source archives and labels are read-only. Reviewed repairs are explicit input;
scope geometry is evaluation metadata, never an executor input feature.
"""
import argparse
from collections import Counter, defaultdict
from copy import deepcopy
import gzip
import json
from pathlib import Path

import numpy as np

from ml_workspace.research.body_context import load_notebook, object_points_page
from ml_workspace.research.gesture_corrections import touched_edges


def read(path):
    with (gzip.open if str(path).endswith('.gz') else open)(path, 'rt', encoding='utf-8') as f:
        return json.load(f)


def reviewed_scope_points(scope, decision):
    """Extract a reviewed closed loop already present in the original stroke.

    The two endpoints are the same observed segment intersection, not a chord
    invented across an open boundary. Original points remain in the source.
    """
    if (decision.get('method') != 'observed_self_intersection_loop'
            or not decision.get('reason') or not decision.get('evidence')
            or decision.get('source_keys') != scope['source_keys']):
        raise ValueError('Scope repair requires matching source identity and review evidence')
    p = np.asarray(scope['points_doc'], dtype=float)
    i, j = decision['segments']
    if not (0 <= i < i+1 < j < len(p)-1) or not np.isfinite(p).all():
        raise ValueError('Invalid reviewed intersection segments')
    a, b, c, d = p[i], p[i+1], p[j], p[j+1]
    matrix = np.column_stack((b-a, c-d))
    if abs(np.linalg.det(matrix)) <= 1e-12:
        raise ValueError('Reviewed segments do not have a unique crossing')
    t, u = np.linalg.solve(matrix, c-a)
    if not (0 <= t <= 1 and 0 <= u <= 1):
        raise ValueError('Reviewed segments do not intersect')
    crossing = (a+t*(b-a)).tolist()
    return [crossing, *p[i+1:j+1].tolist(), crossing]


def source_segments(manifest):
    """Recover raw identities, transforms and all six sample fields for p1."""
    m = read(manifest)
    root = Path(manifest).resolve().parent.parent
    artifacts = m['artifacts']
    proof = read(root / artifacts['legacy_b1_source_proof']['path'])
    legacy = read(root / artifacts['legacy_provenance']['path'])['positive']
    extra = read(root / artifacts['additional_provenance']['path'])
    notes = {
        'B1': load_notebook(root / artifacts['managed_supplementary_parent']['path'], proof['sources']['managed_parent']['member_id']),
        'B2': load_notebook(root / artifacts['managed_p1_b2_canonical_r3']['path']),
        'B3': load_notebook(root / artifacts['managed_p1_b3_annotation']['path']),
    }
    refs = {r['row_id']: ('B1', r['page_index'], r['active_ids']) for r in proof['positive_rows_to_active']}
    refs.update({rid: ('B2', r['page_number']-1, r['source_object_ids'])
                 for rid, r in legacy.items() if r['book_name'] == '10.30'})
    for rid, ref in extra.items():
        if ref['notebook_id'] != notes['B3']['id']:
            continue
        pi = next(i for i, p in enumerate(notes['B3']['pages']) if p['id'] == ref['page_id'])
        refs[rid] = ('B3', pi, ref['raw_object_ids'])
    result = {}
    for rid, (group, pi, ids) in refs.items():
        page = notes[group]['pages'][pi]
        objects = {o['id']: (i, o) for i, o in enumerate(page['objects'])}
        result[rid] = []
        for identifier in ids:
            index, obj = objects[identifier]
            try:
                points = object_points_page(obj).tolist()
            except ValueError:
                # Keep source identity available for an explicit corruption
                # decision; normal processing will reject missing geometry.
                points = None
            result[rid].append(dict(source_row=rid, source_object=identifier,
                page_id=page['id'], source_index=index, samples6=deepcopy(obj['points']),
                points=points))
    return result


def normalize(fixture, repairs, sources):
    if repairs.get('same_scope_is_one_action') is not True:
        raise ValueError('Explicit author action convention is required')
    scope_index = {(s['page_id'], s['id']): s for s in fixture['scopes']}
    overrides = repairs.get('assignments', {})
    exclusions = repairs.get('exclude', {})
    units = fixture['units']
    if len({u['id'] for u in units}) != len(units):
        raise ValueError('Duplicate input unit')
    expected_rows = {r for u in units for r in u['source_rows']}
    if expected_rows != set(sources):
        raise ValueError('Source rows must exactly cover input units')
    if any(not u['source_rows'] for u in units) or any(not s for s in sources.values()):
        raise ValueError('Empty source membership')
    unknown = (set(overrides) | set(exclusions)) - {u['id'] for u in units}
    if unknown or set(overrides) & set(exclusions):
        raise ValueError('Repair decisions conflict with source units')
    groups = defaultdict(list)
    audit, accounted, raw_ids = [], set(), set()
    diagnostics = []
    for unit in units:
        for row in unit['source_rows']:
            if row in accounted:
                raise ValueError('Source row assigned twice')
            accounted.add(row)
        if unit['id'] in exclusions and exclusions[unit['id']].get('corrupt'):
            decision = exclusions[unit['id']]
            if not decision.get('reason') or decision.get('classification') != 'unrecoverable_corruption':
                raise ValueError('Discarding damaged samples requires a corruption diagnosis')
            discarded = []
            for row in unit['source_rows']:
                for segment in sources[row]:
                    key = (segment['page_id'], segment['source_object'])
                    if key in raw_ids:
                        raise ValueError('Source ink assigned twice')
                    raw_ids.add(key)
                    discarded.append(dict(page_id=key[0], source_object=key[1], source_row=row))
            audit.append(dict(unit=unit['id'], disposition='discarded_corrupt',
                              source_segments=discarded, **decision))
            continue
        segments = []
        for row in unit['source_rows']:
            if row not in sources:
                raise ValueError(f'Missing raw provenance: {row}')
            for segment in sources[row]:
                key = (segment['page_id'], segment['source_object'])
                if key in raw_ids:
                    raise ValueError('Source ink assigned twice')
                raw_ids.add(key)
                p = np.asarray(segment['points'], dtype=float)
                samples = np.asarray(segment['samples6'], dtype=float)
                if (p.ndim != 2 or p.shape[1] != 2 or len(p) == 0 or not np.isfinite(p).all()
                        or samples.shape != (len(p), 6) or not np.isfinite(samples).all()
                        or np.any(np.diff(samples[:, 2]) < 0)):
                    raise ValueError(f'Corrupt raw segment requires explicit exclusion: {key}')
                recovered = deepcopy(segment)
                recovered['target'] = any(f['page_id'] == segment['page_id'] and f['target']
                                          for f in unit['fragments'])
                segments.append(recovered)
        if unit['id'] in exclusions:
            if not exclusions[unit['id']].get('reason'):
                raise ValueError('An exclusion must have a reason')
            audit.append(dict(unit=unit['id'], disposition='excluded', **exclusions[unit['id']]))
            diagnostics.append(dict(deepcopy(unit), raw_segments=segments))
            continue
        known = {a['scope_id'] for a in unit['associations']}
        decision = overrides.get(unit['id'])
        if decision:
            if not decision.get('reason'):
                raise ValueError('A repair must have evidence')
            scope = decision['scope_id']
        elif len(known) == 1:
            scope = next(iter(known))
        else:
            raise ValueError(f"Unresolved association requires review: {unit['id']}")
        if not any(sid == scope and fixture['pages'][pid]['group'] == unit['group']
                   for pid, sid in scope_index):
            raise ValueError('Assigned scope is not in the source book')
        if any(s.get('review_required') for (pid, sid), s in scope_index.items()
               if sid == scope and fixture['pages'][pid]['group'] == unit['group']):
            raise ValueError('Existing rope scope requires semantic review, not a missing-scope exclusion')
        groups[unit['group'], scope].append((unit, segments))
        audit.append(dict(unit=unit['id'], disposition='repaired' if decision else 'assigned',
                          scope_id=scope, evidence=decision))
    output = []
    for (group, scope), members in groups.items():
        segments = [s for _, parts in members for s in parts]
        segments.sort(key=lambda s: (s['samples6'][0][2], fixture['pages'][s['page_id']]['page_index'], s['source_index']))
        fragments, anomalies, joins = [], [], []
        for i, segment in enumerate(segments):
            p, samples = segment['points'], segment['samples6']
            page = fixture['pages'][segment['page_id']]
            edges = touched_edges(p, page['width'], page['height'])
            flags = (['single_point'] if len(p) == 1 else ['low_sample_fragment'] if len(p) <= 7 else [])
            if edges:
                flags.append('page_edge_fragment')
            if flags:
                anomalies.append(dict(source_row=segment['source_row'], source_object=segment['source_object'],
                    page_id=segment['page_id'], sample_count=len(p), flags=flags, edges=edges))
            exact = False
            if i:
                before = segments[i-1]
                gap = samples[0][2] - before['samples6'][-1][2]
                if gap < 0:
                    raise ValueError(f'Action sample clocks overlap: {scope}')
                exact = (before['page_id'] == segment['page_id']
                    and np.allclose(before['points'][-1], p[0], rtol=0, atol=1e-9)
                    and np.allclose(before['samples6'][-1][2:], samples[0][2:], rtol=0, atol=1e-12))
                joins.append(dict(before=i-1, after=i, state='exact_seam' if exact else 'unobserved_gap',
                                  duration_ms=gap, draw_connector=False))
            if exact:
                fragments[-1]['points'].extend(p[1:])
                fragments[-1]['ms'] = samples[-1][2] - fragments[-1]['start']
                fragments[-1]['source_objects'].append(segment['source_object'])
                fragments[-1]['target'] = fragments[-1]['target'] or segment['target']
            else:
                fragments.append(dict(page_id=segment['page_id'], points=deepcopy(p),
                    start=samples[0][2], ms=samples[-1][2]-samples[0][2], target=segment['target'],
                    source_objects=[segment['source_object']]))
        pages = {f['page_id'] for f in fragments}
        if any((pid, scope) not in scope_index for pid in pages):
            raise ValueError('Action has a page without its reviewed scope')
        output.append(dict(id=f'action:{group}:{scope}', group=group,
            identity='user_confirmed_per_scope', scope_state='confirmed_purple',
            source_units=[u['id'] for u, _ in members],
            source_rows=[r for u, _ in members for r in u['source_rows']],
            fragments=fragments, raw_segments=segments, joins=joins, anomalies=anomalies,
            associations=[dict(page_id=pid, scope_id=scope, explicit=True) for pid in sorted(pages)],
            purple_sources=sorted({x for pid in pages for x in scope_index[pid, scope]['sources']})))
    payload = deepcopy(fixture)
    payload.update(schema=2, policy='one author-confirmed scope per pointer action; exact seams only; no invented gap connectors',
                   units=output, normalization=dict(decisions=repairs, audit=audit,
                   diagnostic_only_units=diagnostics, raw_source_objects=len(raw_ids),
                   source_rows=len(accounted), actions=len(output),
                   statuses=dict(Counter(a['disposition'] for a in audit))))
    return payload


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ['input', 'manifest', 'repairs', 'output']:
        parser.add_argument('--'+name, required=True, type=Path)
    args = parser.parse_args()
    if args.output.exists():
        raise FileExistsError('Use a new normalization output')
    result = normalize(read(args.input), read(args.repairs), source_segments(args.manifest))
    args.output.parent.mkdir(parents=True, exist_ok=True)
    with gzip.open(args.output, 'xt', encoding='utf-8') as f:
        json.dump(result, f, ensure_ascii=False, allow_nan=False, separators=(',', ':'))
    print(json.dumps({k:v for k,v in result['normalization'].items()
                      if k not in ['decisions','audit','diagnostic_only_units']}, ensure_ascii=False))


if __name__ == '__main__':
    main()
