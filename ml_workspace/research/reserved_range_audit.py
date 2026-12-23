"""Bind historical scope references after an all-body production replay.

Purple geometry is used only for offline scoring, never runtime candidates.
Original CSV labels are not promoted to reviewed truth. Ambiguous associations,
boundary objects and unconfirmed physical-action identities remain explicit.
"""
import argparse
from collections import Counter, defaultdict
import csv
import gzip
import json
from pathlib import Path

import numpy as np

from ml_workspace.research.annotation_inventory import annotation_kind, inventory_note
from ml_workspace.research.body_context import load_notebook
from ml_workspace.research.gesture_corrections import touched_edges
from ml_workspace.research.range_scope_metrics import evaluate
from ml_workspace.research.scope_assembly import _interval, assemble_note
from ml_workspace.research.scope_geometry import PolygonRegion


def read(path):
    opener = gzip.open if str(path).endswith('.gz') else open
    with opener(path, 'rt', encoding='utf-8') as stream:
        return json.load(stream)


def write_new(path, value):
    opener = gzip.open if str(path).endswith('.gz') else open
    with opener(path, 'xt', encoding='utf-8') as stream:
        json.dump(value, stream, ensure_ascii=False, allow_nan=False, separators=(',', ':'))


def build_fixture(manifest_path, observations, historical_rows):
    """Recover exact source indices; retain every observation and body object."""
    manifest_path = Path(manifest_path)
    manifest = read(manifest_path)
    sources, inventories, identity_audit = {}, {}, {}
    for record in manifest['records']:
        if (record['author_id'] != 'p1' or record['fit_allowed']
                or record['threshold_selection_allowed']):
            raise ValueError('Expected p1 reserved test records, with no fitting permission')
        group = record['book_group']
        if group in sources:
            raise ValueError('Duplicate test book group')
        note = load_notebook(manifest_path.parent / record['test_file'])
        sources[group] = note
        counts = Counter(annotation_kind(o.get('color', 0xff243346))
                         for page in note['pages'] for o in page['objects']
                         if o.get('type', 'ink') == 'ink')
        inventory = inventory_note(note, f'reserved:{group}', dict(
            annotation_author_id='p1', body_group=group,
            red_objects=counts['red'], purple_objects=counts['purple']))
        inventories[group] = inventory
        red = [a for a in inventory['annotations'] if a['kind'] == 'red']
        # Existing link analysis is diagnostic only. Re-labelling the in-memory
        # copy lets the same time/style/edge checks inspect red input segments.
        links = assemble_note(dict(inventory, annotations=[dict(a, kind='purple') for a in red]))
        page_map = {p['page_id']: p for p in inventory['pages']}
        identity_audit[group] = dict(
            counts=dict(counts), red_stored_observations=len(red),
            red_invalid_time_intervals=sum(_interval(a) is None for a in red),
            red_minimum_points=min(len(a['points_page']) for a in red),
            red_page_edge_observations=sum(bool(touched_edges(
                a['points_page'], page_map[a['page_id']]['width'],
                page_map[a['page_id']]['height'])) for a in red),
            red_link_candidates=links['candidate_links'],
            physical_action_identity='stored_continuous_observation_not_author_confirmed',
            source_objects_joined=0)
        for page_index, page in enumerate(note['pages']):
            key = f'{group}:{page_index}'
            actual = observations['pages'][key]
            expected = {o['id'] for o in page['objects']
                        if o.get('type', 'ink') == 'ink'
                        and annotation_kind(o.get('color', 0xff243346)) == 'body'}
            if expected != {o['id'] for o in actual['objects']}:
                raise ValueError('Native replay body universe differs from original source')

    red_lookup = {}
    source_lookup = {}
    for group, inventory in inventories.items():
        for annotation in inventory['annotations']:
            key = group, annotation['page_index'], annotation['source_index']
            source_lookup[key] = annotation
            if annotation['kind'] == 'red':
                identifier = f"test:{group}:{annotation['page_index']}:{annotation['raw_object']['id']}"
                red_lookup[identifier] = annotation
    if len(observations['rows']) != len(red_lookup) or set(red_lookup) != {
            row['id'] for row in observations['rows']}:
        raise ValueError('Reserved observation membership is not exhaustive and unique')
    for row in observations['rows']:
        if not np.allclose(red_lookup[row['id']]['points_page'], row['points'], rtol=0, atol=1e-6):
            raise ValueError('Native and source gesture geometry differ')

    associations = defaultdict(set)
    scopes = {}
    for row in historical_rows:
        group, page_index = row['source'], int(row['page']) - 1
        red = source_lookup[group, page_index, int(row['red_index'])]
        purple = source_lookup[group, page_index, int(row['purple_index'])]
        if red['kind'] != 'red' or purple['kind'] != 'purple':
            raise ValueError('Historical indices do not reference red/purple source ink')
        page_key = f'{group}:{page_index}'
        body = sources[group]['pages'][page_index]['objects'][int(row['blue_index'])]
        if body['id'] not in {o['id'] for o in observations['pages'][page_key]['objects']}:
            raise ValueError('Historical body index is not in the complete source universe')
        identifier = f"test:{group}:{page_index}:{red['raw_object']['id']}"
        scope_id = purple['source_key']
        associations[identifier].add(scope_id)
        scopes[scope_id] = dict(id=scope_id, page_id=page_key, points=purple['points_page'],
            reference_role='historical_association_only_not_exact_target_truth')

    units = []
    for row in observations['rows']:
        identifiers = sorted(associations[row['id']])
        state = ('single_scope_reference' if len(identifiers) == 1 else
                 'no_scope_reference' if not identifiers else 'multiple_scope_unresolved')
        if len(identifiers) == 1:
            try:
                PolygonRegion(scopes[identifiers[0]]['points'])
            except ValueError:
                state = 'invalid_scope_reference'
        units.append(dict(id=row['id'], group=row['group'], scope_state=state,
            identity='stored_continuous_observation_not_author_confirmed',
            associations=[dict(page_id=row['page_key'], scope_id=i) for i in identifiers],
            fragments=[dict(page_id=row['page_key'], points=row['points'])]))
    return dict(schema_version=1, role='reserved_offline_scoring_only',
        runtime_candidates='complete original body; independent of purple',
        pages=observations['pages'], scopes=list(scopes.values()), units=units,
        identity_audit=identity_audit)


