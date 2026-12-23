"""Append repeated-body crossings using existing source/prefix bindings.

Writes chunks for restartable extraction; reserved books and p2 stay excluded
from fitting. No new test annotations or purple scope candidates are loaded.
"""
import argparse
from collections import Counter
from copy import deepcopy
import gzip
import json
from pathlib import Path
import time

import numpy as np

from ml_workspace.datasets.action_workflow import write_new
from ml_workspace.research.body_context import Stroke, PageContext
from ml_workspace.research.body_contacts import prepare_body
from ml_workspace.research.body_repeat_geometry import FEATURE_NAMES, VERSION, extract_body_repeat
from ml_workspace.research.motion_intent_features import read, recover_paths


def extract(base_path, output):
    base_path, output = Path(base_path).resolve(), Path(output)
    data = read(base_path)
    if len(data['feature_names']) != 55:
        raise ValueError('Expected the unchanged 55-column base')
    manifest_path = Path(data['source']['manifest'])
    manifest = read(manifest_path)
    context_path = manifest_path.parent.parent / manifest['artifacts']['body_context']['path']
    paths = recover_paths(data)
    context = read(context_path)
    sources = [base_path, manifest_path, Path(data['approved_dataset']), Path(data['source']['normal']), context_path]
    identity = dict(version=VERSION, sources=[dict(path=str(p.resolve()), bytes=p.stat().st_size,
        modified_ns=p.stat().st_mtime_ns) for p in sources])
    receipt = output/'input-identity.json'
    if output.exists():
        if not receipt.exists() or read(receipt) != identity:
            raise ValueError('Changed input requires a new extraction directory')
    else:
        output.mkdir(parents=True)
        write_new(receipt, identity)
    pages, prepared, rows = {}, {}, []
    for start in range(0, len(data['rows']), 250):
        chunk_path = output/f'chunk-{start//250:03d}.json.gz'
        batch = data['rows'][start:start+250]
        if chunk_path.exists():
            chunk = read(chunk_path)
            if [r['id'] for r in chunk] != [r['id'] for r in batch]:
                raise ValueError('Checkpoint observation order changed')
            rows.extend(chunk)
            continue
        chunk = []
        for old in batch:
            started = time.monotonic()
            row = deepcopy(old)
            binding = context['bindings'][row['source_row']]
            policy = 'negative_page_prefix' if row['label'] == 0 else 'positive_original_body'
            if (binding['context_order_policy'] != policy
                    or (row['label'] == 0 and binding['prefix_count'] is None)
                    or (row['label'] == 1 and binding['prefix_count'] is not None)):
                raise ValueError('Context temporal policy changed')
            values, reason = None, None
            if not row['observed_continuous']:
                reason = 'unobserved_discontinuous_motion'
            elif binding['context_status'] != 'resolved':
                reason = binding.get('context_missing_reason') or 'unresolved_body_context'
            else:
                key = binding['page_key']
                if key not in pages:
                    pages[key] = PageContext([Stroke(s['object_id'], s['source_index'], np.asarray(s['points'], float),
                        tuple(s['bounds']), s['locked'], s['opacity']) for s in context['pages'][key]['strokes']])
                points = paths[row['id']]
                if points:
                    neighbors = pages[key].neighbors(points, binding['prefix_count'], padding_ratio=0)
                    bodies = []
                    try:
                        for stroke in neighbors:
                            if stroke.locked or stroke.opacity <= 0:
                                continue
                            cache_key = key, stroke.source_index
                            if cache_key not in prepared:
                                prepared[cache_key] = prepare_body(stroke.points)
                            bodies.append(prepared[cache_key])
                        values = extract_body_repeat(points, bodies)
                    except ValueError as error:
                        reason = str(error)
                if values is None and reason is None:
                    reason = 'invalid_or_collapsed_gesture'
            row['values'] += [None if values is None else values[name] for name in FEATURE_NAMES]
            row['body_repeat_missing_reason'] = reason
            row['body_repeat_elapsed_seconds'] = time.monotonic()-started
            chunk.append(row)
        write_new(chunk_path, chunk)
        rows.extend(chunk)
        print(f'Repeated-body features {len(rows)}/{len(data["rows"])}', flush=True)
    result = deepcopy(data)
    result['rows'] = rows
    result['feature_names'] += list(FEATURE_NAMES)
    result['body_repeat_version'] = VERSION
    result['source']['base_feature_artifact'] = str(base_path)
    result['protocol']['body_repeat_addition'] = dict(version=VERSION,
        context='complete original eligible polylines intersecting gesture bbox; source prefix for negatives',
        crossing='proper crossings after whole-path 128-point arc sampling',
        sparse_targets='zero crossings are measurements, never a rejection gate',
        missing='all observations retained; preprocessing only on model training sources',
        inspection_exposure='new reserved misses motivated hypothesis; not pristine holdout')
    result['counts']['body_repeat_missing'] = dict(Counter(r['population'] for r in rows if r['body_repeat_missing_reason']))
    if not (output/'features.json.gz').exists():
        write_new(output/'features.json.gz', result)
    print(json.dumps(dict(rows=len(rows), columns=len(result['feature_names']), missing=result['counts']['body_repeat_missing'])), flush=True)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--base', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    extract(args.base, args.output)
