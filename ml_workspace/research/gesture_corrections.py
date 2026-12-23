"""Source-preserving segmented replay views for explicitly confirmed gestures.

Decisions identify source rows and purple objects; they never infer missing ink.
Every segment remains an original stored object, including exact-seam duplicates.
"""
import argparse
from collections import Counter
import json
from pathlib import Path

import numpy as np

from ml_workspace.datasets.study import load_study
from ml_workspace.research.annotation_inventory import annotation_kind
from ml_workspace.research.body_context import load_notebook, object_points_page


EDGE_TOLERANCE = 1e-6


def touched_edges(points, width, height):
    p = np.asarray(points, float)
    return [name for name, hit in (
        ('left', np.any(p[:, 0] <= EDGE_TOLERANCE)),
        ('right', np.any(p[:, 0] >= width-EDGE_TOLERANCE)),
        ('top', np.any(p[:, 1] <= EDGE_TOLERANCE)),
        ('bottom', np.any(p[:, 1] >= height-EDGE_TOLERANCE))) if hit]


def build_view(note, row_refs, decisions):
    """Build an exhaustive partition of rows, with explicit unobserved joins."""
    objects = {(pi, o['id']): (i, o) for pi, p in enumerate(note['pages'])
               for i, o in enumerate(p['objects'])}
    claimed, groups = set(), []
    for decision in decisions:
        ids = decision['source_row_ids']
        if not ids or len(ids) != len(set(ids)) or claimed.intersection(ids):
            raise ValueError('Correction decisions must partition unique rows')
        if any(r not in row_refs for r in ids):
            raise ValueError('Correction references unknown row')
        scope_keys = decision['purple_sources']
        if not scope_keys:
            raise ValueError('Confirmed correction needs explicit purple evidence')
        for ref in scope_keys:
            _, obj = objects[(ref['page_index'], ref['object_id'])]
            if annotation_kind(obj.get('color', 0xff243346)) != 'purple':
                raise ValueError('Correction scope must reference purple ink')
        claimed.update(ids)
        groups.append(dict(decision, identity_status='user_confirmed_per_scope'))
    groups.extend({'gesture_id': r, 'source_row_ids': [r], 'purple_sources': [],
                   'identity_status': 'stored_replay_only_unconfirmed'}
                  for r in row_refs if r not in claimed)
    result, covered = [], []
    for group in groups:
        segments = []
        for row_id in group['source_row_ids']:
            ref = row_refs[row_id]
            pi = ref['page_index']
            page = note['pages'][pi]
            for identifier in ref['active_ids']:
                index, obj = objects[(pi, identifier)]
                if annotation_kind(obj.get('color', 0xff243346)) != 'red':
                    raise ValueError('Replay segment must reference red ink')
                raw = np.asarray(obj['points'], float)
                if raw.ndim != 2 or raw.shape[1] != 6 or not np.isfinite(raw).all() or np.any(np.diff(raw[:, 2]) < 0):
                    raise ValueError('Replay requires ordered finite six-column samples')
                xy = object_points_page(obj).tolist()
                segments.append({'source_row_id': row_id, 'source_object_id': identifier,
                    'page_index': pi, 'page_id': page['id'], 'source_index': index,
                    'points_page': xy, 'samples6': obj['points'],
                    'touched_edges': touched_edges(xy, page['width'], page['height'])})
                covered.append((pi, identifier))
        segments.sort(key=lambda s: (s['samples6'][0][2], s['page_index'], s['source_index']))
        joins = []
        for i, (a, b) in enumerate(zip(segments, segments[1:])):
            exact = (a['page_id'] == b['page_id']
                     and np.allclose(a['points_page'][-1], b['points_page'][0], rtol=0, atol=1e-9)
                     and np.allclose(a['samples6'][-1][2:], b['samples6'][0][2:], rtol=0, atol=1e-12))
            gap = b['samples6'][0][2]-a['samples6'][-1][2]
            if gap < 0:
                raise ValueError('Replay source segments overlap in time')
            joins.append({'before_segment': i, 'after_segment': i+1,
                          'state': 'exact_seam' if exact else 'unobserved_gap',
                          'duration_ms': gap, 'draw_connector': False})
        incomplete = any(s['touched_edges'] for s in segments) or any(j['state'] == 'unobserved_gap' for j in joins)
        result.append({**group, 'segments': segments, 'joins': joins,
            'trajectory_completeness': 'clipped_or_unobserved' if incomplete else 'stored_observation_only',
            'physical_gesture_denominator_eligible': group['identity_status'] == 'user_confirmed_per_scope'})
    red = {(pi, o['id']) for pi, p in enumerate(note['pages']) for o in p['objects']
           if annotation_kind(o.get('color', 0xff243346)) == 'red'}
    if len(covered) != len(set(covered)) or set(covered) != red:
        raise ValueError('Each source red object must occur exactly once')
    return {'schema_version': 1, 'role': 'segmented_corrected_replay', 'notebook_id': note['id'],
            'coordinate_system': 'page_local_xy', 'samples6_coordinate_system': 'original_object_local',
            'raw_rows_modified': False, 'connector_policy': 'never invent connectors; process segments separately',
            'gestures': result,
            'summary': {'source_rows': len(row_refs), 'source_red_objects': len(red),
                'replay_units': len(result), 'confirmed_gestures': len(decisions),
                'unresolved_source_rows': [r for r in row_refs if r not in claimed],
                'completeness': dict(Counter(g['trajectory_completeness'] for g in result))}}


