"""Offline range-model comparison on approved actions and exact Dart features.

Keeps source books disjoint. Inner training-book negatives select the threshold;
the held-out book never selects parameters or thresholds for that fold.
An optional fixed candidate uses all books after out-of-fold calibration.
Neither path changes Dart runtime assets.
"""
import argparse
from collections import Counter
import json
from pathlib import Path

import numpy as np
import sklearn
from sklearn.ensemble import HistGradientBoostingClassifier

from ml_workspace.datasets.action_workflow import load_ready, write_new
from ml_workspace.research.normalize_actions import read


def scoring_gate(trace):
    """Mirror learnedWholeProposals' region-level inference limits."""
    ends = [event for event in trace if event['stage'] == 'row_end']
    if len(ends) != 1 or any(ends[0].get(key) is True for key in
            ('row_failed', 'row_budget', 'split_budget', 'glyph_budget')):
        return False
    before = [event for event in trace if event['stage'] == 'before_rows']
    return (len(before) == 1 and len(before[0]['entries']) <= 256
            and sum(len(event['members']) for event in trace
                    if event['stage'] == 'row') <= 256)


def feature_rows(dataset, trace, metrics):
    units = {u['id']: u for u in dataset['units']}
    expected = {u['id'] for u in units.values() if len(u['fragments']) == 1}
    if len(trace) != len(expected) or {u['action'] for u in trace} != expected:
        raise ValueError('Feature trace must cover all single-fragment actions exactly once')
    labels = {(r['unit'], r['page_id'], r['object_id']): r for r in metrics['objects']}
    rows, excluded = [], Counter()
    for unit in trace:
        source = units[unit['action']]
        if unit['rows'] != source['source_rows'] or unit['page'] != source['fragments'][0]['page_id']:
            raise ValueError('Feature trace source identity changed')
        if unit['aborted']:
            raise ValueError('Aborted feature trace is not a training example')
        actual_unchanged = set(unit['remaining_original_ids'])
        expected_unchanged = {r['object_id'] for r in metrics['objects']
            if r['unit'] == unit['action'] and r['page_id'] == unit['page']
            and r['outcomes']['candidate'] == 'unchanged'}
        if actual_unchanged != expected_unchanged:
            raise ValueError('Instrumented execution changed the accepted result')
        allowed = scoring_gate(unit['trace'])
        for event in unit['trace']:
            if event['stage'] != 'before_rows':
                continue
            for entry in event['entries']:
                features = entry.get('model_features')
                if features is None:
                    excluded['feature_unavailable'] += 1
                    continue
                label = labels[unit['action'], unit['page'], entry['id']]
                if label['training_label'] not in ('delete_whole', 'protect', 'delete_inside_only'):
                    excluded['unresolved_or_ignored_label'] += 1
                    continue
                rows.append(dict(action=unit['action'], group=source['group'],
                    page=unit['page'], object_id=entry['id'], features=features,
                    label=label['training_label'], current=label['outcomes']['candidate'],
                    runtime_eligible=allowed and entry['runtime_member_features'],
                    current_score=entry['model_score']))
    return rows, dict(excluded)


def export_model(model, threshold):
    return dict(
        base=float(model._baseline_prediction.item()),
        threshold=float(threshold),
        trees=[[
            [int(node['feature_idx']), float(node['num_threshold']),
             int(node['left']), int(node['right']), bool(node['is_leaf']),
             float(node['value']), bool(node['missing_go_to_left'])]
            for node in stage[0].nodes
        ] for stage in model._predictors],
    )


