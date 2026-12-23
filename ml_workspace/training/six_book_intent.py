"""Train one intent decision on six standard books, with nested book exclusion.

Historical three-book features stay immutable. New standard red paths retain
their observation unit; neither physical action identities nor scope truth are
inferred from them. Diagnostic annotations never fit or calibrate a model.
"""
import argparse
from collections import Counter
from copy import deepcopy
import json
from pathlib import Path
import time

import joblib
import numpy as np
import sklearn

from ml_workspace.datasets.action_workflow import write_new
from ml_workspace.research.linear_study import choose_threshold, confusion
from ml_workspace.research.range_scope_metrics import read
from ml_workspace.research.motion_geometry import (
    FEATURE_NAMES as MOTION_NAMES, VERSION as MOTION_VERSION, extract_motion,
)
from ml_workspace.research.body_return_geometry import FEATURE_NAMES as RETURN_NAMES, VERSION as RETURN_VERSION
from ml_workspace.training.train_action_intent import (
    factory, fit_model, validate_feature_layout, variant_feature_names,
)


PROTOCOL = 'six_standard_books_nested_intent_v1'
VARIANT = 'body_repeat_runtime12'
POPULATIONS = ('primary_p1', 'standard_p1_observation', 'normal', 'diagnostic_p2')


def assemble(old, new, policy):
    """Change data eligibility, preserving every saved feature and source ID."""
    for source in (old, new):
        validate_feature_layout(source)
    if old['feature_names'] != new['feature_names']:
        raise ValueError('Both source feature layouts must match')
    groups = policy['standard_training_groups']
    if (policy['protocol'] != PROTOCOL or policy['primary'] != 'p1'
            or len(groups) != 6 or len(set(groups)) != 6
            or policy['diagnostic']['participant'] != 'p2'
            or policy['diagnostic']['fit_allowed']
            or policy['diagnostic']['threshold_selection_allowed']):
        raise ValueError('Expected six standard books and diagnostic-only p2')
    names = variant_feature_names(old, VARIANT)
    rows = []
    for source, additional in ((old, False), (new, True)):
        for saved in source['rows']:
            row = deepcopy(saved)
            if row['group'] not in groups:
                raise ValueError('Observation has an unknown body group')
            if additional:
                if (row['population'] != 'reserved_p1_red_observation'
                        or row['label'] != 1):
                    raise ValueError('Additional source must contain standard red observations')
                row['population'] = 'standard_p1_observation'
                row['observed_continuous'] = True
                row['training_unit'] = 'stored_red_path_not_confirmed_physical_action'
            elif row['population'] not in ('primary_p1', 'normal', 'diagnostic_p2'):
                raise ValueError('Unexpected historical observation population')
            if ((row['population'] == 'normal' and row['label'] != 0)
                    or (row['population'] != 'normal' and row['label'] != 1)):
                raise ValueError('Source intent label contradicts its population')
            if len(row['values']) != len(source['feature_names']):
                raise ValueError('Source vector length changed')
            row['values'] = row['values'][:6] + row['values'][55:]
            row['fit_allowed'] = (row['population'] != 'diagnostic_p2'
                                  and row['observed_continuous'])
            row['reserved_test_group'] = False
            rows.append(row)
    if len({r['id'] for r in rows}) != len(rows):
        raise ValueError('Repeated source identity in the combined corpus')
    if set(groups) != {r['group'] for r in rows if r['fit_allowed']}:
        raise ValueError('Every standard book must be represented in fitting')
    matrix = np.array([[np.nan if v is None else v for v in r['values']]
                       for r in rows], float)
    if matrix.shape != (len(rows), 12) or np.isinf(matrix).any():
        raise ValueError('Expected twelve finite-or-missing feature columns')
    return dict(schema_version=1, protocol=PROTOCOL, policy=deepcopy(policy),
                feature_names=names, rows=rows,
                counts=dict(Counter(r['population'] for r in rows)),
                fit_counts=dict(Counter(r['population'] for r in rows if r['fit_allowed'])),
                unresolved_primary=sum(r['population'] == 'primary_p1'
                                       and not r['observed_continuous'] for r in rows))


def build(old_path, new_path, policy_path, output):
    result = assemble(read(old_path), read(new_path), read(policy_path))
    result['source'] = dict(old=str(old_path.resolve()), new=str(new_path.resolve()),
                            policy=str(policy_path.resolve()))
    write_new(output, result)
    print(json.dumps(dict(counts=result['counts'], fit_counts=result['fit_counts'],
                          unresolved_primary=result['unresolved_primary'])), flush=True)