def bind_replay(fixture, replay):
    if replay['candidate_universe'] != 'all_original_body_objects_on_the_page':
        raise ValueError('Replay must use all source body objects')
    rows = {r['id']: r for r in replay['observations']}
    if len(rows) != len(replay['observations']) or set(rows) != {u['id'] for u in fixture['units']}:
        raise ValueError('Replay observations differ from source fixture')
    bound = []
    for unit in fixture['units']:
        row = rows[unit['id']]
        page_key = row['page_key']
        expected = {o['id'] for o in fixture['pages'][page_key]['objects']}
        objects = row['objects']
        if len(objects) != len(expected) or {o['object_id'] for o in objects} != expected:
            raise ValueError('Replay silently omitted or duplicated body objects')
        bound.append(dict(unit, objects=[dict(object_id=o['object_id'], page_id=page_key,
            truth='unreviewed', geometry_key=o['geometry_key'], baseline=o, candidate=o)
            for o in objects]))
    return dict(original_geometry=replay['original_geometry'], units=bound)


def score_triggers(unit, conditional, triggered, aborted=False):
    """Reuse exact conditional geometry, without re-running an executor."""
    counters = Counter()
    for obj in conditional['objects']:
        label = obj['training_label']
        status = obj['outcomes']['candidate'] if triggered else 'unchanged'
        counters['body_pairs_scored'] += 1
        counters[(label or 'unresolved') + '_pairs'] += 1
        if label == 'delete_whole':
            counters['target_residual_pairs'] += status != 'full'
        elif label == 'protect':
            counters['protected_changed_pairs'] += status != 'unchanged'
        elif label is None:
            counters['boundary_changed_pairs'] += status != 'unchanged'
    # This is a geometry diagnostic, not author-reviewed full-action acceptance.
    counters['units'] = 1
    counters['triggered_units'] = int(triggered)
    counters['unresolved_scope_units'] = int(unit['scope_state'] != 'single_scope_reference')
    counters['no_provable_target_units'] = int(counters['delete_whole_pairs'] == 0)
    counters['geometry_complete_units'] = int(
        unit['scope_state'] == 'single_scope_reference'
        and counters['delete_whole_pairs'] > 0
        and not any(counters[k] for k in ('target_residual_pairs', 'protected_changed_pairs',
                                        'boundary_changed_pairs'))
        and not aborted)
    counters['aborted_units'] = int(aborted and triggered)
    return dict(counters)