def run(manifest, decisions_path, output):
    output = Path(output)
    if output.exists():
        raise FileExistsError('Correction output must be new')
    study = load_study(manifest)
    root = Path(manifest).resolve().parent.parent
    proof = json.loads((root/study.manifest['artifacts']['legacy_b1_source_proof']['path']).read_text(encoding='utf-8'))
    source = proof['sources']['managed_parent']
    note = load_notebook(root/source['path'], source['member_id'])
    refs = {r['row_id']: r for r in proof['positive_rows_to_active']}
    source_rows = {r['row_id']: r for r in study.rows if r['row_id'] in refs}
    for row_id, ref in refs.items():
        page = note['pages'][ref['page_index']]
        by_id = {o['id']: o for o in page['objects']}
        paths = [object_points_page(by_id[key]) for key in ref['active_ids']]
        merged = np.concatenate([paths[0]]+[p[1:] for p in paths[1:]])
        expected = np.asarray(source_rows[row_id]['points'], float)
        if merged.shape != expected.shape or not np.allclose(merged, expected, rtol=0, atol=1e-9):
            raise ValueError('Preserved row geometry conflicts with source proof')
    decisions = json.loads(Path(decisions_path).read_text(encoding='utf-8'))
    result = build_view(note, refs, decisions['decisions'])
    result.update(annotation_set_id='p1_b1_canonical_r3', body_group='B1', annotation_author_id='p1',
                  source_archive=source, decision_evidence=decisions)
    output.mkdir(parents=True)
    (output/'corrected-gestures-v1.json').write_text(json.dumps(result, ensure_ascii=False, allow_nan=False, indent=2)+'\n', encoding='utf-8')
    # Audit all positive rows against their source page dimensions, without granting identity.
    audit = []
    legacy = json.loads((root/study.manifest['artifacts']['legacy_provenance']['path']).read_text(encoding='utf-8'))
    prov = json.loads((root/study.manifest['artifacts']['additional_provenance']['path']).read_text(encoding='utf-8'))
    for set_id, annotation in study.manifest['annotation_sets'].items():
        src = annotation['original_annotation']
        if set_id == 'p1_b1_canonical_r3':
            source_note = note
        else:
            source_note = load_notebook(src['path'], src.get('notebook_id'))
        pages = source_note['pages']
        rows = [r for r in study.rows if r.get('annotation_set_id') == set_id]
        for row in rows:
            # page_group is not a stable page ID in legacy rows; provenance carries the ordinal.
            if row['row_id'] in refs:
                pi = refs[row['row_id']]['page_index']
            elif set_id == 'p1_b2_canonical_r3':
                pi = legacy['positive'][row['row_id']]['page_number']-1
            else:
                pi = next(i for i, p in enumerate(pages) if p['id'] == prov[row['row_id']]['page_id'])
            edges = touched_edges(row['points'], pages[pi]['width'], pages[pi]['height'])
            if edges:
                audit.append({'row_id': row['row_id'], 'annotation_set_id': set_id, 'page_index': pi,
                    'page_id': pages[pi]['id'], 'page_size': [pages[pi]['width'], pages[pi]['height']],
                    'observed_bounds': np.r_[np.min(row['points'], axis=0), np.max(row['points'], axis=0)].tolist(),
                    'touched_edges': edges, 'state': 'included_in_confirmed_correction' if row['row_id'] in {r for d in decisions['decisions'] for r in d['source_row_ids']} else 'identity_unresolved_no_automatic_merge'})
    (output/'boundary-review.json').write_text(json.dumps({'schema_version': 1, 'positive_rows_audited': sum(r['label'] == 1 for r in study.rows), 'cases': audit, 'summary': dict(Counter(a['state'] for a in audit))}, indent=2)+'\n', encoding='utf-8')
    import matplotlib
    matplotlib.use('Agg')
    import matplotlib.pyplot as plt
    fig, axes = plt.subplots(1, len(decisions['decisions']), figsize=(14, 8), squeeze=False)
    for ax, gesture in zip(axes[0], result['gestures']):
        for scope in gesture['purple_sources']:
            obj = next(o for o in note['pages'][scope['page_index']]['objects'] if o['id'] == scope['object_id'])
            p = object_points_page(obj)
            ax.plot(p[:, 0], p[:, 1], color='#8b41ad', linewidth=2)
        colors = plt.get_cmap('tab10')
        for segment in gesture['segments']:
            p = np.asarray(segment['points_page'])
            color = colors(gesture['source_row_ids'].index(segment['source_row_id']))
            ax.plot(p[:, 0], p[:, 1], color=color, linewidth=1.1)
            ax.text(*p[len(p)//2], segment['source_row_id'], fontsize=8, color=color)
        ax.set_title(gesture['gesture_id']+' / '+', '.join(gesture['source_row_ids']))
        ax.set_aspect('equal'); ax.invert_yaxis(); ax.axvline(0, color='black', linestyle='--')
    fig.tight_layout(); fig.savefig(output/'confirmed-scope-segments.png', dpi=160); plt.close(fig)
    return result['summary']


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--manifest', type=Path, required=True)
    parser.add_argument('--decisions', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    print(json.dumps(run(args.manifest, args.decisions, args.output), indent=2))