def add_motion(data, native, *, control=False):
    """One declared shape extension; no labels, thresholds or body queries change."""
    if len(data['feature_names']) != 12:
        raise ValueError('Motion comparison starts from the twelve-column baseline')
    if [r['id'] for r in data['rows']] != [r['id'] for r in native['rows']]:
        raise ValueError('Raw motion observations must preserve source order and identities')
    result = deepcopy(data)
    names = (['duplicate_' + n for n in data['feature_names'][:6]]
             if control else list(MOTION_NAMES))
    result['feature_names'] = data['feature_names'][:6] + names + data['feature_names'][6:]
    result['feature_recipe'] = 'duplicate_motion18_control' if control else 'body_repeat_motion18'
    result['motion_version'] = MOTION_VERSION
    for row, raw in zip(result['rows'], native['rows']):
        if raw['population'] != ('reserved_p1_red_observation'
                                 if row['population'] == 'standard_p1_observation' else row['population']):
            raise ValueError('Raw motion population changed')
        expected = np.array([np.nan if v is None else v for v in raw['expected_values']], float)
        actual = np.array([np.nan if v is None else v for v in row['values']], float)
        if not np.allclose(actual, expected, equal_nan=True, rtol=0, atol=0):
            raise ValueError('Native source is not the saved repeated-body observation')
        motion = None if control or raw['points'] is None else extract_motion(raw['points'])
        values = row['values'][:6] if control else [None if motion is None else motion[n] for n in MOTION_NAMES]
        row['values'] = row['values'][:6] + values + row['values'][6:]
    return result


def validate(data):
    if data['protocol'] != PROTOCOL or data['schema_version'] != 1:
        raise ValueError('Unsupported six-book input')
    source = data['source']
    expected = assemble(read(source['old']), read(source['new']), read(source['policy']))
    if 'native_motion' in source:
        expected = add_motion(expected, read(source['native_motion']),
                              control=data.get('feature_recipe') == 'duplicate_motion18_control')
    if 'body_returns' in source:
        expected = add_returns(expected, read(source['body_returns']))
    actual = {k: v for k, v in data.items() if k != 'source'}
    if actual != expected:
        raise ValueError('Source features, policy, labels or complete denominator changed')


def add_returns(data, returns):
    if len(data['feature_names']) != 12:
        raise ValueError('Return comparison starts from the twelve-column baseline')
    if (returns['version'] != RETURN_VERSION or returns['feature_names'] != list(RETURN_NAMES)
            or [r['id'] for r in returns['rows']] != [r['id'] for r in data['rows']]):
        raise ValueError('Return descriptors must preserve version and all observation identities')
    result = deepcopy(data)
    result['feature_names'] += list(RETURN_NAMES)
    result['feature_recipe'] = 'body_repeat_return16'
    result['body_return_version'] = RETURN_VERSION
    for row, extra in zip(result['rows'], returns['rows']):
        original_population = ('reserved_p1_red_observation'
                               if row['population'] == 'standard_p1_observation' else row['population'])
        if extra['population'] != original_population or len(extra['values']) != 4:
            raise ValueError('Return geometry population or layout changed')
        row['values'] += extra['values']
    return result


def fitting_indices(rows, excluded):
    for row in rows:
        if (row['population'] == 'diagnostic_p2' and row['fit_allowed']
                or not row['observed_continuous'] and row['fit_allowed']):
            raise ValueError('Diagnostic or unobserved rows cannot fit or calibrate')
    return np.array([i for i, r in enumerate(rows)
                     if r['fit_allowed'] and r['group'] not in excluded], int)


def fold_indices(rows, groups, outer):
    """Outer book is absent from inner fitting, imputation and calibration."""
    train = fitting_indices(rows, {outer})
    inner = []
    for held in groups:
        if held == outer:
            continue
        inner_train = fitting_indices(rows, {outer, held})
        calibration = np.array([i for i in train
                                if rows[i]['group'] == held and rows[i]['label'] == 0], int)
        inner.append((held, inner_train, calibration))
    return train, inner


def thresholds(scores):
    return dict(budget_0005=choose_threshold(scores, .0005),
                zero_training_oof_fp=choose_threshold(scores, 0))


