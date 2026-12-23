"""Join current intent and range evidence without inventing missing gestures."""
import argparse
from collections import defaultdict
import json
from pathlib import Path

from ml_workspace.datasets.action_workflow import load_ready, write_new
from ml_workspace.research.range_scope_metrics import (
    CIRCLE_ERROR_POLICY, read, score_object_errors,
)


def summarize(approved, intent, metrics):
    units = {u['id']: u for u in approved['units']}
    gates = {}
    for row in intent['actions']:
        if row['action'] in gates:
            raise ValueError('Duplicate intent action')
        gates[row['action']] = row
    if gates.keys() != units.keys():
        raise ValueError('Intent action coverage does not match approved input')

    objects = defaultdict(dict)
    for row in metrics['objects']:
        key = (row['page_id'], row['object_id'])
        if key in objects[row['unit']]:
            raise ValueError('Duplicate scored object observation')
        objects[row['unit']][key] = row
    if objects.keys() != units.keys():
        raise ValueError('Range action coverage does not match approved input')

    cohorts = defaultdict(list)
    for ident, unit in units.items():
        gate = gates[ident]
        fragments = unit['fragments']
        complete = len(fragments) == 1 and not any(
            j['state'] == 'unobserved_gap' for j in unit['joins']
        )
        expected = 'complete_observed_path' if complete else 'incomplete_observed_path'
        if gate['status'] != expected:
            raise ValueError(f'Physical gesture evidence mislabeled: {ident}')
        if complete and (gate['source_rows'] != unit['source_rows']
                         or type(gate.get('runtime_is_erase')) is not bool):
            raise ValueError(f'Incomplete runtime gate evidence: {ident}')
        source_pages = {f['page_id'] for f in fragments}
        expected_objects = {
            (pid, o['id']) for pid in source_pages for o in approved['pages'][pid]['objects']
        }
        entries = objects[ident]
        if entries.keys() != expected_objects:
            raise ValueError(f'Body object inventory differs: {ident}')

        def labeled(label):
            return [o for o in entries.values() if o['training_label'] == label]

        def status(row):
            return row['outcomes']['candidate']

        targets = labeled('delete_whole')
        retained = [o for o in targets if status(o) != 'full']
        protect = labeled('protect')
        local = labeled('delete_inside_only')
        result = dict(action=ident, source_rows=unit['source_rows'],
                      runtime_is_erase=gate['runtime_is_erase'] if complete else None,
                      whole_targets=len(targets), whole_full=len(targets)-len(retained),
                      whole_remaining=[o['object_id'] for o in retained],
                      protected=len(protect),
                      protected_changed=sum(status(o) != 'unchanged' for o in protect),
                      partial_only=[dict(object_id=o['object_id'],
                          inside_remaining=o['candidate']['inside'],
                          outside_loss=o['original']['outside']-o['candidate']['outside'])
                          for o in local])
        result['circle_error_score'] = score_object_errors(
            entries.values(), executed=gate['runtime_is_erase'] if complete else True)
        cohorts['continuous' if complete else 'observed_fragments_only'].append(result)

    def counts(rows, continuous):
        executed = [r for r in rows if r['runtime_is_erase']] if continuous else rows
        score_fields = ('inside_misses', 'outside_false_deletions', 'scored_object_pairs',
                        'unresolved_object_pairs', 'ignored_object_pairs')
        score = {field: sum(r['circle_error_score'][field] for r in rows)
                 for field in score_fields}
        score['total_errors'] = (score['inside_misses'] + score['outside_false_deletions']
                                 if score['scored_object_pairs'] else None)
        return dict(
            circle_error_score=score,
            actions=len(rows),
            standard_gate_hits=len(executed) if continuous else None,
            whole_target_actions=sum(r['whole_targets'] > 0 for r in rows),
            whole_target_actions_clean=sum(
                r['whole_targets'] > 0 and not r['whole_remaining'] for r in executed),
            whole_objects=sum(r['whole_targets'] for r in rows),
            whole_objects_full=sum(r['whole_full'] for r in executed),
            protected_objects=sum(r['protected'] for r in rows),
            protected_objects_changed=sum(r['protected_changed'] for r in executed),
            partial_only_objects=sum(len(r['partial_only']) for r in rows),
        )
    return dict(
        evaluation_policy=dict(CIRCLE_ERROR_POLICY),
        continuous=counts(cohorts['continuous'], True),
        observed_fragments_only=counts(cohorts['observed_fragments_only'], False),
        actions=dict(cohorts),
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ('dataset', 'intent', 'metrics', 'output'):
        parser.add_argument('--'+name, required=True, type=Path)
    args = parser.parse_args()
    result = summarize(load_ready(args.dataset), read(args.intent), read(args.metrics))
    write_new(args.output, result)
    print(json.dumps({k:v for k,v in result.items() if k != 'actions'}))


if __name__ == '__main__':
    main()
