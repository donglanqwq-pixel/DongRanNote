"""Join approved actions to frozen comparison features and corrected grid values.

This is an incremental experiment: the existing 45-column cache is the fixed
control, not a claim that its values were newly extracted by the current Dart
runtime. New test-book annotations and p2 annotations never enter fitting.
"""
import argparse
from collections import Counter
import gzip
import json
from pathlib import Path

import numpy as np

from ml_workspace.datasets.action_workflow import load_ready, write_new
from ml_workspace.datasets.study import load_study
from ml_workspace.research.body_contacts import FEATURE_NAMES as BODY_NAMES
from ml_workspace.research.evaluate import CONTROL
from ml_workspace.research.grid_geometry import FEATURE_NAMES as GRID_NAMES, VERSION, extract_grid
from ml_workspace.research.trajectory_geometry import FEATURE_NAMES as GEOMETRY_NAMES

BASE_NAMES = CONTROL + GEOMETRY_NAMES + BODY_NAMES


def read_json(path):
    opener = gzip.open if Path(path).suffix == '.gz' else open
    with opener(path, 'rt', encoding='utf-8-sig') as stream:
        return json.load(stream)


def read_rows(path):
    result = {}
    with gzip.open(path, 'rt', encoding='utf-8') as stream:
        for line in stream:
            row = json.loads(line)
            if row['row_id'] in result:
                raise ValueError('Duplicate cached row identity')
            result[row['row_id']] = row
    return result


def cache_join(source, points, intrinsic, body):
    """Reuse only the same frozen source geometry; do not guess nearest rows."""
    old = np.asarray(source['points'], float).reshape(-1, 2)
    current = np.asarray(points, float).reshape(-1, 2)
    if old.shape != current.shape or not np.allclose(old, current, atol=1e-6, rtol=0):
        raise ValueError('Frozen feature cache belongs to different source geometry')
    if set(intrinsic['features']) != set(CONTROL + GEOMETRY_NAMES):
        raise ValueError('Frozen intrinsic schema differs')
    if set(body['features']) != set(BODY_NAMES):
        raise ValueError('Frozen body schema differs')
    values = {**intrinsic['features'], **body['features']}
    if any(value is not None and not np.isfinite(value) for value in values.values()):
        raise ValueError('Frozen feature cache contains nonfinite values')
    relative = (source.get('context') or {}).get('gesture_scale_over_context_median_scale')
    span = float(np.linalg.norm(np.ptp(current, axis=0))) if len(current) else 0.
    scale = span/relative if relative is not None and relative > 0 and span > 0 else None
    grid = extract_grid(points, scale)
    values.update({key: None if grid is None else grid[key] for key in GRID_NAMES})
    return values, scale, grid is None


