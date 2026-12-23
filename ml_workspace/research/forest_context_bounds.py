"""Bound a frozen forest using intrinsic columns before querying body geometry.

At an unknown contextual split both children remain possible. This can prove
that a contextual probe cannot change a rejection, without approximating its
features or adding a contact-count gate. Research cost probe; not runtime code.
"""
import argparse
from collections import Counter
import json
from pathlib import Path

import joblib
import numpy as np

from ml_workspace.datasets.action_workflow import write_new
from ml_workspace.research.range_scope_metrics import read
from ml_workspace.training.train_action_intent import feature_variants, variant_feature_names


def tree_bounds(tree, known):
    low = np.empty(len(known))
    high = np.empty(len(known))

    def visit(node, indices):
        if not len(indices):
            return np.empty(0), np.empty(0)
        feature = tree.feature[node]
        if feature < 0:
            value = float(tree.value[node, 0, 1]/tree.value[node, 0].sum())
            return np.full(len(indices), value), np.full(len(indices), value)
        if feature >= known.shape[1]:
            a, b = visit(tree.children_left[node], indices)
            c, d = visit(tree.children_right[node], indices)
            return np.minimum(a, c), np.maximum(b, d)
        left = known[indices, feature] <= tree.threshold[node]
        lo, hi = np.empty(len(indices)), np.empty(len(indices))
        lo[left], hi[left] = visit(tree.children_left[node], indices[left])
        lo[~left], hi[~left] = visit(tree.children_right[node], indices[~left])
        return lo, hi

    low[:], high[:] = visit(0, np.arange(len(known)))
    return low, high


def run(features, directory, output):
    manifest = json.loads((directory/'manifest.json').read_text(encoding='utf-8'))
    if len(manifest['models']) != 1:
        raise ValueError('Choose one frozen candidate')
    name, info = next(iter(manifest['models'].items()))
    if info['feature_variant'] != 'body_repeat_runtime12':
        raise ValueError('This probe expects the intrinsic-six/contextual-six recipe')
    data = read(features)
    if variant_feature_names(data, info['feature_variant']) != info['feature_names']:
        raise ValueError('Frozen model feature schema changed')
    path = (directory/info['file']).resolve()
    if not path.is_relative_to(directory.resolve()):
        raise ValueError('Model escaped its trusted local directory')
    model = joblib.load(path)
    matrix = feature_variants(data, [info['feature_variant']])[info['feature_variant']]
    # sklearn's forest API casts its imputed inputs to float32 before routing.
    imputed = model[0].transform(matrix).astype(np.float32)
    low, high = np.zeros(len(matrix)), np.zeros(len(matrix))
    for estimator in model[-1].estimators_:
        a, b = tree_bounds(estimator.tree_, imputed[:, :6])
        low += a
        high += b
    low /= len(model[-1].estimators_)
    high /= len(model[-1].estimators_)
    actual = model.predict_proba(matrix)[:, 1]
    if np.any(actual < low-1e-12) or np.any(actual > high+1e-12):
        raise ValueError('A probability escaped the intrinsic-only forest bounds')
    threshold = info['thresholds']['budget_0005']
    counters = {}
    rows = []
    for row, lo, hi in zip(data['rows'], low, high):
        # Numerical slack requests extra context rather than losing a hit.
        probe = bool(row['runtime_eligible'] and hi > threshold-1e-12)
        population = row['population']
        counter = counters.setdefault(population, Counter())
        counter['rows'] += 1
        counter['eligible'] += row['runtime_eligible']
        counter['context_needed'] += probe
        counter['intrinsic_rejection'] += bool(row['runtime_eligible'] and not probe)
        rows.append(dict(id=row['id'], lower=float(lo), upper=float(hi), context_needed=probe))
    result = dict(schema_version=1, model=name, role='feature_query_cost_only_not_new_accuracy_evidence',
        threshold=threshold, known_columns=6, unknown_columns=6,
        summary={k: dict(v) for k, v in counters.items()}, rows=rows,
        actual_probabilities_within_bounds=True)
    write_new(output, result)
    print(json.dumps(result['summary']), flush=True)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ('features', 'models', 'output'):
        parser.add_argument('--'+name, type=Path, required=True)
    args = parser.parse_args()
    run(args.features, args.models, args.output)