def compare(dataset, rows, fold_models=None, fixed_model=None):
    x = np.asarray([r['features'] for r in rows], float)
    if not np.isfinite(x).all():
        raise ValueError('Runtime training vectors must be finite')
    y = np.array([r['label'] == 'delete_whole' for r in rows])
    group = np.array([r['group'] for r in rows])
    eligible = np.array([r['runtime_eligible'] for r in rows])
    prior_full = np.array([r['current'] == 'full' for r in rows])
    weights = np.where(y, 1.0, 25.0)

    def fit(mask):
        if len(set(y[mask])) != 2:
            raise ValueError('Each training subset needs both target and protection evidence')
        model = HistGradientBoostingClassifier(max_iter=150, max_leaf_nodes=7,
            max_depth=3, min_samples_leaf=20, l2_regularization=10,
            learning_rate=.08, early_stopping=False, random_state=0)
        model.fit(x[mask], y[mask], sample_weight=weights[mask])
        return model

    folds, predictions = [], []
    calibration = []
    groups = sorted(set(group))
    for split in dataset['adjustment']['folds']:
        held = split['held_out']
        train_actions = set(split['train_actions'])
        train = np.array([r['action'] in train_actions for r in rows])
        test = ~train
        if not np.array_equal(test, group == held):
            raise ValueError('Training split differs from the approved source-book split')
        negative_scores = []
        for inner in groups:
            if inner == held:
                continue
            sub, valid = train & (group != inner), train & (group == inner)
            probabilities = fit(sub).predict_proba(x[valid])[:, 1]
            negative_scores.extend(probabilities[~y[valid]].tolist())
        threshold = max(.98, max(negative_scores, default=0) + 1e-6)
        model = fit(train)
        probabilities = model.predict_proba(x)[:, 1]
        if fold_models is not None:
            fold_models[held] = export_model(model, threshold)
        if fixed_model is not None:
            held_negatives = probabilities[test & ~y]
            calibration.append(dict(
                held_out=held,
                negatives=len(held_negatives),
                max_score=float(held_negatives.max(initial=0)),
            ))
        selected = (probabilities >= threshold) & eligible & test
        added = selected & ~prior_full
        lost = (~selected) & eligible & test & prior_full
        folds.append(dict(held_out=held, threshold=threshold,
            training_rows=int(train.sum()), testing_rows=int(test.sum()),
            calibration_negatives=len(negative_scores),
            added_whole=int((added & y).sum()), wrong_whole=int((added & ~y).sum()),
            previously_full_not_selected=int(lost.sum())))
        for i in np.flatnonzero(test & eligible):
            predictions.append(dict(**{k: rows[i][k] for k in
                ('action','group','page','object_id','label','current','current_score')},
                score=float(probabilities[i]), threshold=threshold, selected=bool(selected[i])))
    report = dict(status='offline_comparison_only', model='same 150-tree shallow HGB recipe',
                  feature_count=x.shape[1], folds=folds, predictions=predictions)
    if fixed_model is not None:
        threshold = max(.98, max(c['max_score'] for c in calibration) + 1e-6)
        fixed_model.update(export_model(fit(np.ones(len(rows), dtype=bool)), threshold))
        report['fixed_candidate'] = dict(threshold=threshold, calibration=calibration)
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ('dataset', 'trace', 'metrics', 'output'):
        parser.add_argument('--'+name, required=True, type=Path)
    parser.add_argument('--fold-models', type=Path,
                        help='Write isolated holdout models for executor replay only')
    parser.add_argument('--fixed-model', type=Path,
                        help='Write a fixed candidate calibrated with out-of-fold negatives')
    args = parser.parse_args()
    dataset = load_ready(args.dataset)
    rows, excluded = feature_rows(dataset, read(args.trace), read(args.metrics))
    fold_models = {} if args.fold_models else None
    fixed_model = {} if args.fixed_model else None
    report = compare(dataset, rows, fold_models, fixed_model)
    report.update(rows=len(rows), excluded=excluded, sources={
        name: str(getattr(args, name)) for name in ('dataset','trace','metrics')})
    report['libraries'] = dict(numpy=np.__version__, scikit_learn=sklearn.__version__)
    write_new(args.output, report)
    if args.fold_models:
        write_new(args.fold_models, fold_models)
    if args.fixed_model:
        write_new(args.fixed_model, fixed_model)
    print(json.dumps({k:v for k,v in report.items() if k != 'predictions'}, indent=2))


if __name__ == '__main__':
    main()
