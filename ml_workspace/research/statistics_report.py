"""Descriptive feature statistics; PCA is explanatory, not dimension selection."""
from __future__ import annotations

import argparse
import json
from pathlib import Path

import numpy as np
from scipy.stats import rankdata

from ml_workspace.datasets.study import load_study
from ml_workspace.research.linear_study import Standardizer, validate_training_author


def univariate_auc(positive, negative):
    """Probability that a finite positive exceeds a finite negative (half ties)."""
    positive, negative = np.asarray(positive, float), np.asarray(negative, float)
    positive, negative = positive[np.isfinite(positive)], negative[np.isfinite(negative)]
    p, n = len(positive), len(negative)
    if not p or not n:
        return None
    ranks = rankdata(np.r_[positive, negative], method='average')
    return float((ranks[:p].sum() - p * (p + 1) / 2) / (p * n))


def eigensystem(covariance):
    values, vectors = np.linalg.eigh(covariance)
    order = np.argsort(values)[::-1]
    values, vectors = np.maximum(values[order], 0), vectors[:, order]
    # Choose a reproducible sign for each loading vector.
    for column in range(vectors.shape[1]):
        pivot = np.argmax(np.abs(vectors[:, column]))
        if vectors[pivot, column] < 0:
            vectors[:, column] *= -1
    trace = float(values.sum())
    ratios = values / trace if trace else np.zeros_like(values)
    nonzero = ratios[ratios > 0]
    return {
        'eigenvalues': values.tolist(), 'explained_ratio': ratios.tolist(),
        'cumulative_ratio': np.cumsum(ratios).tolist(), 'trace': trace,
        'numerical_rank': int((values > values[0] * 1e-10).sum()) if len(values) else 0,
        'entropy_effective_rank': float(np.exp(-np.sum(nonzero * np.log(nonzero)))) if trace else 0.0,
    }, vectors


def raw_summary(values):
    values = np.asarray(values, float)
    finite = values[np.isfinite(values)]
    return {'rows': len(values), 'finite_count': len(finite),
            'missing_rate': float(1 - len(finite) / len(values)) if len(values) else None,
            'median': float(np.median(finite)) if len(finite) else None,
            'iqr': float(np.quantile(finite, .75) - np.quantile(finite, .25)) if len(finite) else None}


def describe(rows, matrix, names):
    """Fit only p1 positives and all normal rows; p2 remains supplementary."""
    validate_training_author(rows,'p1')
    matrix = np.asarray(matrix, float)
    if matrix.shape != (len(rows), len(names)) or not names or len(set(names)) != len(names):
        raise ValueError('Expected distinct feature names and aligned nonempty columns')
    if any(r['label'] == 1 and r.get('annotation_author_id') not in ('p1', 'p2') for r in rows):
        raise ValueError('Descriptive study requires fixed p1/p2 participants')
    masks = {'normal': np.array([r['label'] == 0 for r in rows]),
             **{p: np.array([r['label'] == 1 and r.get('annotation_author_id') == p for r in rows])
                for p in ('p1', 'p2')}}
    main = masks['normal'] | masks['p1']
    if not masks['normal'].any() or not masks['p1'].any() or not masks['p2'].any():
        raise ValueError('Fixed study must contain normal, p1 and p2 rows')
    prep = Standardizer.fit(matrix[main])
    standardized = prep.transform(matrix[main])
    covariance = standardized.T @ standardized / int(main.sum())
    pca, vectors = eigensystem(covariance)
    active = np.flatnonzero(prep.active)
    active_cov = covariance[np.ix_(active, active)]
    scales = np.sqrt(np.diag(active_cov))
    correlation = active_cov / np.outer(scales, scales)
    groups = sorted({r['book_group'] for r in rows})
    group_masks = {g: np.array([r['book_group'] == g for r in rows]) for g in groups}
    features = {}
    for j, name in enumerate(names):
        values = matrix[:, j]
        finite_main = values[main & np.isfinite(values)]
        auc = {}
        for participant in ('p1', 'p2'):
            by_group = {g: univariate_auc(values[masks[participant] & mask], values[masks['normal'] & mask])
                        for g, mask in group_masks.items()}
            valid = [a for a in by_group.values() if a is not None]
            auc[participant] = {'overall': univariate_auc(values[masks[participant]], values[masks['normal']]),
                                'by_body_group': by_group,
                                'macro_nonempty_groups': float(np.mean(valid)) if valid else None}
        features[name] = {'main': raw_summary(values[main]),
                          'by_class': {key: raw_summary(values[mask]) for key, mask in masks.items()},
                          'all_missing_main': not len(finite_main),
                          'constant_main': bool(len(finite_main) and np.ptp(finite_main) == 0),
                          'active_main': bool(prep.active[j]), 'auc': auc}
    pca['top5_loadings'] = [dict(zip(names, map(float, vectors[:, j]))) for j in range(min(5, len(names)))]
    result = {
        'schema_version': 1, 'purpose': 'descriptive_only', 'feature_names': list(names),
        'main_population': 'p1_positive_and_all_normal', 'p2_role': 'supplementary_projection_and_raw_statistics',
        'counts': {key: int(mask.sum()) for key, mask in masks.items()},
        'main_rows': int(main.sum()), 'preprocessing': prep.to_json(names),
        'features': features, 'pca': pca,
        'correlation': {'feature_names': [names[i] for i in active], 'matrix': correlation.tolist(),
                        'absolute_at_least_0_9': [
                            {'first': names[active[i]], 'second': names[active[j]], 'correlation': float(correlation[i, j])}
                            for i in range(len(active)) for j in range(i + 1, len(active))
                            if abs(correlation[i, j]) >= .9]},
    }
    return result, prep, vectors, masks


