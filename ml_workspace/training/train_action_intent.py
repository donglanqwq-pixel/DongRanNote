"""Source-excluded intent comparison with inner-source threshold calibration.

Consumes approved-action joins, keeps every normal row, and never fits p2 or
the three newly supplied test annotations. This does not export runtime models.
"""
import argparse
from collections import Counter
import gzip
import json
from pathlib import Path
import time

import numpy as np
import sklearn
from sklearn.ensemble import ExtraTreesClassifier
from sklearn.impute import SimpleImputer
from sklearn.linear_model import LogisticRegression
from sklearn.pipeline import make_pipeline
from sklearn.preprocessing import StandardScaler

from ml_workspace.datasets.action_workflow import load_ready, write_new
from ml_workspace.datasets.study import load_study
from ml_workspace.research.linear_study import choose_threshold, confusion
from ml_workspace.research.motion_geometry import FEATURE_NAMES as MOTION_NAMES, VERSION as MOTION_VERSION
from ml_workspace.research.body_repeat_geometry import FEATURE_NAMES as REPEAT_NAMES, VERSION as REPEAT_VERSION


def validate_feature_layout(data):
    names = data['feature_names']
    if len(set(names)) != len(names):
        raise ValueError('Duplicate intent feature names')
    if len(names) == 55 and 'motion_version' not in data and 'body_repeat_version' not in data:
        return
    if (len(names) == 55 + len(MOTION_NAMES) and data.get('motion_version') == MOTION_VERSION
            and 'body_repeat_version' not in data and tuple(names[55:]) == MOTION_NAMES):
        return
    if (len(names) == 55 + len(REPEAT_NAMES) and data.get('body_repeat_version') == REPEAT_VERSION
            and 'motion_version' not in data and tuple(names[55:]) == REPEAT_NAMES):
        return
    raise ValueError('Expected the frozen 55-column base or one declared six-column extension')


def feature_variants(data, selected=None):
    validate_feature_layout(data)
    values = np.array([[np.nan if value is None else value for value in row['values']]
                       for row in data['rows']], float)
    if values.ndim != 2 or values.shape[1] != len(data['feature_names']) or np.isinf(values).any():
        raise ValueError('Feature matrix shape or finite-value contract changed')
    variants = {
        'frozen45': values[:, :45],
        'duplicate55_control': np.column_stack([values[:, :45], values[:, :10]]),
        'corrected_grid55': values[:, :55],
    }
    if data.get('motion_version') == MOTION_VERSION:
        variants['motion61'] = values
        variants['duplicate61_control'] = np.column_stack([values[:, :55], values[:, :len(MOTION_NAMES)]])
    if data.get('body_repeat_version') == REPEAT_VERSION:
        variants['body_repeat61'] = values
        variants['duplicate61_control'] = np.column_stack([values[:, :55], values[:, :len(REPEAT_NAMES)]])
        # The core five values and covariance ratio can share the existing
        # 96-point core pass. This comparison avoids a runtime raster footprint
        # or all nine expensive historical contact descriptors.
        variants['runtime_core6'] = values[:, :6]
        variants['duplicate_runtime12_control'] = np.column_stack([values[:, :6], values[:, :6]])
        variants['body_repeat_runtime12'] = np.column_stack([values[:, :6], values[:, 55:]])
    if selected is None:
        return variants
    if not selected or len(set(selected)) != len(selected) or set(selected) - set(variants):
        raise ValueError('Choose distinct available feature variants')
    return {name: variants[name] for name in selected}


def variant_feature_names(data, variant):
    """Names in the estimator's actual column order, including controls."""
    validate_feature_layout(data)
    names = data['feature_names']
    recipes = {
        'frozen45': names[:45],
        'duplicate55_control': names[:45]+['duplicate_'+n for n in names[:10]],
        'corrected_grid55': names[:55],
    }
    if data.get('motion_version') == MOTION_VERSION:
        recipes['motion61'] = names
        recipes['duplicate61_control'] = names[:55]+['duplicate_'+n for n in names[:6]]
    if data.get('body_repeat_version') == REPEAT_VERSION:
        recipes.update(body_repeat61=names,
            duplicate61_control=names[:55]+['duplicate_'+n for n in names[:6]],
            runtime_core6=names[:6],
            duplicate_runtime12_control=names[:6]+['duplicate_'+n for n in names[:6]],
            body_repeat_runtime12=names[:6]+names[55:])
    if variant not in recipes:
        raise ValueError('Unknown feature recipe for this input')
    return list(recipes[variant])


def training_indices(rows, held_groups):
    for row in rows:
        if row['population'] == 'diagnostic_p2' and row['fit_allowed']:
            raise ValueError('Diagnostic annotations cannot fit or calibrate')
        if row.get('reserved_test_group') and row['fit_allowed']:
            raise ValueError('Reserved test body cannot fit or calibrate')
    return np.array([i for i, row in enumerate(rows)
        if row['fit_allowed'] and row['population'] in ('primary_p1', 'normal')
        and row['group'] not in held_groups], dtype=int)


