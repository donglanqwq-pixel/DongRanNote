"""Checkpointed return descriptors on the unchanged native source prefixes."""
import argparse
from pathlib import Path
import time

import numpy as np

from ml_workspace.datasets.action_workflow import write_new
from ml_workspace.research.body_contacts import prepare_body
from ml_workspace.research.body_return_geometry import FEATURE_NAMES, VERSION, extract_body_returns
from ml_workspace.research.range_scope_metrics import read


def extract(native_path, output):
    native_path = native_path.resolve()
    fixture = read(native_path)
    if fixture['schema'] != 'repeat_native_parity_v1':
        raise ValueError('Expected raw native observations with original prefixes')
    identity = dict(version=VERSION, path=str(native_path), bytes=native_path.stat().st_size,
                    modified_ns=native_path.stat().st_mtime_ns)
    if output.exists():
        if read(output/'identity.json') != identity:
            raise ValueError('Changed geometry requires a fresh extraction directory')
    else:
        output.mkdir(parents=True)
        write_new(output/'identity.json', identity)
    cache, records = {}, []
    for start in range(0, len(fixture['rows']), 250):
        path = output/f'chunk-{start//250:03d}.json.gz'
        batch = fixture['rows'][start:start+250]
        if path.exists():
            saved = read(path)
            if [z['id'] for z in saved] != [z['id'] for z in batch]:
                raise ValueError('Checkpoint source order changed')
            records.extend(saved)
            continue
        chunk = []
        for row in batch:
            started = time.monotonic()
            values, reason = None, None
            if row['points'] is None:
                reason = 'unobserved_discontinuous_motion'
            elif not row['resolved']:
                reason = 'unresolved_body_context'
            else:
                points = np.asarray(row['points'], float)
                low, high = points.min(axis=0), points.max(axis=0)
                bodies = []
                for b in fixture['pages'][row['page_key']]['strokes']:
                    if (b['locked'] or b['opacity'] <= 0 or row['prefix_count'] is not None
                            and b['source_index'] >= row['prefix_count']):
                        continue
                    bounds = b['bounds']
                    if bounds[0] > high[0] or bounds[2] < low[0] or bounds[1] > high[1] or bounds[3] < low[1]:
                        continue
                    key = row['page_key'], b['source_index']
                    if key not in cache:
                        cache[key] = prepare_body(b['points'])
                    bodies.append(cache[key])
                values = extract_body_returns(points, bodies)
                if values is None:
                    reason = 'invalid_or_collapsed_gesture'
            chunk.append(dict(id=row['id'], population=row['population'],
                values=[None if values is None else values[n] for n in FEATURE_NAMES],
                missing_reason=reason, elapsed_seconds=time.monotonic()-started))
        write_new(path, chunk)
        records.extend(chunk)
        print(f'Return geometry {len(records)}/{len(fixture["rows"])}', flush=True)
    write_new(output/'features.json.gz', dict(schema_version=1, version=VERSION,
        source=identity, feature_names=list(FEATURE_NAMES), rows=records,
        unit='unchanged source observations; no fitted model or new physical action identity'))


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--native', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    extract(args.native, args.output)
