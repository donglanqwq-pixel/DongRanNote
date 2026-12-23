"""Calibrate one score against editable normal prefixes, never outer-book rows.

All normal labels and the full denominator stay intact. Model training is
unchanged. Only the threshold objective changes from raw false triggers to
actual editing risk under the fixed executor. Nonediting triggers remain in
the classification report; aborted effects are conservatively considered risk.
"""
import argparse
from copy import deepcopy
from pathlib import Path

import numpy as np

from ml_workspace.datasets.action_workflow import write_new
from ml_workspace.research.range_scope_metrics import read
from ml_workspace.training.six_book_intent import fit_candidate, fold_indices, validate


MODE = 'zero_editable_training_oof_fp'
MARGIN_MODE = 'editable_max_margin_v1'


def margin_threshold(risky_scores, positive_scores):
    floor = max(risky_scores) if risky_scores else 1.
    above = [p for p in positive_scores if p > floor]
    if not above:
        return floor, 1.
    nearest = min(above)
    middle = floor + (nearest-floor)/2
    return floor, min(middle, float(np.nextafter(nearest, floor)))


def effect_index(data, effect):
    if (effect['role'] != 'fixed_executor_normal_prefix_effect_not_model_predictions'
            or effect['prefix_policy'] != 'before current stroke only'):
        raise ValueError('Expected fixed executor effects on real source prefixes')
    normal = {r['id']: r for r in data['rows'] if r['population'] == 'normal'}
    indexed = {r['id']: r for r in effect['rows']}
    if len(indexed) != len(effect['rows']) or indexed.keys() != normal.keys():
        raise ValueError('Normal effect input must retain the complete source denominator')
    for name, row in indexed.items():
        if row['eligible'] != normal[name]['runtime_eligible']:
            raise ValueError('Normal effect eligibility differs from the feature source')
        if not row['eligible'] and (row['would_edit'] or row['aborted']):
            raise ValueError('Ineligible normal row cannot edit')
    return indexed


def run(study, effect_path, output):
    data, baseline = read(study/'input.json.gz'), read(study/'result.json')
    validate(data)
    rows = data['rows']
    effects = effect_index(data, read(effect_path))
    risky = {name for name, r in effects.items() if r['would_edit'] or r['aborted']}
    predictions = read(study/'oof-predictions.json.gz')
    if [r['id'] for r in rows] != [r['id'] for r in predictions]:
        raise ValueError('Saved outer predictions changed identity')
    if output.exists():
        raise FileExistsError('Use a fresh effect-calibration directory')
    output.mkdir(parents=True)
    matrix = np.array([[np.nan if v is None else v for v in r['values']] for r in rows], float)
    labels = np.array([r['label'] for r in rows], int)
    groups = data['policy']['standard_training_groups']
    estimator = baseline.get('estimator', 'ExtraTrees')
    hard = baseline.get('training_recipe', 'baseline') != 'baseline'
    fitted_pairs = {}
    new_predictions = deepcopy(predictions)
    for outer in groups:
        _, inner_folds = fold_indices(rows, groups, outer)
        calibration, positive_calibration = [], []
        for inner, train, normal in inner_folds:
            pair = tuple(sorted((outer, inner)))
            if pair not in fitted_pairs:
                fitted_pairs[pair], _ = fit_candidate(matrix, labels, train, hard, estimator)
            scores = fitted_pairs[pair].predict_proba(matrix[normal])[:, 1]
            calibration += [dict(id=rows[i]['id'], probability=float(p),
                                 editable=rows[i]['id'] in risky)
                            for i, p in zip(normal, scores)]
            positive = np.array([i for i,r in enumerate(rows)
                                 if r['fit_allowed'] and r['group']==inner and r['label']==1], int)
            scores = fitted_pairs[pair].predict_proba(matrix[positive])[:,1]
            positive_calibration += [dict(id=rows[i]['id'],probability=float(p))
                                     for i,p in zip(positive,scores)]
        risks = [r['probability'] for r in calibration if r['editable']]
        threshold, margin = margin_threshold(risks,[r['probability'] for r in positive_calibration])
        for row, prediction in zip(rows, new_predictions):
            if row['group'] == outer:
                prediction['thresholds'][MODE] = threshold
                prediction['thresholds'][MARGIN_MODE] = margin
        fold = dict(held_out=outer, threshold=threshold, total_normal=len(calibration),
                    margin_threshold=margin, editable_normal=len(risks), calibration=calibration,
                    positive_calibration=positive_calibration,
                    positive_at_or_below_floor=sum(p['probability']<=threshold for p in positive_calibration))
        write_new(output/f'held-{outer}.json.gz', fold)
        print(f'Effect calibration {outer}: {len(risks)}/{len(calibration)}, threshold {threshold}', flush=True)
    summaries = {}
    for population in ('primary_p1', 'standard_p1_observation', 'normal', 'diagnostic_p2'):
        selected = [(r, p) for r,p in zip(rows, new_predictions)
                    if r['population'] == population and r['observed_continuous']]
        triggers = [r['id'] for r,p in selected
                    if r['runtime_eligible'] and p['probability'] > p['thresholds'][MODE]]
        summaries[population] = dict(total=len(selected), triggered=len(triggers), trigger_ids=triggers)
    actual = [name for name in summaries['normal']['trigger_ids'] if effects[name]['would_edit']]
    aborted = [name for name in summaries['normal']['trigger_ids'] if effects[name]['aborted']]
    # The final threshold uses outer OOF normal scores, never fitted-model
    # scores or p2 observations. This does not create a second runtime gate.
    final_scores = [p['probability'] for r,p in zip(rows,predictions)
                    if r['population']=='normal' and r['id'] in risky]
    final_positive = [p['probability'] for r,p in zip(rows,predictions)
                      if r['fit_allowed'] and r['label']==1]
    final_floor, final_margin = margin_threshold(final_scores,final_positive)
    margin_summaries = {}
    for population in summaries:
        selected=[(r,p) for r,p in zip(rows,new_predictions)
                  if r['population']==population and r['observed_continuous']]
        triggers=[r['id'] for r,p in selected if r['runtime_eligible']
                  and p['probability']>p['thresholds'][MARGIN_MODE]]
        margin_summaries[population]=dict(total=len(selected),triggered=len(triggers),trigger_ids=triggers)
    result = dict(schema_version=1, role='effect_calibrated_source_excluded_comparison',
        source_study=str(study.resolve()), fixed_executor_effect=str(effect_path.resolve()),
        mode=MODE, summaries=summaries, normal_actual_edits=len(actual),
        normal_false_edit_ids=actual, normal_aborts=len(aborted),
        final_threshold=max(final_scores) if final_scores else 1.,
        full_normal_denominator=len(effects), editable_normal=len(risky),
        margin_mode=MARGIN_MODE, margin_summaries=margin_summaries,
        final_margin_threshold=final_margin, final_sensitive_threshold=final_floor,
        margin_normal_actual_edits=sum(effects[n]['would_edit']
                                      for n in margin_summaries['normal']['trigger_ids']),
        runtime_modified=False, independent_final_acceptance=False)
    write_new(output/'predictions.json.gz', new_predictions)
    write_new(output/'result.json', result)
    print({k:(v['triggered'],v['total']) for k,v in summaries.items()},
          'actual normal edits',len(actual),flush=True)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ('study', 'effect', 'output'):
        parser.add_argument('--'+name, type=Path, required=True)
    args = parser.parse_args()
    run(args.study, args.effect, args.output)