def build(dataset_path, manifest_path, normal_path, intrinsic_path, body_path):
    approved = load_ready(dataset_path)
    study = load_study(manifest_path)
    root = Path(manifest_path).resolve().parent.parent
    if study.manifest['research_policy']['primary_annotator_id'] != 'p1':
        raise ValueError('This continuation requires the approved p1 primary policy')
    source = {row['row_id']: row for row in study.rows}
    intrinsic, body = read_rows(intrinsic_path), read_rows(body_path)
    if intrinsic.keys() != source.keys() or body.keys() != source.keys():
        raise ValueError('Frozen feature cache no longer covers the indexed corpus')
    context = read_json(root/study.manifest['artifacts']['body_context']['path'])
    test_manifest = root/study.manifest['artifacts']['continuation_test_set_20261120']['path']
    reserved = {row['book_group'] for row in read_json(test_manifest)['records']}
    normal = read_json(normal_path)
    rows, negative_ids = [], set()

    def add(row_id, src, points, population, *, eligible=True, reason=None):
        if eligible:
            values, scale, grid_missing = cache_join(src, points,
                intrinsic[src['row_id']], body[src['row_id']])
        else:
            values = {name: None for name in BASE_NAMES + list(GRID_NAMES)}
            scale, grid_missing = None, True
        rows.append(dict(id=row_id, source_row=src['row_id'], group=src['book_group'],
            label=src['label'], population=population,
            fit_allowed=eligible and population != 'diagnostic_p2' and src['book_group'] not in reserved,
            reserved_test_group=src['book_group'] in reserved,
            observed_continuous=eligible, unresolved_reason=reason,
            runtime_eligible=eligible and src['features_dart'] is not None and src['has_ink_targets'],
            local_scale=scale, grid_missing=grid_missing,
            values=[values[name] for name in BASE_NAMES + list(GRID_NAMES)]))

    for unit in approved['units']:
        if not unit['source_rows']:
            raise ValueError('Approved action has no source')
        src = source[unit['source_rows'][0]]
        if (src['annotation_author_id'] != 'p1' or src['evaluation_role'] != 'strict_standard'
                or src['book_group'] != unit['group'] or unit['group'] in reserved):
            raise ValueError('Approved primary action role differs from source index')
        eligible = (len(unit['fragments']) == 1 and
                    not any(join['state'] == 'unobserved_gap' for join in unit['joins']))
        if eligible and len(unit['source_rows']) != 1:
            raise ValueError('A merged action needs new control features, not a row cache')
        add(unit['id'], src, unit['fragments'][0]['points'], 'primary_p1',
            eligible=eligible, reason=None if eligible else 'unobserved_discontinuous_motion')

    for page_key, page in normal.items():
        for sample in page['samples']:
            key = sample['id']
            src, binding = source[key], context['bindings'][key]
            if (key in negative_ids or src['label'] != 0 or sample['pts'] != src['points']
                    or binding['page_key'] != page_key
                    or binding['context_order_policy'] != 'negative_page_prefix'
                    or binding['prefix_count'] != sample['prefix']
                    or src['context'].get('context_stroke_count') != sample['prefix']
                    or binding['context_status'] != 'resolved'):
                raise ValueError('Negative geometry or prefix-only context identity changed')
            negative_ids.add(key)
            add(key, src, sample['pts'], 'normal')
    if negative_ids != {key for key, row in source.items() if row['label'] == 0}:
        raise ValueError('Missing normal-writing observations')
    for src in study.rows:
        if src['label'] == 1 and src['annotation_author_id'] == 'p2':
            if src['evaluation_role'] != 'nonstandard_test':
                raise ValueError('p2 must remain diagnostic only')
            add(src['row_id'], src, src['points'], 'diagnostic_p2')
    if len({row['id'] for row in rows}) != len(rows):
        raise ValueError('Duplicate experiment observation identity')
    return dict(schema_version=1, feature_names=BASE_NAMES+list(GRID_NAMES),
        grid_version=VERSION, primary='p1', rows=rows,
        approved_dataset=str(Path(dataset_path).resolve()),
        source=dict(manifest=str(Path(manifest_path).resolve()), normal=str(Path(normal_path).resolve()),
                    intrinsic_cache=str(Path(intrinsic_path).resolve()), body_cache=str(Path(body_path).resolve()),
                    test_manifest=str(test_manifest.resolve())),
        protocol=dict(control='frozen 45-column source-row cache; geometry match within 1e-6 absolute',
            addition='10 corrected grid descriptors on approved observed geometry',
            grid_scale='median neighboring objectBounds diagonal reconstructed from frozen context ratio',
            negative_context='original source objects before the current object only',
            reserved_test_groups=sorted(reserved),
            reserved_body_policy='all versions of B4/B5/B6 excluded from fitting and calibration',
            new_test_annotations='not loaded and never fitted',
            p2='diagnostic only; never preprocessing, fitting, or calibration',
            incomplete_actions='retained unresolved; no invented connecting motion',
            runtime_promoted=False),
        counts=dict(populations=dict(Counter(row['population'] for row in rows)),
                    grid_missing=dict(Counter(row['population'] for row in rows if row['grid_missing'])),
                    fitting_normal=sum(row['population']=='normal' and row['fit_allowed'] for row in rows),
                    reserved_normal=sum(row['population']=='normal' and row['reserved_test_group'] for row in rows),
                    unresolved_primary=sum(row['population']=='primary_p1' and not row['observed_continuous'] for row in rows)))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ('dataset', 'manifest', 'normal', 'intrinsic', 'body', 'output'):
        parser.add_argument('--'+name, type=Path, required=True)
    args = parser.parse_args()
    if args.output.exists():
        raise FileExistsError(args.output)
    result = build(args.dataset, args.manifest, args.normal, args.intrinsic, args.body)
    write_new(args.output, result)
    print(json.dumps(dict(output=str(args.output), feature_count=len(result['feature_names']),
                          **result['counts']), ensure_ascii=False))


if __name__ == '__main__':
    main()
