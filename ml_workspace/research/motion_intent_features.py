"""Append motion descriptors without changing source roles or the frozen base.

This explicit offline step does not fit models or load new red test annotations.
The existing full-body reservation and approved-action denominator are retained.
"""
import argparse
from collections import Counter
from copy import deepcopy
import gzip
import json
from pathlib import Path

import numpy as np

from ml_workspace.datasets.action_workflow import load_ready, write_new
from ml_workspace.datasets.study import load_study
from ml_workspace.research.motion_geometry import FEATURE_NAMES, VERSION, extract_motion


def read(path):
    with (gzip.open if str(path).endswith('.gz') else open)(path, 'rt', encoding='utf-8') as stream:
        return json.load(stream)


def append_motion(data, paths):
    names = data['feature_names']
    if len(names) != 55 or len(set(names)) != 55 or data.get('motion_version'):
        raise ValueError('Motion descriptors require the unmodified 55-column base')
    ids = {row['id'] for row in data['rows']}
    if len(ids) != len(data['rows']) or ids != set(paths):
        raise ValueError('Motion paths must cover the existing observations exactly once')
    result = deepcopy(data)
    result['feature_names'] = names + list(FEATURE_NAMES)
    result['motion_version'] = VERSION
    missing = Counter()
    for row in result['rows']:
        if len(row['values']) != 55:
            raise ValueError('Frozen base row width changed')
        if row['observed_continuous']:
            if paths[row['id']] is None:
                raise ValueError('A continuous observation lost its observed trajectory')
            values = extract_motion(paths[row['id']])
            reason = 'invalid_or_collapsed_geometry' if values is None else None
        else:
            if paths[row['id']] is not None:
                raise ValueError('Discontinuous actions must not gain an invented path')
            values, reason = None, 'unobserved_discontinuous_motion'
        row['values'] += [None if values is None else values[name] for name in FEATURE_NAMES]
        row['motion_missing_reason'] = reason
        row['motion_missing_fields'] = [name for name, value in zip(FEATURE_NAMES, row['values'][55:])
                                        if value is None]
        if values is None:
            missing[row['population']] += 1
    result['counts']['motion_missing'] = dict(missing)
    result['protocol']['motion_addition'] = dict(version=VERSION,
        inputs='one observed continuous XY path; no new red test annotation input',
        source_roles='unchanged from frozen base',
        incomplete_actions='six missing motion values; never bridge gaps',
        inspection_exposure='new reserved misses were inspected to motivate this hypothesis; not pristine holdout')
    return result


def recover_paths(data):
    approved = {u['id']: u for u in load_ready(data['approved_dataset'])['units']}
    sources = {row['row_id']: row for row in load_study(data['source']['manifest']).rows}
    normals = {}
    for page in read(data['source']['normal']).values():
        for sample in page['samples']:
            if sample['id'] in normals:
                raise ValueError('Duplicate normal source identity')
            normals[sample['id']] = sample
    paths = {}
    for row in data['rows']:
        source = sources[row['source_row']]
        if row['group'] != source['book_group'] or row['label'] != source['label']:
            raise ValueError('Base observation role no longer matches source')
        if row['population'] == 'primary_p1':
            unit = approved[row['id']]
            continuous = len(unit['fragments']) == 1 and not any(
                join['state'] == 'unobserved_gap' for join in unit['joins'])
            if (continuous != row['observed_continuous']
                    or row['source_row'] != unit['source_rows'][0]):
                raise ValueError('Approved action continuity changed')
            points = unit['fragments'][0]['points'] if continuous else None
            if continuous:
                original, current = np.asarray(source['points'], float), np.asarray(points, float)
                if original.shape != current.shape or not np.allclose(original, current, rtol=0, atol=1e-6):
                    raise ValueError('Approved motion geometry no longer matches the frozen source row')
            paths[row['id']] = points
        elif row['population'] == 'normal':
            sample = normals[row['id']]
            if (sample['pts'] != source['points']
                    or sample['prefix'] != source['context']['context_stroke_count']):
                raise ValueError('Normal source trajectory or prefix changed')
            paths[row['id']] = sample['pts']
        elif row['population'] == 'diagnostic_p2':
            if source['annotation_author_id'] != 'p2' or row['fit_allowed']:
                raise ValueError('Supplementary annotations remain diagnostic only')
            paths[row['id']] = source['points']
        else:
            raise ValueError('Unsupported existing population')
    return paths


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--base', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    if args.output.exists():
        raise FileExistsError('Use a fresh motion feature artifact path')
    base = read(args.base)
    result = append_motion(base, recover_paths(base))
    result['source']['base_feature_artifact'] = str(args.base.resolve())
    write_new(args.output, result)
    print(json.dumps(dict(rows=len(result['rows']), columns=len(result['feature_names']),
                          version=VERSION, missing=result['counts']['motion_missing'])))
