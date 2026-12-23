"""Check held-out executor output against the approved baseline's full geometry."""
import argparse
from collections import Counter
import json
from pathlib import Path

from ml_workspace.datasets.action_workflow import load_ready, write_new
from ml_workspace.research.range_scope_metrics import compare_candidates, read


def compare(approved, baseline, replay, metrics):
    actions = {u['id']: u for u in approved['units']}
    comparison = compare_candidates(baseline, replay)
    if actions.keys() != {u['id'] for u in comparison['units']}:
        raise ValueError('Replay does not cover the approved actions')
    original_units = {u['id']: u for u in baseline['units']}
    labels = {(o['unit'], o['page_id'], o['object_id']): o for o in metrics['objects']}
    totals, changes = Counter(), []
    for current, result in zip(comparison['units'], replay['units'], strict=True):
        unit = current['id']
        if (unit != result['id'] or current['group'] != actions[unit]['group']
                or result['gate_standard'] != original_units[unit]['gate_standard']
                or result['baseline_aborts'] or result['candidate_aborts']):
            raise ValueError(f'Action identity, gate or execution failed: {unit}')
        for obj, actual in zip(current['objects'], result['objects'], strict=True):
            if obj['baseline'] != actual['baseline']:
                raise ValueError(f'Stock runtime no longer matches frozen baseline: {unit}')
            label = labels.pop((unit, obj['page_id'], obj['object_id']))
            before, after = obj['baseline']['status'], obj['candidate']['status']
            if before != label['outcomes']['candidate']:
                raise ValueError(f'Scored baseline differs from replay: {unit}')
            truth = label['training_label']
            if truth == 'delete_whole':
                totals['targets'] += 1
                totals['stock_full'] += before == 'full'
                totals['candidate_full'] += after == 'full'
            if truth == 'protect':
                totals['protected'] += 1
            if obj['baseline'] != obj['candidate']:
                changes.append(dict(unit=unit, group=current['group'],
                    page_id=obj['page_id'], object_id=obj['object_id'], label=truth,
                    before=before, after=after, gate=current['gate_standard']))
    if labels:
        raise ValueError('Baseline metrics contain unmatched object observations')
    return dict(actions=len(actions), totals=dict(totals), changes=changes)


def main():
    p = argparse.ArgumentParser(description=__doc__)
    for name in ('dataset', 'baseline', 'replay', 'metrics', 'output'):
        p.add_argument('--' + name, type=Path, required=True)
    a = p.parse_args()
    report = compare(load_ready(a.dataset), read(a.baseline), read(a.replay), read(a.metrics))
    write_new(a.output, report)
    print(json.dumps(dict(actions=report['actions'], **report['totals'],
        changed=len(report['changes']), changed_labels=Counter(c['label'] for c in report['changes']))))


if __name__ == '__main__':
    main()
