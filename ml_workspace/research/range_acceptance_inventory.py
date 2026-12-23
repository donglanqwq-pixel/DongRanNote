"""Join frozen range evidence into a private inventory and optional real replay data.

No geometry measurement, relabeling, training, native execution or model changes.
Run from the repository root with ``python -m ml_workspace.research.range_acceptance_inventory``.
"""
import argparse
from collections import Counter
from pathlib import Path
from urllib.parse import quote

from ml_workspace.datasets.action_workflow import write_new
from ml_workspace.research.range_scope_metrics import read


ROOT = Path('ml_workspace/datasets/processed/external-continuation-20261120')
OLD_FIXTURE = Path('ml_workspace/datasets/processed/erase-intent-v3/'
                   'action-normalization-20261118/adjusted-actions-v1.json.gz')
FILES = {
    'old_replay': 'bounded-return-candidate-v2/old-replay.json.gz',
    'new_replay': 'bounded-return-candidate-v2/new-replay.json.gz',
    'old_residuals': 'old-precise-residuals-v3.json',
    'new_labels': 'ownership-candidate-v1/new-scope-metrics.json.gz',
    'gates': 'range-call-gates-v2/findings.json',
    'rotation': 'single-body-support-v1/findings.json',
    'examples': 'actual-model-examples-v1/display-data.json',
    'new_fixture': 'reserved-range-audit-v1/fixture.json.gz',
}


def require(condition, message):
    if not condition:
        raise ValueError(message)


def stable_id(kind, *parts):
    return kind + '/' + '/'.join(quote(str(p), safe='') for p in parts)


def index_replay(replay):
    units, objects = {}, {}
    for unit in replay['units']:
        require(unit['id'] not in units, 'Duplicate replay unit')
        units[unit['id']] = unit
        for obj in unit['objects']:
            key = unit['id'], obj['page_id'], obj['object_id']
            require(key not in objects, 'Duplicate replay object pair')
            require(obj['geometry_key'] in replay['original_geometry'], 'Missing original geometry')
            require(obj['candidate']['status'] in ('full', 'partial', 'unchanged'), 'Unknown status')
            objects[key] = obj
    return units, objects


def reference(source, **selector):
    return dict(source=source, **selector)


def pair_record(cohort, key, obj, label_basis, evidence, cause='unknown'):
    return dict(id=stable_id(cohort, *key), cohort=cohort, unit=key[0],
                page_id=key[1], object_id=key[2], label_basis=label_basis,
                status=obj['candidate']['status'], cause=cause, evidence=evidence)


def frozen_new_label_keys(units, objects, fixture):
    """Validate every saved object/observation join before selecting scored pairs."""
    fixture_units = {unit['id']: unit for unit in fixture['units']}
    require(len(fixture_units) == len(fixture['units']), 'Duplicate new fixture unit')
    require(set(fixture_units) == set(units) and len(units) == 296,
            'Frozen new observation coverage changed')
    expected_objects = set()
    eligible_objects = set()
    for page_id, page in fixture['pages'].items():
        page_ids = [obj['id'] for obj in page['objects']]
        require(len(page_ids) == len(set(page_ids)), 'Duplicate new fixture page object')
        for obj in page['objects']:
            if (not obj.get('locked', False) and obj.get('opacity', 1) > 0
                    and ((obj.get('color', 0xff000000) >> 24) & 255) > 0):
                eligible_objects.add((page_id, obj['id']))
    expected_labels = set()
    for unit_id, fixture_unit in fixture_units.items():
        unit = units[unit_id]
        require(all(unit[field] == fixture_unit[field]
                    for field in ('group', 'scope_state', 'associations')),
                'New fixture/replay observation metadata changed')
        page_ids = {fragment['page_id'] for fragment in fixture_unit['fragments']}
        associated_pages = {association['page_id'] for association in unit['associations']}
        scored = unit['scope_state'] in ('single_scope_reference', 'confirmed_purple')
        for page_id in page_ids:
            require(page_id in fixture['pages'], 'New observation references missing page')
            for obj in fixture['pages'][page_id]['objects']:
                key = unit_id, page_id, obj['id']
                expected_objects.add(key)
                if scored and page_id in associated_pages and (page_id, obj['id']) in eligible_objects:
                    expected_labels.add(key)
    require(len(expected_objects) == 191312 and set(objects) == expected_objects,
            'Frozen new object/observation coverage changed: expected all 191312 pairs')
    require(len(expected_labels) == 174931,
            'Frozen scored object/observation universe changed: expected 174931 pairs')
    return expected_labels


