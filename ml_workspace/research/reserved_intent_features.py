"""Extract reserved annotation observations without fitting or joining strokes.

Input is produced by the native test-set exporter after production archive
decoding. Each stored red object remains an observation, not an asserted full
physical action. Per-row files preserve progress for a long extraction.
"""
import argparse
import gzip
import json
from pathlib import Path
import time

from ml_workspace.datasets.action_workflow import write_new
from ml_workspace.research.action_intent_features import BASE_NAMES
from ml_workspace.research.body_context import PageContext, page_strokes
from ml_workspace.research.body_contacts import FEATURE_NAMES as BODY_NAMES, extract_contacts, prepare_body
from ml_workspace.research.frozen_geometry import row_feature_values
from ml_workspace.research.grid_geometry import FEATURE_NAMES as GRID_NAMES, extract_grid
from ml_workspace.research.trajectory_geometry import FEATURE_NAMES as GEOMETRY_NAMES, extract_geometry


def read(path):
    with gzip.open(path, 'rt', encoding='utf-8') as stream:
        return json.load(stream)


def extract(input_path, output):
    input_path, output = Path(input_path).resolve(), Path(output)
    data = read(input_path)
    if data['role'] != 'reserved_test_only_no_fitting_or_calibration':
        raise ValueError('This extractor accepts reserved evaluation observations only')
    identity = dict(input=str(input_path), bytes=input_path.stat().st_size,
                    modified_ns=input_path.stat().st_mtime_ns,
                    feature_names=BASE_NAMES+list(GRID_NAMES))
    receipt = output/'input-identity.json'
    if output.exists():
        if not receipt.exists() or json.loads(receipt.read_text(encoding='utf-8')) != identity:
            raise ValueError('Changed input requires a new extraction directory')
    else:
        output.mkdir(parents=True)
        with receipt.open('x', encoding='utf-8') as stream:
            json.dump(identity, stream, indent=2)
    contexts = {key: PageContext(page_strokes(page)) for key, page in data['pages'].items()}
    prepared, rows = {}, []
    for index, row in enumerate(data['rows']):
        target = output/f'row-{index:04d}.json'
        if target.exists():
            saved = json.loads(target.read_text(encoding='utf-8'))
            if saved['id'] != row['id']:
                raise ValueError('Checkpoint belongs to a different observation')
            rows.append(saved)
            continue
        started = time.monotonic()
        context = contexts[row['page_key']]
        neighbors = context.neighbors(row['points'])
        bodies = []
        for stroke in neighbors:
            key = (row['page_key'], stroke.source_index)
            if key not in prepared:
                prepared[key] = prepare_body(stroke.points)
            bodies.append(prepared[key])
        control = row_feature_values(row)
        geometry = extract_geometry(row['points'])
        contact = extract_contacts(row['points'], bodies)
        grid = extract_grid(row['points'], row['local_scale'])
        features = {name: control.get(name) for name in BASE_NAMES}
        for names, values in ((GEOMETRY_NAMES, geometry), (BODY_NAMES, contact), (GRID_NAMES, grid)):
            features.update({name: None if values is None else values[name] for name in names})
        saved = dict(id=row['id'], group=row['group'], population='reserved_p1_red_observation',
            label=1, fit_allowed=False, reserved_test_group=True, unit=row['unit'],
            runtime_eligible=row['features_dart'] is not None and row['has_ink_targets'],
            baseline_standard=row['baseline_standard'], neighbors=len(neighbors),
            missing_families=[name for name, value in
                (('intrinsic', geometry), ('contact', contact), ('grid', grid)) if value is None],
            values=[features[name] for name in identity['feature_names']],
            elapsed_seconds=time.monotonic()-started)
        with target.open('x', encoding='utf-8') as stream:
            json.dump(saved, stream, allow_nan=False)
        rows.append(saved)
        if (index+1) % 10 == 0 or index == 0:
            print(f'reserved features {index+1}/{len(data["rows"])}; last {saved["elapsed_seconds"]:.2f}s',
                  flush=True)
    final = output/'features.json.gz'
    if not final.exists():
        write_new(final, dict(schema_version=1, feature_names=identity['feature_names'],
            role=data['role'], unit='stored_red_object_not_yet_normalized_physical_action', rows=rows))
    print(f'Completed {len(rows)} reserved observations; no fitting or threshold selection.', flush=True)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--input', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    extract(args.input, args.output)