def validate(data):
    if data['schema_version'] != 1 or data['primary'] != 'p1':
        raise ValueError('Unsupported intent-study input')
    rows, names = data['rows'], data['feature_names']
    validate_feature_layout(data)
    if len({row['id'] for row in rows}) != len(rows):
        raise ValueError('Duplicate experiment observation')
    approved = load_ready(data['approved_dataset'])
    units = {unit['id']: unit for unit in approved['units']}
    study = load_study(data['source']['manifest'])
    with Path(data['source']['test_manifest']).open(encoding='utf-8') as stream:
        reserved = {row['book_group'] for row in json.load(stream)['records']}
    if reserved != set(data['protocol']['reserved_test_groups']):
        raise ValueError('Reserved whole-book test groups changed')
    sources = {row['row_id']: row for row in study.rows}
    primary = {row['id']: row for row in rows if row['population'] == 'primary_p1'}
    if primary.keys() != units.keys():
        raise ValueError('The full approved action denominator must be retained')
    for row in rows:
        src = sources[row['source_row']]
        if row['group'] != src['book_group'] or row['label'] != src['label']:
            raise ValueError('Observation source group or label changed')
        if row['reserved_test_group'] != (row['group'] in reserved):
            raise ValueError('Whole-body test assignment changed')
        if len(row['values']) != len(names):
            raise ValueError('Feature vector shape differs')
        if row['population'] == 'primary_p1':
            unit = units[row['id']]
            continuous = len(unit['fragments']) == 1 and not any(
                j['state'] == 'unobserved_gap' for j in unit['joins'])
            if (src['annotation_author_id'] != 'p1' or src['evaluation_role'] != 'strict_standard'
                    or row['source_row'] != unit['source_rows'][0]
                    or row['observed_continuous'] != continuous or row['fit_allowed'] != continuous):
                raise ValueError('Primary action approval or fitting eligibility changed')
        elif row['population'] == 'diagnostic_p2':
            if (src['annotation_author_id'] != 'p2' or row['fit_allowed']
                    or row['id'] != row['source_row']):
                raise ValueError('p2 is diagnostic only')
        elif row['population'] != 'normal' or row['label'] != 0:
            raise ValueError('Unexpected fitting population')
        elif (row['id'] != row['source_row'] or not row['observed_continuous']
              or row['fit_allowed'] != (row['group'] not in reserved)):
            raise ValueError('Every normal row must retain its source and complete split assignment')
    if {r['source_row'] for r in rows if r['population'] == 'normal'} != {
            key for key, src in sources.items() if src['label'] == 0}:
        raise ValueError('Normal-writing denominator is incomplete')
    training_indices(rows, set())


def factory(name):
    imputer = SimpleImputer(strategy='median', keep_empty_features=True)
    if name == 'ExtraTrees':
        return make_pipeline(imputer, ExtraTreesClassifier(n_estimators=450,
            min_samples_leaf=2, max_features=.8, class_weight='balanced',
            random_state=20261120, n_jobs=2))
    if name == 'Logistic':
        return make_pipeline(imputer, StandardScaler(), LogisticRegression(
            C=.3, class_weight='balanced', max_iter=3000, random_state=20261120))
    raise ValueError('Unknown fixed comparison estimator')


def fit_model(name, matrix, labels, indices):
    if set(labels[indices]) != {0, 1}:
        raise ValueError('A source-excluded training split needs both classes')
    model = factory(name)
    model.fit(matrix[indices], labels[indices])
    return model


def summarize(rows, predictions):
    observed = np.array([row['observed_continuous'] for row in rows])
    labels = np.array([row['label'] for row in rows])
    eligible = np.array([row['runtime_eligible'] for row in rows])
    result = dict(unresolved_primary=sum(row['population']=='primary_p1' and not ok
                                        for row, ok in zip(rows, observed)))
    for mode in ('budget_0005', 'zero_training_oof_fp'):
        probability = np.array([p['probability'] if p['probability'] is not None else 0.
                                for p in predictions])
        threshold = np.array([p['thresholds'][mode] for p in predictions])
        raw = probability > threshold
        result[mode] = {}
        for population in ('primary_p1', 'normal', 'diagnostic_p2', 'normal_development', 'normal_reserved'):
            if population.startswith('normal_'):
                reserved = population == 'normal_reserved'
                mask = observed & np.array([row['population']=='normal' and
                    row['reserved_test_group']==reserved for row in rows])
            else:
                mask = observed & np.array([row['population'] == population for row in rows])
            result[mode][population] = dict(raw=confusion(labels[mask], raw[mask]),
                with_original_input_gate=confusion(labels[mask], (raw & eligible)[mask]))
    return result


