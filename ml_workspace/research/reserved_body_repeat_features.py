"""Append only repeated-body crossings to native reserved observations."""
import argparse
from copy import deepcopy
from pathlib import Path

from ml_workspace.datasets.action_workflow import write_new
from ml_workspace.research.body_context import PageContext, page_strokes
from ml_workspace.research.body_contacts import prepare_body
from ml_workspace.research.body_repeat_geometry import FEATURE_NAMES, VERSION, extract_body_repeat
from ml_workspace.research.motion_intent_features import read


def extract(base_path, native_path, output):
    base, native = read(base_path), read(native_path)
    role = 'reserved_test_only_no_fitting_or_calibration'
    if base['role'] != role or native['role'] != role or len(base['feature_names']) != 55:
        raise ValueError('Expected reserved native observations and their frozen 55-column base')
    if [r['id'] for r in base['rows']] != [r['id'] for r in native['rows']]:
        raise ValueError('Reserved observation identities or order changed')
    pages = {key: PageContext(page_strokes(page)) for key, page in native['pages'].items()}
    result = deepcopy(base)
    prepared = {}
    for row, source in zip(result['rows'], native['rows']):
        if row['fit_allowed'] or not row['reserved_test_group'] or row['group'] != source['group']:
            raise ValueError('Reserved role changed')
        bodies = []
        for stroke in pages[source['page_key']].neighbors(source['points'], padding_ratio=0):
            if stroke.locked or stroke.opacity <= 0:
                continue
            key = source['page_key'], stroke.source_index
            if key not in prepared:
                prepared[key] = prepare_body(stroke.points)
            bodies.append(prepared[key])
        values = extract_body_repeat(source['points'], bodies)
        row['values'] += [None if values is None else values[n] for n in FEATURE_NAMES]
    result['feature_names'] += list(FEATURE_NAMES)
    result['body_repeat_version'] = VERSION
    result['source'] = dict(base=str(base_path.resolve()), native=str(native_path.resolve()),
        context='all original eligible body objects whose bbox intersects the gesture; no annotation filter')
    write_new(output, result)
    print(f'Completed {len(result["rows"])} reserved observations; no fitting or calibration.', flush=True)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ('base', 'native', 'output'):
        parser.add_argument('--'+name, type=Path, required=True)
    args = parser.parse_args()
    extract(args.base, args.native, args.output)
