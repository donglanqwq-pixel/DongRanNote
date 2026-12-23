"""Train-only preprocessing and fixed class-balanced logistic study baseline."""
from __future__ import annotations

from dataclasses import dataclass
import math
import numpy as np
from scipy.optimize import minimize


@dataclass(frozen=True)
class Standardizer:
    medians: np.ndarray
    means: np.ndarray
    stds: np.ndarray
    active: np.ndarray

    @classmethod
    def fit(cls, x):
        x = np.asarray(x, dtype=float)
        if x.ndim != 2 or not len(x):
            raise ValueError('Preprocessing needs a nonempty training matrix')
        medians = np.array([np.median(c[np.isfinite(c)]) if np.isfinite(c).any() else 0.0 for c in x.T])
        filled = np.where(np.isfinite(x), x, medians)
        means, stds = filled.mean(axis=0), filled.std(axis=0)
        active = np.isfinite(x).any(axis=0) & (stds >= 1e-12)
        return cls(medians, means, np.where(active, stds, 1.0), active)

    def transform(self, x):
        x = np.asarray(x, dtype=float)
        if x.ndim != 2 or x.shape[1] != len(self.medians):
            raise ValueError('Feature columns differ from training')
        result = (np.where(np.isfinite(x), x, self.medians) - self.means) / self.stds
        result[:, ~self.active] = 0.0
        return result

    def to_json(self, names):
        return {name: {'median': float(self.medians[i]), 'mean': float(self.means[i]),
                       'std': float(self.stds[i]), 'active': bool(self.active[i])}
                for i, name in enumerate(names)}


def _sigmoid(z):
    z = np.asarray(z, float)
    result = np.empty_like(z)
    positive = z >= 0
    result[positive] = 1 / (1 + np.exp(-z[positive]))
    exp_z = np.exp(z[~positive])
    result[~positive] = exp_z / (1 + exp_z)
    return result


def fit_logistic(x, y, regularization=1.0):
    x, y = np.asarray(x, float), np.asarray(y, int)
    if x.ndim != 2 or len(x) != len(y) or set(y.tolist()) != {0, 1}:
        raise ValueError('Logistic study needs both training classes')
    if not np.isfinite(x).all() or not math.isfinite(regularization) or regularization <= 0:
        raise ValueError('Invalid logistic matrix or regularization')
    weights = np.where(y == 1, .5 / (y == 1).sum(), .5 / (y == 0).sum())

    def objective(theta):
        z = x @ theta[:-1] + theta[-1]
        loss = np.sum(weights * (np.logaddexp(0, z) - y * z)) + .5 * regularization * np.sum(theta[:-1] ** 2)
        residual = weights * (_sigmoid(z) - y)
        gradient = np.r_[x.T @ residual + regularization * theta[:-1], residual.sum()]
        return float(loss), gradient

    result = minimize(objective, np.zeros(x.shape[1] + 1), jac=True, method='L-BFGS-B',
                      options={'maxiter': 2000, 'ftol': 1e-12, 'gtol': 1e-8})
    if not result.success or not np.isfinite(result.x).all() or not np.isfinite(result.fun):
        raise RuntimeError('Logistic study did not converge: ' + str(result.message))
    return result.x[:-1], float(result.x[-1]), {
        'regularization_l2': regularization, 'iterations': int(result.nit),
        'objective': float(result.fun), 'gradient_norm': float(np.linalg.norm(result.jac)),
    }


def choose_threshold(negative_scores, target=.001):
    scores = np.sort(np.asarray(negative_scores, float))
    if not len(scores) or not np.isfinite(scores).all() or not 0 <= target < 1:
        raise ValueError('Threshold needs finite training negatives and 0<=FPR<1')
    allowed = math.floor(target * len(scores) + 1e-12)
    return float(scores[len(scores) - allowed - 1])


def validate_training_author(rows, primary):
    roles = [row['evaluation_role'] for row in rows
             if row['label'] == 1 and row.get('annotation_author_id') == primary
             and 'evaluation_role' in row]
    if 'nonstandard_test' in roles:
        raise ValueError('Nonstandard-test annotations are diagnostic only and cannot train: ' + str(primary))
    if any(role != 'strict_standard' for role in roles):
        raise ValueError('Training annotator must have only strict-standard evaluation roles: ' + str(primary))


def training_indices(rows, held_out_group, primary_annotator):
    validate_training_author(rows, primary_annotator)
    return np.array([i for i, row in enumerate(rows)
                     if row['book_group'] != held_out_group
                     and (row['label'] == 0 or row.get('annotation_author_id') == primary_annotator)], dtype=int)


def confusion(labels, predicted):
    labels, predicted = np.asarray(labels, int), np.asarray(predicted, bool)
    positive, negative = labels == 1, labels == 0
    tp, fn = int((positive & predicted).sum()), int((positive & ~predicted).sum())
    fp, tn = int((negative & predicted).sum()), int((negative & ~predicted).sum())
    return {'tp': tp, 'fn': fn, 'fp': fp, 'tn': tn,
            'positive_count': tp + fn, 'negative_count': fp + tn,
            'recall': tp / (tp + fn) if tp + fn else None,
            'fpr': fp / (fp + tn) if fp + tn else None}