def run(data, output, *, selected_variants=None):
    validate(data)
    variants = feature_variants(data, selected_variants)
    output = Path(output)
    if output.exists():
        raise FileExistsError(output)
    output.mkdir(parents=True)
    write_new(output/'input.json.gz', data)
    rows = data['rows']
    labels = np.array([row['label'] for row in rows], int)
    groups = sorted({row['group'] for row in rows if row['fit_allowed']})
    reserved = set(data['protocol']['reserved_test_groups'])
    if set(groups) & reserved:
        raise ValueError('Development and reserved whole books overlap')
    result = dict(schema_version=1, sklearn_version=sklearn.__version__, numpy_version=np.__version__,
        protocol=dict(outer_split='development book_group only', primary='p1', p2='diagnostic_only',
            fitting_groups=groups, reserved_whole_book_groups=sorted(reserved),
            new_test_annotations='not loaded', preprocessing='each model training split only',
            feature_names=data['feature_names'], motion_version=data.get('motion_version'),
            body_repeat_version=data.get('body_repeat_version'),
            selected_variants=list(variants),
            calibration='inner source-excluded normal probabilities; same estimator as outer fit',
            decision='strict probability > threshold', fixed_fpr_budget=.0005,
            acceptance='offline classification only; no actual deletion or independent holdout claim'),
        input_counts=data['counts'], variants={})
    for variant, matrix in variants.items():
        result['variants'][variant] = {}
        for estimator in ('ExtraTrees', 'Logistic'):
            predictions = [None]*len(rows)
            folds = []
            for outer in groups:
                started = time.monotonic()
                train = training_indices(rows, {outer})
                test = np.array([i for i, row in enumerate(rows) if row['group'] == outer])
                calibration_scores, calibration_ids, inner_counts = [], [], {}
                for inner in groups:
                    if inner == outer:
                        continue
                    inner_train = training_indices(rows, {outer, inner})
                    inner_test = np.array([i for i in train if rows[i]['group'] == inner
                                           and labels[i] == 0], dtype=int)
                    fitted = fit_model(estimator, matrix, labels, inner_train)
                    scores = fitted.predict_proba(matrix[inner_test])[:, 1]
                    calibration_scores.extend(scores.tolist())
                    calibration_ids.extend(rows[i]['id'] for i in inner_test)
                    inner_counts[inner] = len(inner_test)
                thresholds = dict(budget_0005=choose_threshold(calibration_scores, .0005),
                                  zero_training_oof_fp=choose_threshold(calibration_scores, 0))
                fitted = fit_model(estimator, matrix, labels, train)
                probabilities = fitted.predict_proba(matrix[test])[:, 1]
                for index, score in zip(test, probabilities):
                    predictions[index] = dict(id=rows[index]['id'], group=outer,
                        probability=float(score) if rows[index]['observed_continuous'] else None,
                        thresholds=thresholds)
                fold = dict(held_out=outer, train_ids=[rows[i]['id'] for i in train],
                    train_population_counts=dict(Counter(rows[i]['population'] for i in train)),
                    calibration_ids=calibration_ids, calibration_count=len(calibration_scores),
                    inner_source_counts=inner_counts, thresholds=thresholds,
                    elapsed_seconds=time.monotonic()-started)
                write_new(output/f'{variant}-{estimator}-{outer}.json.gz',
                    dict(fold=fold, predictions=[predictions[i] for i in test]))
                folds.append(fold)
                print(f'{variant} {estimator} held-out {outer}: '
                      f'{fold["elapsed_seconds"]:.1f}s, thresholds {thresholds}', flush=True)
            # One fixed all-development model evaluates reserved bodies. Its
            # thresholds use development OOF normals, never a reserved score.
            all_train = training_indices(rows, set())
            calibration = [predictions[i]['probability'] for i in all_train if labels[i] == 0]
            thresholds = dict(budget_0005=choose_threshold(calibration, .0005),
                              zero_training_oof_fp=choose_threshold(calibration, 0))
            reserved_indices = np.array([i for i, row in enumerate(rows) if row['group'] in reserved])
            final_model = fit_model(estimator, matrix, labels, all_train)
            scores = final_model.predict_proba(matrix[reserved_indices])[:, 1]
            for index, score in zip(reserved_indices, scores):
                predictions[index] = dict(id=rows[index]['id'], group=rows[index]['group'],
                    probability=float(score), thresholds=thresholds,
                    route='fixed_development_model_reserved_test')
            write_new(output/f'{variant}-{estimator}-fixed-development.json.gz', dict(
                train_ids=[rows[i]['id'] for i in all_train],
                calibration_ids=[rows[i]['id'] for i in all_train if labels[i] == 0],
                thresholds=thresholds, reserved_ids=[rows[i]['id'] for i in reserved_indices]))
            if any(row is None for row in predictions):
                raise ValueError('An observation received no outer-source prediction')
            summary = summarize(rows, predictions)
            result['variants'][variant][estimator] = dict(summary=summary, folds=folds)
            write_new(output/f'{variant}-{estimator}-predictions.json.gz', predictions)
            print(json.dumps(dict(variant=variant, estimator=estimator, summary=summary)), flush=True)
    write_new(output/'result.json.gz', result)
    print('Completed fixed comparison; runtime model unchanged.', flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--input', required=True, type=Path)
    parser.add_argument('--output', required=True, type=Path)
    parser.add_argument('--variants', nargs='+', help='Run only these predeclared variants; preserve valid prior comparisons')
    args = parser.parse_args()
    with gzip.open(args.input, 'rt', encoding='utf-8') as stream:
        data = json.load(stream)
    run(data, args.output, selected_variants=args.variants)


if __name__ == '__main__':
    main()
