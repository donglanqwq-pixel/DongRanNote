"""Associate stored red replay units with strict reference scopes spatially.

Multiple possible scopes stay ambiguous. This does not infer physical gestures,
train a model, or turn all targets on a page into targets of every red unit.
"""
import argparse
from collections import Counter
import gzip
import json
from pathlib import Path

import numpy as np

from ml_workspace.datasets.study import load_study
from ml_workspace.research.body_context import object_points_page
from ml_workspace.research.scope_assembly import _style
from ml_workspace.research.scope_geometry import PolygonRegion
from ml_workspace.research.scope_review import _overlaps, MIN_RED_INSIDE_RATIO


COORDINATE_TOLERANCE = 1e-9
SAMPLE_TOLERANCE = 1e-12


def _verify_replay(parts, points):
    paths = [object_points_page(a['raw_object']) for a in parts]
    merged = paths[0].tolist()
    for i in range(1, len(parts)):
        before, after = parts[i-1], parts[i]
        first = np.asarray(before['raw_object']['points'], float)
        second = np.asarray(after['raw_object']['points'], float)
        if (first.ndim != 2 or second.ndim != 2 or first.shape[1] != 6 or second.shape[1] != 6
                or len(first) < 2 or len(second) < 2
                or not np.isfinite(first).all() or not np.isfinite(second).all()
                or np.any(np.diff(first[:, 2]) < 0) or np.any(np.diff(second[:, 2]) < 0)
                or first[-1, 2] <= first[0, 2] or second[-1, 2] <= second[0, 2]
                or _style(before) != _style(after)
                or np.linalg.norm(paths[i-1][-1] - paths[i][0]) > COORDINATE_TOLERANCE
                or np.any(np.abs(first[-1, 2:] - second[0, 2:]) > SAMPLE_TOLERANCE)):
            raise ValueError('Replay fragments lack ordered exact-seam evidence')
        merged.extend(paths[i][1:].tolist())
    expected = np.asarray(merged, float)
    if expected.shape != points.shape or not np.allclose(expected, points, rtol=0, atol=COORDINATE_TOLERANCE):
        raise ValueError('Replay XY conflicts with ordered source geometry')


def associate(note, targets, rows, provenance):
    identity = ('annotation_set_id', 'annotation_author_id', 'body_group')
    if any(note[k] != targets[k] for k in identity):
        raise ValueError('Reference scope identity conflicts with source inventory')
    if targets.get('role') != 'strict_reference_derived_enclosure':
        raise ValueError('Only accepted strict-reference enclosure artifacts are supported')
    if targets['source']['notebook_id'] != note['notebook_id']:
        raise ValueError('Target notebook identity conflicts with source inventory')
    if any(r.get('evaluation_role') != 'strict_standard'
           or r.get('annotation_set_id') != note['annotation_set_id']
           or r.get('annotation_author_id') != note['annotation_author_id']
           or r['label'] != 1 for r in rows):
        raise ValueError('Replay rows must belong to the same declared strict reference')
    if len({r['row_id'] for r in rows}) != len(rows):
        raise ValueError('Replay row identities must be unique')
    pages = {p['page_id']: p for p in note['pages']}
    annotations = {(a['page_id'], a['raw_object']['id']): a for a in note['annotations']}
    all_red = {a['source_key'] for a in note['annotations'] if a['kind'] == 'red'}
    scopes = []
    for scope in targets['scopes']:
        if not scope['usable_for_enclosure']:
            continue
        points = np.asarray(scope['points_doc'], float)
        scopes.append((scope, PolygonRegion(points), np.r_[points.min(axis=0), points.max(axis=0)]))
    target_keys = {s['scope_id']: sorted(b['body_key'] for b in targets['bodies']
                   if b['target'] == 'delete_whole' and s['scope_id'] in b['enclosing_scope_ids'])
                   for s, _, _ in scopes}
    associations, covered = [], []
    for row in rows:
        ref = provenance[row['row_id']]
        if ref['notebook_id'] != note['notebook_id'] or ref['page_id'] not in pages:
            raise ValueError('Red replay provenance conflicts with source notebook or page')
        parts = [annotations[(ref['page_id'], identifier)] for identifier in ref['raw_object_ids']]
        if not parts or any(a['kind'] != 'red' for a in parts):
            raise ValueError('Red replay must reference red source objects')
        keys = [a['source_key'] for a in parts]
        covered.extend(keys)
        points = np.asarray(row['points'], float)
        if points.ndim != 2 or points.shape[1] != 2 or not len(points) or not np.isfinite(points).all():
            raise ValueError('Replay needs finite nonempty page XY')
        if len(points) != sum(len(a['raw_object']['points']) for a in parts) - len(parts) + 1:
            raise ValueError('Replay point count conflicts with exact-seam provenance')
        _verify_replay(parts, points)
        points = points + pages[ref['page_id']]['doc_offset']
        bounds = np.r_[points.min(axis=0), points.max(axis=0)]
        candidates = []
        for scope, region, box in scopes:
            if not _overlaps(bounds, box):
                continue
            relation = region.relation(points)
            if relation['inside_ratio'] >= MIN_RED_INSIDE_RATIO or relation['boundary_touched']:
                candidates.append({'scope_id': scope['scope_id'], **relation,
                                   'enclosed_body_count': len(target_keys[scope['scope_id']])})
        one = len(candidates) == 1
        associations.append({
            'row_id': row['row_id'], 'page_id': ref['page_id'], 'source_keys': keys,
            'state': 'single_scope_reference' if one else 'ambiguous_scopes' if candidates else 'no_usable_scope',
            'scope_candidates': candidates,
            'reference_body_keys': target_keys[candidates[0]['scope_id']] if one else None})
    if len(covered) != len(set(covered)) or set(covered) != all_red:
        raise ValueError('Every red source object must belong to exactly one stored replay unit')
    return {'associations': associations,
            'summary': {'stored_replay_units': len(rows), 'red_source_objects': len(covered),
                        'states': dict(Counter(a['state'] for a in associations)),
                        'distinct_assigned_reference_bodies': len({key for a in associations
                            for key in (a['reference_body_keys'] or [])})}}


