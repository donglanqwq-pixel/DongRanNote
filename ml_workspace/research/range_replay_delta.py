"""Reuse evaluated scope labels for an identical-universe executor comparison.

This reports status changes, not new polygon-length measurements or new truth.
Every original geometry, action association, reference and body identity must
match the saved replay whose labels were already evaluated.
"""
import argparse
from collections import Counter, defaultdict

from ml_workspace.datasets.action_workflow import write_new
from ml_workspace.research.range_scope_metrics import compare_candidates, read


def compare(prior, candidate, metrics, prior_variant='candidate'):
    if prior_variant not in ('baseline', 'candidate'):
        raise ValueError('Choose an existing saved outcome variant')
    if prior_variant == 'baseline':
        prior = dict(prior, units=[dict(unit, objects=[dict(obj, candidate=obj['baseline'])
            for obj in unit['objects']]) for unit in prior['units']])
    # This also rejects missing units/objects, changed associations/references,
    # or a different original rendered centerline.
    paired = compare_candidates(prior, candidate)
    labels = {}
    for row in metrics['objects']:
        key = row['unit'], row['page_id'], row['object_id']
        if key in labels:
            raise ValueError('Duplicate saved scope label')
        labels[key] = row
    counts = defaultdict(Counter)
    changed, consumed = [], set()
    for unit in paired['units']:
        for obj in unit['objects']:
            key = unit['id'], obj['page_id'], obj['object_id']
            label = labels.get(key)
            old, new = obj['baseline'], obj['candidate']
            different = old != new
            if label is None:
                counts[unit['group']]['unscored_body_pairs'] += 1
                counts[unit['group']]['unscored_geometry_changes'] += different
                continue
            consumed.add(key)
            if (label['group'] != unit['group'] or label['previous_truth'] != obj['truth']
                    or label.get('reference', {}) != obj.get('reference', {})
                    or label['outcomes'][prior_variant] != old['status']):
                raise ValueError('Saved labels do not belong to the prior executor result')
            truth = label['training_label'] or 'unresolved'
            counter = counts[unit['group']]
            counter[truth+'_pairs'] += 1
            counter['geometry_changes'] += different
            for name, outcome in [('prior', old), ('candidate', new)]:
                if truth == 'delete_whole':
                    counter[name+':whole_residual_pairs'] += outcome['status'] != 'full'
                elif truth == 'protect':
                    counter[name+':protected_changed_pairs'] += outcome['status'] != 'unchanged'
                elif truth == 'unresolved':
                    counter[name+':boundary_changed_pairs'] += outcome['status'] != 'unchanged'
            if truth == 'delete_whole' and old['status'] == 'full' and new['status'] != 'full':
                counter['whole_target_regressions'] += 1
            if truth == 'protect' and old['status'] == 'unchanged' and new['status'] != 'unchanged':
                counter['new_protected_changes'] += 1
            if truth == 'protect' and old['status'] != 'unchanged' and new['status'] == 'unchanged':
                counter['protected_recovered_pairs'] += 1
            if different:
                changed.append(dict(unit=unit['id'], page_id=obj['page_id'], object_id=obj['object_id'],
                    training_label=label['training_label'], prior=old['status'], candidate=new['status'],
                    label_source=label['label_source']))
    if consumed != set(labels):
        raise ValueError('Some saved scope labels were not consumed')
    return dict(schema_version=1, policy='reuse exact prior scope labels; compare complete rendered outcomes',
        prior_variant=prior_variant, candidate_variant='candidate',
        summary={key: dict(value) for key, value in counts.items()}, changes=changed,
        original_geometry_unchanged=True, reused_label_count=len(consumed),
        new_polygon_length_measurements=False)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ('prior', 'candidate', 'metrics', 'output'):
        parser.add_argument('--'+name, required=True)
    parser.add_argument('--prior-variant', choices=['baseline', 'candidate'], default='candidate')
    args = parser.parse_args()
    result = compare(read(args.prior), read(args.candidate), read(args.metrics), args.prior_variant)
    result['sources'] = dict(prior=args.prior, candidate=args.candidate, metrics=args.metrics)
    write_new(args.output, result)
    print(result['summary'], flush=True)