def build_inventory(data, sources):
    old_units, old = index_replay(data['old_replay'])
    new_units, new = index_replay(data['new_replay'])
    expected_new_labels = frozen_new_label_keys(new_units, new, data['new_fixture'])
    fixture_units = {u['id']: u for u in data['old_fixture']['units']}
    require(set(fixture_units) == set(old_units), 'Old fixture/replay unit coverage changed')
    gap_units = {key: u for key, u in fixture_units.items()
                 if any(j['state'] == 'unobserved_gap' for j in u['joins'])}
    residuals = []
    old_seen = set()
    for row in data['old_residuals']['rows']:
        matches = [(key, obj) for key, obj in old.items()
                   if key[0] == row['unit'] and key[2] == row['object_id']]
        require(len(matches) == 1, 'Old residual must join one page/object pair')
        key, obj = matches[0]
        require(key not in old_seen, 'Duplicate old residual')
        old_seen.add(key)
        require(obj['candidate']['status'] == row['status'] != 'full', 'Old residual status drift')
        record = pair_record('old_fixed_reference_residual', key, obj,
            dict(kind=row['diagnostic_role'], source='fixed_residual_inventory',
                 replay_previous_truth=obj['truth'], reference=obj.get('reference', {})),
            [reference(sources['old_residuals'], unit=key[0], object_id=key[2]),
             reference(sources['old_replay'], unit=key[0], page_id=key[1], object_id=key[2])])
        record['diagnostic_role'] = row['role']
        record['has_unobserved_gap'] = key[0] in gap_units
        residuals.append(record)

    matches = {}
    gates = data['gates']
    require(gates['complete_native_outputs_equal'] is True, 'Call-gate equivalence missing')
    for row in gates['matches']:
        key = row['unit'], row['object_id']
        require(key not in matches, 'Duplicate gate match')
        checks = row['initial_feature_gate']
        require(checks and all(c['work'] > c['limit'] and
                c['clipped_work'] > c['limit'] == 300000 for c in checks),
                'Budget cause requires saved original and clipped work evidence')
        require(any(b['stage'] == 'member_budget' and b['allowed'] is False
                    for b in row['original_member_budgets']), 'Missing rejected member budget')
        matches[key] = row
    consumed_matches, labels_seen, boundaries, protect = set(), set(), [], Counter()
    for label in data['new_labels']['objects']:
        key = label['unit'], label['page_id'], label['object_id']
        require(key not in labels_seen and key in new, 'Duplicate or unmatched saved label')
        labels_seen.add(key)
        obj = new[key]
        require(label['group'] == new_units[key[0]]['group'] and
                label['previous_truth'] == obj['truth'] and
                label['reference'] == obj.get('reference', {}), 'Saved label identity drift')
        basis = dict(kind=label['label_source'], training_label=label['training_label'],
                     review_status=label['review_status'], human_truth_claim=False,
                     interpretation='conditional geometric reference')
        evidence = [reference(sources['new_labels'], unit=key[0], page_id=key[1], object_id=key[2]),
                    reference(sources['new_replay'], unit=key[0], page_id=key[1], object_id=key[2])]
        status = obj['candidate']['status']
        if label['training_label'] == 'delete_whole' and status != 'full':
            require(label['label_source'] == 'complete_enclosure', 'Unexpected new residual basis')
            record = pair_record('new_conditional_enclosure_residual', key, obj, basis, evidence)
            gate_key = key[0], key[2]
            if gate_key in matches:
                consumed_matches.add(gate_key)
                record['cause'] = 'shared_distance_work_budget_exceeded'
                record['budget_evidence'] = matches[gate_key]['initial_feature_gate']
                record['evidence'].append(reference(sources['gates'], unit=key[0], object_id=key[2]))
            residuals.append(record)
        elif label['training_label'] is None:
            record = pair_record('new_unresolved_boundary', key, obj, basis, evidence,
                                 cause='unreviewed_boundary_intent_unknown')
            record['changed'] = status != 'unchanged'
            boundaries.append(record)
        elif label['training_label'] == 'protect':
            protect['scored_pairs'] += 1
            protect['changed_pairs'] += status != 'unchanged'
    require(labels_seen == expected_new_labels,
            'Frozen saved label coverage changed: missing or extra scored object/observation pairs')
    require(protect['scored_pairs'] == 170544, 'Frozen protect denominator changed: expected 170544 pairs')
    require(consumed_matches == set(matches), 'Gate evidence not fully matched to current residuals')
    gaps = []
    for unit_id, unit in sorted(gap_units.items()):
        gap = dict(id=stable_id('old_action_unobserved_gap', unit_id),
                   cohort='old_action_unobserved_gap', unit=unit_id,
                   label_basis=dict(kind='saved_action_normalization_joins'),
                   status='source_trajectory_incomplete', cause='unobserved_gap',
                   joins=[j for j in unit['joins'] if j['state'] == 'unobserved_gap'],
                   related_residual_ids=[r['id'] for r in residuals if r['unit'] == unit_id],
                   evidence=[reference(sources['old_fixture'], unit=unit_id)])
        require(all(j['draw_connector'] is False for j in gap['joins']), 'Gap connector present')
        gaps.append(gap)
    rotation = data['rotation']
    counterexample = dict(id=stable_id('procedural_rotation', '1.7', '0.6'),
        cohort='procedural_rotation_counterexample', label_basis=dict(kind='saved_procedural_result'),
        status='unresolved_in_accepted_executor', cause='unknown',
        case=rotation['known_rotated_protection_counterexample'],
        research_candidate_status=rotation['status'],
        research_candidate_unscored_changes=rotation['unscored_changes'],
        evidence=[reference(sources['rotation'])])
    require(counterexample['case']['angle'] == 1.7 and rotation['production_modified'] is False
            and len(rotation['unscored_changes']) == 4, 'Rotation evidence changed')
    old_rows = [r for r in residuals if r['cohort'] == 'old_fixed_reference_residual']
    new_rows = [r for r in residuals if r['cohort'] == 'new_conditional_enclosure_residual']
    count = lambda rows: dict(Counter(r['status'] for r in rows))
    summary = dict(old_residual_pairs=len(old_rows), old_residual_actions=len({r['unit'] for r in old_rows}),
        old_statuses=count(old_rows), old_diagnostic_roles=dict(Counter(r['diagnostic_role'] for r in old_rows)),
        new_conditional_residual_pairs=len(new_rows), new_conditional_observations=len({r['unit'] for r in new_rows}),
        new_statuses=count(new_rows), all_residual_pairs=len(residuals),
        budget_confirmed_pairs=len(matches), budget_confirmed_observations=len({k[0] for k in matches}),
        cause_unknown_residual_pairs=sum(r['cause'] == 'unknown' for r in residuals),
        unresolved_boundary_pairs=len(boundaries), changed_boundary_pairs=sum(r['changed'] for r in boundaries),
        changed_boundary_observations=len({r['unit'] for r in boundaries if r['changed']}),
        old_incomplete_actions=len(gaps), old_residual_pairs_with_unobserved_gap=sum(r['has_unobserved_gap'] for r in old_rows),
        current_scored_protect=dict(protect), procedural_counterexamples=1,
        research_candidate_unscored_changes=len(rotation['unscored_changes']))
    require((summary['old_residual_pairs'], summary['old_residual_actions'], summary['new_conditional_residual_pairs'],
             summary['new_conditional_observations'], summary['changed_boundary_pairs'],
             summary['changed_boundary_observations'], summary['old_incomplete_actions']) == (17,16,84,53,9,8,6),
            'Frozen cohort coverage changed')
    require(summary['old_statuses'] == {'unchanged':10,'partial':7} and
            summary['new_statuses'] == {'unchanged':68,'partial':16} and
            summary['old_diagnostic_roles'] == {'mark':6,'body':11} and
            summary['unresolved_boundary_pairs'] == 12 and summary['budget_confirmed_pairs'] == 4 and
            summary['budget_confirmed_observations'] == 2 and summary['cause_unknown_residual_pairs'] == 97 and
            protect['changed_pairs'] == 0, 'Frozen evidence counts changed')
    all_records = residuals + boundaries + gaps + [counterexample]
    require(len({r['id'] for r in all_records}) == len(all_records), 'Duplicate stable ID')
    return dict(schema_version=1, role='frozen_range_acceptance_inventory',
        policy='Saved-data joins only; overlapping cohorts retain independent denominators; causes require direct evidence.',
        sources=sources, summary=summary, residuals=sorted(residuals,key=lambda r:r['id']),
        unresolved_boundaries=sorted(boundaries,key=lambda r:r['id']), incomplete_actions=gaps,
        counterexamples=[counterexample], model_changed=False, geometry_recomputed=False,
        residuals_repaired=False)


