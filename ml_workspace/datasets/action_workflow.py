"""Cleaned action extraction and reviewed, source-grouped consumer datasets."""
import argparse
from copy import deepcopy
import gzip
import json
from pathlib import Path

from ml_workspace.datasets.study import _private_file
from ml_workspace.research.normalize_actions import read
from ml_workspace.research.range_execution_replay import build_fixture
from ml_workspace.research.range_scope_metrics import evaluate, review_index


def write_new(path, value):
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    opener = gzip.open if path.suffix == '.gz' else open
    with opener(path, 'xt', encoding='utf-8') as stream:
        json.dump(value, stream, ensure_ascii=False, allow_nan=False, separators=(',', ':'))


def extract(manifest):
    root = Path(manifest).resolve().parent.parent
    index = read(manifest)
    review_path = _private_file(root, index['artifacts']['action_cleaning_review']['path'])
    review = read(review_path)
    if review.get('status') != 'approved' or review.get('pending_items'):
        raise ValueError('Complete visual cleaning approval is required before extraction')
    expected = read(_private_file(root, review['approved_preview']))
    if 'independent_book_recipe' in index['artifacts']:
        from ml_workspace.research.independent_book_intake import build_fixture as independent_fixture
        candidate = independent_fixture(manifest)
    else:
        candidate = build_fixture(manifest)
    # The manifest selects the reviewed artifacts; its spelling is not data.
    candidate['source']['manifest'] = expected['source']['manifest']
    if candidate != expected:
        raise ValueError('Sources or cleaning decisions changed; review the new candidate first')
    candidate['workflow'] = dict(stage='extracted', cleaning_review=str(review_path),
                                 manifest=str(Path(manifest).resolve()),
                                 scope=','.join(sorted({u['group'] for u in candidate['units']})),
                                 split_key='book_group')
    return candidate


def verify_cleaning(data):
    workflow = data['workflow']
    manifest = Path(workflow['manifest'])
    root = manifest.resolve().parent.parent
    index = read(manifest)
    path = _private_file(root, index['artifacts']['action_cleaning_review']['path'])
    if path != Path(workflow['cleaning_review']).resolve():
        raise ValueError('Dataset refers to a superseded cleaning review')
    review = read(path)
    if review.get('status') != 'approved' or review.get('pending_items'):
        raise ValueError('Cleaning approval is absent or revoked')
    original = {k: v for k, v in data.items() if k not in ('workflow', 'adjustment')}
    if original != read(_private_file(root, review['approved_preview'])):
        raise ValueError('Dataset changed outside its reviewed adjustment fields')


def approved_targets(fixture):
    manifest = Path(fixture['workflow']['manifest'])
    index = read(manifest)
    return read(_private_file(manifest.parent.parent,
                             index['artifacts']['current_range_review']['path']))


def remap_targets(fixture, reviewed):
    review_index(reviewed)
    targets = deepcopy(reviewed)
    units = {u['id']: u for u in fixture['units']}
    owners = {}
    for unit in units.values():
        for source in unit['source_units']:
            if source in owners:
                raise ValueError('Source observation belongs to multiple actions')
            owners[source] = unit
    for row in targets['queue']:
        source = row['unit']
        unit = units.get(source) or owners.get(source)
        if unit is None:
            raise ValueError('Target review references an excluded or missing action')
        page = fixture['pages'].get(row['page_id'])
        if page is None or not any(o['id'] == row['object_id'] for o in page['objects']):
            raise ValueError('Target review references a nonexistent body object')
        expected = [row['page_id']+':'+row['object_id']] + [
            a['page_id']+':'+a['scope_id'] for a in unit['associations']
            if a['page_id'] == row['page_id']]
        if sorted(row['source_keys']) != sorted(expected):
            raise ValueError('Target review object/scope membership changed')
        row['source_unit'] = source
        row['unit'] = unit['id']
        row['review_key'] = unit['id']+':'+row['object_id']
    review_index(targets)
    return targets