def fit_candidate(matrix, labels, indices, hard_negative, estimator='ExtraTrees'):
    if estimator == 'ExtraTrees':
        fitted = fit_model(estimator, matrix, labels, indices)
    elif estimator == 'RandomForest':
        from sklearn.ensemble import RandomForestClassifier
        fitted = factory('ExtraTrees')
        parameters = fitted[-1].get_params()
        # Keep the same size, leaf, feature and class-loss settings. Greedy
        # thresholds plus bootstrap distinguish this declared tree control.
        parameters['bootstrap'] = True
        fitted.steps[-1] = ('randomforestclassifier', RandomForestClassifier(**parameters))
        fitted.fit(matrix[indices], labels[indices])
    elif estimator == 'SVC':
        if hard_negative:
            raise ValueError('The declared one-pass weighting recipe is a forest comparison only')
        from sklearn.impute import SimpleImputer
        from sklearn.pipeline import make_pipeline
        from sklearn.preprocessing import StandardScaler
        from sklearn.svm import SVC
        fitted = make_pipeline(SimpleImputer(strategy='median', keep_empty_features=True),
            StandardScaler(), SVC(C=1., gamma='scale', class_weight='balanced',
                probability=True, random_state=20261120, cache_size=256))
        fitted.fit(matrix[indices], labels[indices])
    else:
        raise ValueError('Unknown six-book forest estimator')
    if not hard_negative:
        return fitted, []
    # Reuse the documented one-pass hard-negative recipe: only the current
    # training negatives may set their weights; class loss mass stays equal.
    negative = labels[indices] == 0
    probability = fitted.predict_proba(matrix[indices])[:, 1]
    cutoff = np.sort(probability[negative])[-max(1, int(np.ceil(.01 * negative.sum())))]
    hard = negative & (probability >= cutoff)
    weights = np.where(hard, 10., 1.)
    weights[negative] *= negative.sum() / weights[negative].sum()
    values = fitted[0].transform(matrix[indices])
    fitted[-1].fit(values, labels[indices], sample_weight=weights)
    return fitted, indices[hard].tolist()


def summarize(rows, predictions):
    result = {}
    for mode in ('budget_0005', 'zero_training_oof_fp'):
        result[mode] = {}
        for population in POPULATIONS:
            ids = [i for i, r in enumerate(rows)
                   if r['population'] == population and r['observed_continuous']]
            labels = [rows[i]['label'] for i in ids]
            raw = [predictions[i]['probability'] > predictions[i]['thresholds'][mode] for i in ids]
            result[mode][population] = dict(raw=confusion(labels, raw),
                with_original_input_gate=confusion(labels, [p and rows[i]['runtime_eligible']
                                                           for i, p in zip(ids, raw)]))
    return result