def display_after(original, outcome):
    if outcome['status'] == 'unchanged':
        return [original]
    if outcome['status'] == 'full':
        return []
    require(outcome['status'] == 'partial' and outcome['remaining_fragments'],
            'Partial outcome must contain its saved fragments')
    return outcome['remaining_fragments']


def build_display(data, sources):
    examples, missing = [], []
    selected = [e for e in data['examples']['examples'] if e['label'] == 1]
    require(bool(selected), 'Classification display has no deletion-positive examples')
    require(len({example['id'] for example in selected}) == len(selected),
            'Duplicate classification display deletion-positive unit')
    for example in selected:
        cohort = 'old' if example['group'] in ('B1','B2','B3') else 'new'
        replay, fixture = data[cohort+'_replay'], data[cohort+'_fixture']
        replay_units, _ = index_replay(replay)
        fixture_units = {u['id']:u for u in fixture['units']}
        unit_id = example['id']
        if unit_id not in replay_units or unit_id not in fixture_units:
            missing.append(dict(unit=unit_id, reason='missing_fixture_or_replay_unit'))
            continue
        unit, action = replay_units[unit_id], fixture_units[unit_id]
        pages, objects = {}, []
        unit_missing = []
        for obj in unit['objects']:
            page_id, object_id = obj['page_id'], obj['object_id']
            page = fixture['pages'].get(page_id)
            if page is None or not any(o['id'] == object_id for o in page['objects']):
                unit_missing.append(dict(page_id=page_id, object_id=object_id, reason='missing_fixture_object'))
                continue
            pages[page_id] = dict(width=page['width'], height=page['height'])
            original = replay['original_geometry'][obj['geometry_key']]
            objects.append(dict(id=stable_id('replay_object', unit_id,page_id,object_id),
                unit=unit_id, page_id=page_id, object_id=object_id, geometry_key=obj['geometry_key'],
                before=[original], after=display_after(original,obj['candidate']),
                status=obj['candidate']['status'],
                outcome_source=reference(sources[cohort+'_replay'], unit=unit_id,page_id=page_id,object_id=object_id)))
        if unit_missing:
            missing.append(dict(unit=unit_id, reason='incomplete_fixture_object_join', objects=unit_missing))
            continue
        require(all(f['page_id'] in pages for f in action['fragments']), 'Gesture page not in replay')
        examples.append(dict(id=stable_id('saved_positive_example',unit_id), unit=unit_id,
            group=example['group'], cohort=cohort, pages=pages,
            gesture_fragments=action['fragments'], objects=objects,
            score=example['score'], prediction=example['prediction'], threshold=data['examples']['threshold'],
            score_source=reference(sources['examples'], id=unit_id, role='saved_action_model_score'),
            gesture_source=reference(sources[cohort+'_fixture'], unit=unit_id),
            replay_source=sources[cohort+'_replay'], forced_executor=unit['forced_executor'],
            counts=dict(Counter(o['status'] for o in objects))))
    return dict(schema_version=1, role='real_before_after_centerline_data',
        sources=sources, selected_count=len(selected), exported_count=len(examples), missing=missing,
        policy='Saved candidate executor outcomes; score is a separate saved action-model output; gesture fragments remain separate.',
        examples=examples)