def _load(path):
    with gzip.open(path, 'rt', encoding='utf-8') as stream:
        return json.load(stream)


def run(manifest, set_id, output):
    output = Path(output)
    if output.exists():
        raise FileExistsError('Target associations require a new output file')
    study = load_study(manifest)
    annotation = study.manifest['annotation_sets'][set_id]
    if study.manifest['research_policy']['roles'][annotation['annotation_author_id']] != 'strict_standard':
        raise ValueError('Nonstandard annotations cannot supply strict target references')
    root = Path(manifest).resolve().parent.parent
    artifacts = study.manifest['artifacts']
    target_artifact = annotation['scope_truth_artifact']
    targets = _load(root/artifacts[target_artifact]['path'])
    inventory = _load(root/artifacts['annotation_geometry']['path'])
    notes = [n for n in inventory['sets'] if n['annotation_set_id'] == set_id]
    if len(notes) != 1:
        raise ValueError('Exactly one preserved annotation inventory is required')
    with (root/artifacts['additional_provenance']['path']).open(encoding='utf-8') as stream:
        provenance = json.load(stream)
    rows = [r for r in study.rows if r.get('annotation_set_id') == set_id]
    result = {'schema_version': 1, 'role': 'spatial_replay_reference_associations',
              'annotation_set_id': set_id, 'source_target_artifact': target_artifact,
              'source_target_path': artifacts[target_artifact]['path'],
              'association_rule': 'inside-length fraction >=0.05 or boundary contact, shared with scope review',
              'source_verification': {'ordered_page_xy_absolute_tolerance': COORDINATE_TOLERANCE,
                                      'seam_last_four_columns_absolute_tolerance': SAMPLE_TOLERANCE,
                                      'seam_style': 'exact raw style equality'},
              'ambiguity': 'multiple candidate scopes retain null reference targets; no page-wide fallback',
              'evaluation_unit': 'stored replay trajectory, physical input boundaries unconfirmed',
              'labels_changed': False, 'model_fitted': False,
              **associate(notes[0], targets, rows, provenance)}
    output.parent.mkdir(parents=True, exist_ok=True)
    with output.open('x', encoding='utf-8') as stream:
        json.dump(result, stream, ensure_ascii=False, allow_nan=False, indent=2)
        stream.write('\n')
    return result['summary']


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--manifest', type=Path, required=True)
    parser.add_argument('--annotation-set', required=True)
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    print(json.dumps(run(args.manifest, args.annotation_set, args.output), indent=2))


if __name__ == '__main__':
    main()