def input_identity(paths):
    return [dict(path=str(Path(p).resolve()), bytes=Path(p).stat().st_size,
                 modified_ns=Path(p).stat().st_mtime_ns) for p in paths]


def run(args):
    output = args.output
    manifest = read(args.test_manifest)
    files = [args.test_manifest, args.observations, args.replay, args.historical_features,
             args.predictions] + [args.test_manifest.parent / r['test_file'] for r in manifest['records']]
    identity = input_identity(files)
    receipt = output / 'input-identity.json'
    if output.exists():
        if not receipt.exists() or read(receipt) != identity:
            raise ValueError('Changed inputs require a fresh report directory')
    else:
        output.mkdir(parents=True)
        write_new(receipt, identity)
    observations, replay = read(args.observations), read(args.replay)
    with args.historical_features.open(encoding='utf-8-sig', newline='') as stream:
        historical = list(csv.DictReader(stream))
    fixture = build_fixture(args.test_manifest, observations, historical)
    bound = bind_replay(fixture, replay)
    if not (output / 'fixture.json.gz').exists():
        write_new(output / 'fixture.json.gz', fixture)
    predictions = read(args.predictions)
    routes = {'stock': {r['id']: r['baseline_triggered'] for r in replay['observations']}}
    for name, model in predictions['models'].items():
        routes[name] = {r['id']: r['triggered'] for r in model['predictions']}
        if set(routes[name]) != set(routes['stock']):
            raise ValueError('Frozen predictions and executor membership differ')
        routes['stock_or_' + name] = {i: routes['stock'][i] or routes[name][i] for i in routes['stock']}
    execution = {r['id']: r for r in replay['observations']}
    group_counts = {name: defaultdict(Counter) for name in routes}
    units = []
    for index, unit in enumerate(bound['units']):
        path = output / f'conditional-{index:04d}.json.gz'
        if path.exists():
            conditional = read(path)
            if conditional['unit_id'] != unit['id']:
                raise ValueError('Checkpoint unit identity differs')
        else:
            conditional = evaluate(fixture, dict(original_geometry=bound['original_geometry'], units=[unit]))
            conditional['unit_id'] = unit['id']
            write_new(path, conditional)
        result = dict(id=unit['id'], group=unit['group'], scope_state=unit['scope_state'], routes={})
        for route, decisions in routes.items():
            score = score_triggers(unit, conditional, decisions[unit['id']], execution[unit['id']]['aborted'])
            result['routes'][route] = score
            group_counts[route][unit['group']].update(score)
        units.append(result)
        if (index + 1) % 20 == 0:
            print(f'Scope geometry scored {index+1}/{len(bound["units"])}', flush=True)
    summary = dict(schema_version=1,
        interpretation='provisional geometry diagnostics; original associations and boundaries not author-reviewed',
        fitting=False, threshold_selection=False, runtime_promoted=False,
        observations=len(units), reference_states=dict(Counter(u['scope_state'] for u in units)),
        identity_audit=fixture['identity_audit'],
        all_body_pairs=sum(len(r['objects']) for r in replay['observations']),
        routes={name: {group: dict(counts) for group, counts in groups.items()}
                for name, groups in group_counts.items()}, units=units)
    if not (output / 'summary.json').exists():
        write_new(output / 'summary.json', summary)
    print(json.dumps({k: summary[k] for k in ('observations', 'reference_states', 'routes')}, indent=2), flush=True)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ('test-manifest', 'observations', 'replay', 'historical-features', 'predictions', 'output'):
        parser.add_argument('--' + name, type=Path, required=True)
    run(parser.parse_args())