def self_test():
    """Exercise the status contract and exclusive-write helper on synthetic data."""
    import tempfile
    import unittest

    checks = unittest.TestCase()
    original = dict(points=[[0, 0], [2, 2]], length=2.8, bounds=[0, 0, 2, 2])
    checks.assertEqual(display_after(original, dict(status='unchanged', remaining_fragments=[])), [original])
    checks.assertEqual(display_after(original, dict(status='full', remaining_fragments=[])), [])
    fragments = [dict(original), dict(original)]
    checks.assertEqual(display_after(original, dict(status='partial', remaining_fragments=fragments)), fragments)
    with checks.assertRaises(ValueError):
        display_after(original, dict(status='partial', remaining_fragments=[]))
    checks.assertNotEqual(stable_id('p', 'a/b', 'c'), stable_id('p', 'a', 'b/c'))
    with checks.assertRaises(ValueError):
        index_replay(dict(original_geometry={}, units=[dict(id='x', objects=[]), dict(id='x', objects=[])]))
    with tempfile.TemporaryDirectory(dir=Path(__file__).parent) as temporary:
        output = Path(temporary) / 'new.json'
        write_new(output, dict(sentinel=1))
        with checks.assertRaises(FileExistsError):
            write_new(output, dict(sentinel=2))
        checks.assertEqual(read(output), dict(sentinel=1))
    print('7 synthetic checks passed: unchanged/full/partial/empty-partial/stable-ID/duplicate/new-only')


