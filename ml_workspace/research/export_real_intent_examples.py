"""Select existing real observations for frozen-model explanation; never fit."""
import gzip
import json
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
DATA = ROOT / 'ml_workspace/datasets/processed'
RESEARCH = DATA / 'external-continuation-20261120'
OUT = RESEARCH / 'actual-model-examples-v1'


def read(path):
    opener = gzip.open if str(path).endswith('.gz') else open
    with opener(path, 'rt', encoding='utf-8') as stream:
        return json.load(stream)


def write(path, value):
    if path.exists():
        raise FileExistsError(path)
    with gzip.open(path, 'wt', encoding='utf-8') as stream:
        json.dump(value, stream, ensure_ascii=False, separators=(',', ':'))


def main():
    OUT.mkdir(exist_ok=True)
    native = read(RESEARCH / 'repeat-native-fixture-v1.json.gz')
    parity = read(RESEARCH / 'six-book-effect-forest-v1/parity-vectors.json.gz')
    scores = {row['id']: row['expected_probability'] for row in parity['rows']}
    inputs = read(RESEARCH / 'six-book-unified-intent-v1/input.json.gz')
    native_rows = {row['id']: row for row in native['rows']}
    selected = []
    for group in ['B1', 'B2', 'B3', 'B4', 'B5', 'B6']:
        eligible = [row for row in inputs['rows']
                    if row['group'] == group and row['runtime_eligible']
                    and row['id'] in native_rows and row['id'] in scores
                    and native_rows[row['id']]['resolved']
                    and native_rows[row['id']]['python_missing_reason'] is None]
        normal = max((row for row in eligible if row['population'] == 'normal'),
                     key=lambda row: scores[row['id']])
        deletion = min((row for row in eligible if row['label'] == 1
                        and row['population'] != 'diagnostic_p2'),
                       key=lambda row: scores[row['id']])
        selected.extend([normal, deletion])
    rows = []
    for row in selected:
        source = dict(native_rows[row['id']])
        source['expected_probability'] = scores[row['id']]
        rows.append(source)
    write(OUT / 'selected-native.json.gz', {
        'schema': native['schema'], 'rows': rows,
        'pages': {key: native['pages'][key] for key in {r['page_key'] for r in rows}},
        'role': 'real_examples_current_frozen_inference_only',
    })
    normal_pages = read(DATA / 'erase-intent-v3/action-normalization-20261118/normal-writing-input.json.gz')
    normals = {s['id']: (key, page, s) for key, page in normal_pages.items() for s in page['samples']}
    old = read(DATA / 'erase-intent-v3/action-normalization-20261118/adjusted-actions-v1.json.gz')
    new = read(RESEARCH / 'reserved-range-audit-v1/fixture.json.gz')
    units = {u['id']: (data['pages'], u) for data in [old, new] for u in data['units']}
    titles = ['10.25 线代作业', '10.30 线代作业', '11.5 线代作业',
              '10.18 线代作业', '10.7 线代作业', '10.7 微积分作业']
    examples = []
    for row in selected:
        native_row = native_rows[row['id']]
        if row['population'] == 'normal':
            key, page, sample = normals[row['id']]
            points = sample['pts']
            objects = page['objects'][:sample['prefix']]
            has_targets = sample['stored_targets']
            duration = sample['ms']
            page_index = int(key.rsplit(':', 1)[1])
        else:
            pages, unit = units[row['id']]
            assert len(unit['fragments']) == 1, 'No inferred cross-page gaps in examples'
            fragment = unit['fragments'][0]
            key = fragment['page_id']
            page = pages[key]
            points = fragment['points']
            objects = page['objects']
            has_targets = bool(objects)
            duration = 0
            page_index = page.get('page_index', int(key.rsplit(':', 1)[1]) if ':' in key else 0)
        assert points == native_row['points'], row['id']
        examples.append({
            'id': row['id'], 'group': row['group'],
            'title': titles[int(row['group'][1:]) - 1], 'page': page_index + 1,
            'label': row['label'], 'points': points, 'objects': objects,
            'width': page['width'], 'height': page['height'],
            'duration_ms': duration, 'has_targets': has_targets,
            'expected_probability': scores[row['id']],
        })
    write(OUT / 'selected-contexts.json.gz', {
        'role': 'real_original_context_frozen_inference_only',
        'selection': 'highest_scoring_eligible_normal_and_lowest_scoring_eligible_deletion_per_book',
        'examples': examples,
    })
    for example in examples:
        print(example['group'], example['label'], example['id'], example['expected_probability'])


if __name__ == '__main__':
    main()