def adjust(fixture, reviewed):
    """Attach reviewed targets without changing trajectories or original labels."""
    if fixture.get('workflow', {}).get('stage') != 'extracted':
        raise ValueError('Adjustment requires a cleaned, extracted action dataset')
    verify_cleaning(fixture)
    if reviewed != approved_targets(fixture):
        raise ValueError('Target decisions differ from the approved review')
    targets = remap_targets(fixture, reviewed)
    result = deepcopy(fixture)
    units = {u['id']: u for u in fixture['units']}
    groups = sorted({u['group'] for u in units.values()})
    result['adjustment'] = dict(reviewed_targets=targets, folds=[
        dict(held_out=group,
             train_actions=[u['id'] for u in units.values() if u['group'] != group],
             test_actions=[u['id'] for u in units.values() if u['group'] == group])
        for group in groups])
    result['workflow']['stage'] = 'adjusted'
    return result


def load_ready(path):
    """Shared test/training input; folds never split one action or source book."""
    data = read(path)
    if data.get('workflow', {}).get('stage') != 'adjusted':
        raise ValueError('Tests/training require the adjusted action dataset')
    verify_cleaning(data)
    units = {u['id']: u for u in data['units']}
    if len(units) != len(data['units']):
        raise ValueError('Duplicate action identity')
    folds = data['adjustment']['folds']
    if (len(folds) != len({u['group'] for u in units.values()})
            or {f['held_out'] for f in folds} != {u['group'] for u in units.values()}):
        raise ValueError('Incomplete source-book folds')
    for fold in folds:
        train, test = fold['train_actions'], fold['test_actions']
        if (len(train)+len(test) != len(units) or set(train) & set(test)
                or set(train) | set(test) != set(units)
                or any(units[k]['group'] == fold['held_out'] for k in train)
                or any(units[k]['group'] != fold['held_out'] for k in test)):
            raise ValueError('Action/source-book split leakage')
    if data['adjustment']['reviewed_targets'] != remap_targets(data, approved_targets(data)):
        raise ValueError('Adjusted target decisions differ from the approved review')
    return data


def score(data, replay):
    units = {u['id']: u for u in data['units']}
    if (len(replay['units']) != len(units)
            or {u['id'] for u in replay['units']} != set(units)):
        raise ValueError('Replay must cover every adjusted action exactly once')
    for result in replay['units']:
        expected = units[result['id']]
        if any(result[k] != expected[k] for k in ('group', 'scope_state', 'associations')):
            raise ValueError('Replay action or scope identity changed')
        pages = {f['page_id'] for f in expected['fragments']}
        members = {(pid, obj['id']) for pid in pages for obj in data['pages'][pid]['objects']}
        actual = [(obj['page_id'], obj['object_id']) for obj in result['objects']]
        if len(actual) != len(members) or set(actual) != members:
            raise ValueError('Replay omitted or duplicated source body objects')
    return evaluate(data, replay, data['adjustment']['reviewed_targets'])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest='command', required=True)
    p = commands.add_parser('extract')
    p.add_argument('--manifest', required=True)
    p.add_argument('--output', required=True)
    p = commands.add_parser('adjust')
    p.add_argument('--input', required=True)
    p.add_argument('--reviewed', required=True)
    p.add_argument('--output', required=True)
    p = commands.add_parser('check')
    p.add_argument('--input', required=True)
    p = commands.add_parser('score')
    p.add_argument('--input', required=True)
    p.add_argument('--result', required=True)
    p.add_argument('--output', required=True)
    args = parser.parse_args()
    if args.command == 'extract':
        data = extract(args.manifest)
    elif args.command == 'adjust':
        data = adjust(read(args.input), read(args.reviewed))
    else:
        data = load_ready(args.input)
        if args.command == 'score':
            data = score(data, read(args.result))
    if args.command != 'check':
        write_new(args.output, data)
    count = (sum(g['units'] for g in data['summary'].values()) if args.command == 'score'
             else len(data['units']))
    print(json.dumps(dict(command=args.command, actions=count), ensure_ascii=False))


if __name__ == '__main__':
    main()