def input_self_test(data, sources):
    """Read-only regression: removing one existing protect label must fail closed."""
    baseline = build_inventory(data, sources)
    labels = data['new_labels']['objects']
    removed_index = next(index for index, label in enumerate(labels)
                         if label['training_label'] == 'protect')
    removed = labels.pop(removed_index)
    try:
        try:
            build_inventory(data, sources)
        except ValueError as error:
            require('Frozen saved label coverage changed' in str(error),
                    'Protect omission failed for an unrelated reason')
            print('protect-label omission rejected:', str(error))
        else:
            raise AssertionError('Missing existing protect label was accepted')
    finally:
        labels.insert(removed_index, removed)
    print(dict(saved_object_observation_pairs=191312, saved_scored_pairs=len(labels),
               protect_pairs=baseline['summary']['current_scored_protect']['scored_pairs'],
               mutation_test='passed', files_written=False))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--root',type=Path,default=ROOT)
    parser.add_argument('--old-fixture',type=Path,default=OLD_FIXTURE)
    parser.add_argument('--output',type=Path)
    parser.add_argument('--self-test',action='store_true')
    parser.add_argument('--input-self-test',action='store_true')
    parser.add_argument('--display-output',type=Path)
    parser.add_argument('--classification-display',type=Path,
                        help='Saved classification examples; defaults to ROOT/actual-model-examples-v1/display-data.json')
    args = parser.parse_args()
    if args.self_test:
        self_test()
        return
    require(args.output is not None or args.input_self_test,
            '--output is required unless a self-test is used')
    outputs = [p for p in (args.output,args.display_output) if p is not None]
    require(len({p.resolve() for p in outputs}) == len(outputs),'Outputs must be distinct new files')
    require(not any(p.exists() for p in outputs),'Output already exists; refusing overwrite')
    sources = {key:str(args.root/value) for key,value in FILES.items()}
    sources['old_fixture'] = str(args.old_fixture)
    if args.classification_display is not None:
        sources['examples'] = str(args.classification_display)
    names = ['old_replay','new_replay','old_residuals','new_labels','gates','rotation','old_fixture','new_fixture']
    if args.display_output:
        names += ['examples']
    data = {key:read(sources[key]) for key in names}
    if args.input_self_test:
        input_self_test(data, sources)
        return
    inventory = build_inventory(data,sources)
    display = build_display(data,sources) if args.display_output else None
    write_new(args.output,inventory)
    if display is not None:
        write_new(args.display_output,display)
    print(inventory['summary'],flush=True)
    if display is not None:
        print(dict(selected=display['selected_count'],exported=display['exported_count'],missing=display['missing']),flush=True)


if __name__ == '__main__':
    main()
