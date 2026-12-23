"""Freeze a locally evaluated recipe without consulting reserved annotations."""
import argparse
import gzip
import json
from pathlib import Path

import joblib
import numpy as np

from ml_workspace.datasets.action_workflow import write_new
from ml_workspace.research.linear_study import choose_threshold
from ml_workspace.training.train_action_intent import (
    feature_variants, fit_model, training_indices, validate, variant_feature_names,
)


def read(path):
    with gzip.open(path, 'rt', encoding='utf-8') as stream:
        return json.load(stream)


def freeze(input_path, study_path, output, variant, estimator):
    data = read(input_path)
    validate(data)
    if read(study_path/'input.json.gz') != data:
        raise ValueError('Feature values changed after the evaluated study')
    matrix = feature_variants(data, [variant])[variant]
    rows = data['rows']
    predictions = read(study_path/f'{variant}-{estimator}-predictions.json.gz')
    saved = read(study_path/f'{variant}-{estimator}-fixed-development.json.gz')
    if [r['id'] for r in rows] != [r['id'] for r in predictions]:
        raise ValueError('Saved predictions differ from the source observations')
    train = training_indices(rows, set())
    calibration = [i for i in train if rows[i]['label'] == 0]
    if ([rows[i]['id'] for i in train] != saved['train_ids']
            or [rows[i]['id'] for i in calibration] != saved['calibration_ids']):
        raise ValueError('Training or calibration source identity changed')
    thresholds = {mode: choose_threshold([predictions[i]['probability'] for i in calibration], budget)
                  for mode, budget in [('budget_0005', .0005), ('zero_training_oof_fp', 0)]}
    if thresholds != saved['thresholds']:
        raise ValueError('Saved thresholds differ from development-only calibration')
    labels = np.array([r['label'] for r in rows], int)
    fitted = fit_model(estimator, matrix, labels, train)
    reserved = [i for i, row in enumerate(rows) if row['reserved_test_group']]
    if [rows[i]['id'] for i in reserved] != saved['reserved_ids']:
        raise ValueError('Reserved-body identities changed')
    scores = fitted.predict_proba(matrix[reserved])[:, 1]
    difference = float(np.max(np.abs(scores - [predictions[i]['probability'] for i in reserved])))
    if difference > 1e-12:
        raise ValueError('Frozen estimator does not reproduce the evaluated candidate')
    if output.exists():
        raise FileExistsError(output)
    output.mkdir(parents=True)
    name = variant+'-'+estimator
    model_file = output/(name+'.joblib')
    joblib.dump(fitted, model_file)
    manifest = dict(schema_version=1, role='offline_candidate_not_promoted',
        fitting_groups=sorted({rows[i]['group'] for i in train}),
        source_features=str(input_path.resolve()), source_study=str(study_path.resolve()),
        train_ids=saved['train_ids'], calibration_ids=saved['calibration_ids'],
        models={name: dict(file=model_file.name, feature_variant=variant,
            estimator=estimator, feature_names=variant_feature_names(data, variant),
            feature_count=matrix.shape[1], thresholds=thresholds,
            max_reserved_probability_difference=difference)})
    write_new(output/'manifest.json', manifest)
    print(json.dumps(dict(model=name, thresholds=thresholds, reproduced_max_error=difference)), flush=True)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ('input', 'study', 'output'):
        parser.add_argument('--'+name, type=Path, required=True)
    parser.add_argument('--variant', required=True)
    parser.add_argument('--estimator', choices=['ExtraTrees', 'Logistic'], required=True)
    args = parser.parse_args()
    freeze(args.input, args.study, args.output, args.variant, args.estimator)