def train(input_path, output, *, hard_negative=False, estimator='ExtraTrees'):
    data = read(input_path)
    validate(data)
    if output.exists():
        raise FileExistsError('Use a fresh candidate directory')
    output.mkdir(parents=True)
    write_new(output / 'input.json.gz', data)
    rows, groups = data['rows'], data['policy']['standard_training_groups']
    matrix = np.array([[np.nan if v is None else v for v in r['values']] for r in rows], float)
    labels = np.array([r['label'] for r in rows], int)
    predictions, folds = [None] * len(rows), []
    # Cache models trained without an unordered pair of books. The same model
    # supplies each inner held book in the two corresponding outer folds.
    pair_models = {}
    pair_hard = {}
    for outer in groups:
        started = time.monotonic()
        train_ids, inner = fold_indices(rows, groups, outer)
        calibration_scores, calibration_ids, inner_receipts = [], [], []
        for held, inner_train, calibration in inner:
            pair = tuple(sorted((outer, held)))
            if pair not in pair_models:
                pair_models[pair], pair_hard[pair] = fit_candidate(matrix, labels, inner_train, hard_negative, estimator)
            fitted = pair_models[pair]
            scores = fitted.predict_proba(matrix[calibration])[:, 1]
            calibration_scores.extend(scores.tolist())
            calibration_ids.extend(rows[i]['id'] for i in calibration)
            inner_receipts.append(dict(held=held, excluded=list(pair),
                train_ids=[rows[i]['id'] for i in inner_train],
                hard_negative_ids=[rows[i]['id'] for i in pair_hard[pair]],
                calibration_ids=[rows[i]['id'] for i in calibration]))
        limits = thresholds(calibration_scores)
        fitted, hard_ids = fit_candidate(matrix, labels, train_ids, hard_negative, estimator)
        test_ids = np.array([i for i, r in enumerate(rows) if r['group'] == outer], int)
        scores = fitted.predict_proba(matrix[test_ids])[:, 1]
        for i, score in zip(test_ids, scores):
            predictions[i] = dict(id=rows[i]['id'], group=outer,
                probability=float(score) if rows[i]['observed_continuous'] else None,
                thresholds=limits, route='outer_book_excluded')
        fold = dict(held_out=outer, train_ids=[rows[i]['id'] for i in train_ids],
                    hard_negative_ids=[rows[i]['id'] for i in hard_ids],
                    calibration_ids=calibration_ids, inner=inner_receipts,
                    thresholds=limits, elapsed_seconds=time.monotonic() - started)
        folds.append(fold)
        joblib.dump(fitted, output / f'held-{outer}.joblib')
        write_new(output / f'held-{outer}.json.gz',
                  dict(fold=fold, predictions=[predictions[i] for i in test_ids]))
        print(f'Book {outer}: {fold["elapsed_seconds"]:.1f}s; {limits}', flush=True)
    if any(p is None for p in predictions):
        raise ValueError('Some observations received no book-excluded prediction')
    write_new(output / 'oof-predictions.json.gz', predictions)
    write_new(output / 'split-audit.json.gz', dict(folds=folds,
              primary_unobserved_ids=[r['id'] for r in rows
                                     if r['population'] == 'primary_p1' and not r['observed_continuous']]))
    # Final deployment candidate fits all six books. Its threshold comes only
    # from normal OOF probabilities, not in-sample scores or diagnostic marks.
    final_train = fitting_indices(rows, set())
    calibration = [i for i in final_train if rows[i]['label'] == 0]
    limits = thresholds([predictions[i]['probability'] for i in calibration])
    fitted, hard_ids = fit_candidate(matrix, labels, final_train, hard_negative, estimator)
    recipe = data.get('feature_recipe', VARIANT)
    name = recipe + '-' + estimator
    joblib.dump(fitted, output / (name + '.joblib'))
    write_new(output / 'manifest.json', dict(schema_version=1, role='offline_candidate_not_promoted',
        protocol=PROTOCOL, fitting_groups=groups, feature_names=data['feature_names'],
        train_ids=[rows[i]['id'] for i in final_train],
        training_recipe='one_pass_top_1pct_negative_x10_equal_class_mass' if hard_negative else 'baseline',
        hard_negative_ids=[rows[i]['id'] for i in hard_ids],
        calibration_ids=[rows[i]['id'] for i in calibration],
        models={name: dict(file=name + '.joblib', feature_variant=recipe,
            estimator=estimator, feature_names=data['feature_names'], feature_count=len(data['feature_names']),
            thresholds=limits)}))
    # Diagnostic replay of the final model is kept separate from OOF accuracy.
    scores = fitted.predict_proba(matrix)[:, 1]
    write_new(output / 'final-model-replay.json.gz', dict(role='not_accuracy_or_calibration',
        rows=[dict(id=r['id'], probability=float(p)) for r, p in zip(rows, scores)]))
    result = dict(schema_version=1, protocol=PROTOCOL, sklearn_version=sklearn.__version__,
        estimator=estimator,
        training_recipe='one_pass_top_1pct_negative_x10_equal_class_mass' if hard_negative else 'baseline',
        counts=data['counts'], fit_counts=data['fit_counts'], unresolved_primary=data['unresolved_primary'],
        summary=summarize(rows, predictions), final_thresholds=limits,
        assessment='book-excluded classification; actual deletion and native parity pending',
        p2='diagnostic only; approximately 80 percent is sufficient reference, not a tuning objective',
        independent_final_test='future user data; not used in this training')
    write_new(output / 'result.json', result)
    print(json.dumps(result), flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest='command', required=True)
    prepare = commands.add_parser('build')
    for name in ('old', 'new', 'policy', 'output'):
        prepare.add_argument('--' + name, type=Path, required=True)
    fit = commands.add_parser('train')
    for name in ('input', 'output'):
        fit.add_argument('--' + name, type=Path, required=True)
    fit.add_argument('--hard-negative', action='store_true')
    fit.add_argument('--estimator', choices=['ExtraTrees', 'RandomForest', 'SVC'], default='ExtraTrees')
    motion = commands.add_parser('motion')
    for name in ('input', 'native', 'output'):
        motion.add_argument('--' + name, type=Path, required=True)
    motion.add_argument('--control', action='store_true')
    returns = commands.add_parser('returns')
    for name in ('input', 'returns', 'output'):
        returns.add_argument('--' + name, type=Path, required=True)
    args = parser.parse_args()
    if args.command == 'build':
        build(args.old, args.new, args.policy, args.output)
    elif args.command == 'train':
        train(args.input, args.output, hard_negative=args.hard_negative, estimator=args.estimator)
    elif args.command == 'motion':
        data = read(args.input)
        validate(data)
        result = add_motion(data, read(args.native), control=args.control)
        result['source']['native_motion'] = str(args.native.resolve())
        write_new(args.output, result)
    else:
        data = read(args.input)
        validate(data)
        result = add_returns(data, read(args.returns))
        result['source']['body_returns'] = str(args.returns.resolve())
        write_new(args.output, result)


if __name__ == '__main__':
    main()
