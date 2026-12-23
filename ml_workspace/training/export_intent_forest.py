"""Export the trusted local 12-column forest for isolated Dart parity checks."""
import argparse
import json
from pathlib import Path

import joblib
import numpy as np

from ml_workspace.datasets.action_workflow import write_new
from ml_workspace.research.range_scope_metrics import read
from ml_workspace.training.train_action_intent import feature_variants, variant_feature_names


def export(models, features, output, threshold_mode='budget_0005', *, unified_resource=False):
    manifest = json.loads((models/'manifest.json').read_text(encoding='utf-8'))
    if len(manifest['models']) != 1:
        raise ValueError('Select one frozen local candidate')
    name, info = next(iter(manifest['models'].items()))
    if unified_resource and manifest.get('selected_threshold_mode') != threshold_mode:
        raise ValueError('Unified export requires the explicitly selected calibration mode')
    if (info['feature_variant'] != 'body_repeat_runtime12'
            or info['estimator'] not in ('ExtraTrees', 'RandomForest')):
        raise ValueError('Expected a selected twelve-column forest recipe')
    path = (models/info['file']).resolve()
    if not path.is_relative_to(models.resolve()):
        raise ValueError('Model escaped its trusted local directory')
    model = joblib.load(path)
    forest = dict(schema='research_body_repeat_forest_v1', model=name,
        feature_names=info['feature_names'], threshold=info['thresholds'][threshold_mode],
        threshold_mode=threshold_mode,
        imputation=model[0].statistics_.tolist(), input_cast='float32', trees=[])
    for estimator in model[-1].estimators_:
        t = estimator.tree_
        probability = t.value[:, 0, 1]/t.value[:, 0].sum(axis=1)
        forest['trees'].append(dict(feature=t.feature.tolist(), threshold=t.threshold.tolist(),
            left=t.children_left.tolist(), right=t.children_right.tolist(), probability=probability.tolist()))
    if output.exists():
        raise FileExistsError(output)
    output.mkdir(parents=True)
    write_new(output/'forest.json', forest)
    if unified_resource:
        resource = dict(forest, schema='scribble_body_repeat_forest_v1',
            recognizer='unified_intent_v1', sensitivity_thresholds=dict(
                conservative=max(forest['threshold'], info['thresholds']['zero_training_oof_fp']),
                standard=forest['threshold'],
                sensitive=info['thresholds']['zero_editable_training_oof_fp']))
        # Sensitive uses the zero-edit floor; standard can use the training-
        # only gap above it. Neither mode lowers into known normal damage.
        write_new(output/'unified-model.json', resource)
    vectors = []
    for source in features:
        data = read(source)
        if data.get('protocol') == 'six_standard_books_nested_intent_v1':
            if data['feature_names'] != info['feature_names'] or len(data['feature_names']) != 12:
                raise ValueError('Six-book forest feature schema changed')
            matrix = np.array([[np.nan if v is None else v for v in row['values']]
                               for row in data['rows']], float)
        else:
            if variant_feature_names(data, info['feature_variant']) != info['feature_names']:
                raise ValueError('Feature schema changed')
            matrix = feature_variants(data, [info['feature_variant']])[info['feature_variant']]
        probabilities = model.predict_proba(matrix)[:, 1]
        vectors += [dict(id=row['id'], values=[None if np.isnan(v) else float(v) for v in values],
                        expected_probability=float(score))
                    for row, values, score in zip(data['rows'], matrix, probabilities)]
    write_new(output/'parity-vectors.json.gz', dict(role='numerical_parity_not_accuracy',
        features=[str(p.resolve()) for p in features], rows=vectors))
    print(json.dumps(dict(trees=len(forest['trees']), nodes=sum(len(t['feature']) for t in forest['trees']),
        vectors=len(vectors), forest_bytes=(output/'forest.json').stat().st_size)), flush=True)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--models', type=Path, required=True)
    parser.add_argument('--features', type=Path, nargs='+', required=True)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--threshold-mode', default='budget_0005')
    parser.add_argument('--unified-resource', action='store_true')
    args = parser.parse_args()
    export(args.models, args.features, args.output, args.threshold_mode,
           unified_resource=args.unified_resource)