def _feature_rows(path, rows, names):
    entries = [json.loads(line) for line in path.read_text(encoding='utf-8-sig').splitlines()]
    if [entry['row_id'] for entry in entries] != [row['row_id'] for row in rows]:
        raise ValueError('Feature row identities or order differ from fixed study rows')
    if not names or len(set(names)) != len(names) or any(set(e['features']) != set(names) for e in entries):
        raise ValueError('Feature columns differ from declared schema')
    return np.array([[np.nan if e['features'][n] is None else float(e['features'][n]) for n in names]
                     for e in entries], float)


def _plots(output, result, prep, vectors, masks, matrix):
    import matplotlib
    matplotlib.use('Agg')
    import matplotlib.pyplot as plt

    def save(fig, name):
        fig.savefig(output / name, format='jpg', dpi=160, pil_kwargs={'quality': 85})
        plt.close(fig)

    pca = result['pca']
    fig, axes = plt.subplots(1, 2, figsize=(10, 4), layout='constrained')
    indices = np.arange(1, len(pca['eigenvalues']) + 1)
    axes[0].plot(indices, pca['eigenvalues'], marker='.', linewidth=1)
    axes[0].set(xlabel='Principal component', ylabel='Eigenvalue', title='Main population spectrum')
    axes[1].plot(indices, pca['cumulative_ratio'], marker='.', linewidth=1)
    axes[1].set(xlabel='Principal component', ylabel='Cumulative explained variance', ylim=(0, 1.02))
    save(fig, 'eigen-spectrum.jpg')
    projection = prep.transform(matrix) @ vectors[:, :2]
    if projection.shape[1] == 1:
        projection = np.column_stack([projection, np.zeros(len(matrix))])
    fig, ax = plt.subplots(figsize=(8, 6), layout='constrained')
    drawn = {}
    for key, color, marker in [('normal', '#8b929b', '.'), ('p1', '#146c94', 'o'), ('p2', '#c75b39', '^')]:
        selected = np.flatnonzero(masks[key])
        if key == 'normal' and len(selected) > 1500:
            selected = np.sort(np.random.default_rng(42).choice(selected, 1500, replace=False))
        drawn[key] = len(selected)
        ax.scatter(projection[selected, 0], projection[selected, 1], c=color, marker=marker,
                   s=10 if key == 'normal' else 24, alpha=.45 if key == 'normal' else .75, label=key)
    ratios = pca['explained_ratio']
    ax.set(xlabel=f'PC1 ({ratios[0]:.1%})', ylabel=f'PC2 ({ratios[1] if len(ratios) > 1 else 0:.1%})',
           title='PCA fit: p1 and normal; p2 projected')
    ax.legend()
    save(fig, 'pca-overview.jpg')
    return {'normal_sampling_seed': 42, 'normal_maximum': 1500, 'drawn_counts': drawn}


def run(manifest, intrinsic, output, context=None):
    output, intrinsic = Path(output), Path(intrinsic)
    if output.exists() and (not output.is_dir() or any(output.iterdir())):
        raise FileExistsError('Use a new empty statistics output directory')
    study = load_study(manifest)
    names = json.loads((intrinsic / 'evaluation.json').read_text(encoding='utf-8-sig'))['feature_names']
    matrix = _feature_rows(intrinsic / 'features.jsonl', study.rows, names)
    if context is not None:
        context = Path(context)
        context_names = json.loads((context / 'context-extraction.json').read_text(encoding='utf-8-sig'))['feature_names']
        if len(context_names) != 9 or set(names) & set(context_names):
            raise ValueError('Expected nine distinct additional context features')
        matrix = np.column_stack([matrix, _feature_rows(context / 'context-features.jsonl', study.rows, context_names)])
        names = names + context_names
    result, prep, vectors, masks = describe(study.rows, matrix, names)
    output.mkdir(parents=True, exist_ok=True)
    result['plotting'] = _plots(output, result, prep, vectors, masks, matrix)
    (output / 'statistics.json').write_text(json.dumps(result, ensure_ascii=False, indent=2, allow_nan=False) + '\n', encoding='utf-8')
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ('manifest', 'intrinsic', 'output'):
        parser.add_argument('--' + name, required=True, type=Path)
    parser.add_argument('--context', type=Path)
    args = parser.parse_args()
    result = run(args.manifest, args.intrinsic, args.output, args.context)
    print(json.dumps({'main_rows': result['main_rows'], 'pca': result['pca']}, allow_nan=False))


if __name__ == '__main__':
    main()
