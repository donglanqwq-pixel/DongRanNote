"""Apply our locally frozen candidate artifacts to reserved observations.

Only load trusted joblib artifacts generated in this project. This command
cannot fit an estimator or select a threshold.
"""
import argparse
from collections import Counter
import gzip
import json
from pathlib import Path

import joblib
import numpy as np

from ml_workspace.datasets.action_workflow import write_new
from ml_workspace.training.train_action_intent import feature_variants, variant_feature_names


def run(features_path, models_path, output, threshold_mode='budget_0005'):
    if threshold_mode not in ('budget_0005', 'zero_training_oof_fp'):
        raise ValueError('Unknown predeclared threshold mode')
    with gzip.open(features_path, 'rt', encoding='utf-8') as stream:
        data = json.load(stream)
    manifest = json.loads((models_path/'manifest.json').read_text(encoding='utf-8'))
    rows = data['rows']
    if (data['role'] != 'reserved_test_only_no_fitting_or_calibration'
            or any(row['fit_allowed'] or row['group'] in manifest['fitting_groups'] for row in rows)):
        raise ValueError('Reserved prediction source overlaps the fixed fitting corpus')
    matrix = np.array([[np.nan if value is None else value for value in row['values']]
                       for row in rows])
    result = dict(schema_version=1, unit=data['unit'], no_fitting=True,
        no_threshold_selection=True, runtime_promoted=False, threshold_mode=threshold_mode,
        baseline_triggered=dict(Counter(row['group'] for row in rows if row['baseline_standard']['isErase'])),
        total_by_group=dict(Counter(row['group'] for row in rows)), models={})
    for name, info in manifest['models'].items():
        variant = info.get('feature_variant')
        values = (feature_variants(data, [variant])[variant] if variant else
                  matrix[:, :45] if name == 'frozen45' else
                  np.column_stack([matrix[:, :45], matrix[:, :10]]) if name == 'duplicate55_control'
                  else matrix)
        expected = (variant_feature_names(data, variant) if variant else
                    data['feature_names'][:45] if name == 'frozen45' else
                    data['feature_names'][:45]+['duplicate_'+n for n in data['feature_names'][:10]]
                    if name == 'duplicate55_control' else data['feature_names'])
        if expected != info['feature_names']:
            raise ValueError('Reserved feature schema differs from the frozen estimator')
        model_file = (models_path/info['file']).resolve()
        if not model_file.is_relative_to(models_path.resolve()):
            raise ValueError('Model artifact escaped its trusted local directory')
        fitted = joblib.load(model_file)
        scores = fitted.predict_proba(values)[:, 1]
        records = [dict(id=row['id'], group=row['group'], probability=float(score),
            triggered=bool(score > info['thresholds'][threshold_mode] and row['runtime_eligible']))
            for row, score in zip(rows, scores)]
        result['models'][name] = dict(thresholds=info['thresholds'], predictions=records,
            triggered_by_group=dict(Counter(row['group'] for row in records if row['triggered'])))
    write_new(output, result)
    print(json.dumps({key: value for key, value in result.items() if key != 'models'}))
    for name, item in result['models'].items():
        print(name, item['triggered_by_group'])


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ('input', 'models', 'output'):
        parser.add_argument('--'+name, type=Path, required=True)
    parser.add_argument('--threshold-mode', choices=['budget_0005', 'zero_training_oof_fp'], default='budget_0005')
    args = parser.parse_args()
    run(args.input, args.models, args.output, args.threshold_mode)
