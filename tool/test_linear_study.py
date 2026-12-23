"""Synthetic checks for primary-author grouped evaluation; no private data."""
import io
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from ml_workspace.research.linear_study import (
    Standardizer, choose_threshold, confusion, fit_logistic, training_indices, validate_training_author,
)
from ml_workspace.research.evaluate import feature_matrix, evaluate_variant, summarize, run, comparison_changes, read_feature_prefix


class LinearStudyTest(unittest.TestCase):
    def test_preprocessing_uses_training_only_and_zeroes_unidentifiable_columns(self):
        train = np.array([[1, np.nan, 5], [3, np.nan, 5], [np.nan, np.nan, 5]])
        prep = Standardizer.fit(train)
        np.testing.assert_allclose(prep.medians, [2, 0, 5])
        np.testing.assert_allclose(prep.transform([[2, 900, -100]]), [[0, 0, 0]])
        np.testing.assert_allclose(prep.transform([[np.inf, 1, 1]]), [[0, 0, 0]])
        self.assertEqual(prep.active.tolist(), [True, False, False])
        with self.assertRaises(ValueError):
            prep.transform([[2, 3]])

    def test_primary_only_and_shared_body_exclusion(self):
        rows = [
            {'book_group': 'A', 'label': 1, 'annotation_author_id': 'p1'},
            {'book_group': 'B', 'label': 1, 'annotation_author_id': 'p2'},
            {'book_group': 'B', 'label': 0},
            {'book_group': 'B', 'label': 1, 'annotation_author_id': 'p1'},
            {'book_group': 'A', 'label': 0},
        ]
        self.assertEqual(training_indices(rows, 'A', 'p1').tolist(), [2, 3])

    def test_explicit_roles_train_only_strict_author_and_shared_negatives(self):
        rows = [
            {'book_group': g, 'label': int(author is not None),
             **({'annotation_author_id': author,
                 'evaluation_role': 'strict_standard' if author == 'p1' else 'nonstandard_test'}
                if author is not None else {})}
            for g in ('A', 'B') for author in ('p1', 'p2', None)
        ]
        validate_training_author(rows, 'p1')
        self.assertEqual(training_indices(rows, 'A', 'p1').tolist(), [3, 5])
        # Reject even when every nonstandard positive would be held out.
        for heldout in ('A', 'B'):
            with self.subTest(heldout=heldout):
                with self.assertRaisesRegex(ValueError, 'diagnostic only'):
                    training_indices(rows, heldout, 'p2')

    def test_non_strict_explicit_primary_roles_are_rejected(self):
        rows = [{'book_group': 'A', 'label': 1, 'annotation_author_id': 'p1',
                 'evaluation_role': 'strict_standard'},
                {'book_group': 'B', 'label': 1, 'annotation_author_id': 'p1'}]
        self.assertEqual(training_indices(rows, 'A', 'p1').tolist(), [1])
        for role in ('nonstandard_test', 'unknown', None):
            with self.subTest(role=role):
                rows[1]['evaluation_role'] = role
                with self.assertRaises(ValueError):
                    validate_training_author(rows, 'p1')

    def test_threshold_is_strict_and_ties_never_exceed_budget(self):
        for n in (1, 9, 1000, 4001):
            scores = np.arange(n, dtype=float) // 3
            threshold = choose_threshold(scores)
            self.assertLessEqual(int((scores > threshold).sum()), int(n * .001))
        self.assertEqual(choose_threshold([.2, .4, .6], target=0), .6)
        for scores, target in (([], .001), ([np.nan], .001), ([1], 1)):
            with self.assertRaises(ValueError):
                choose_threshold(scores, target)

    def test_logistic_is_finite_and_balances_classes(self):
        x, y = np.array([[-1], [-2], [1], [2]], float), np.array([0, 0, 1, 1])
        c, b, fit = fit_logistic(x, y)
        self.assertGreater(c[0], 0)
        self.assertAlmostEqual(b, 0, places=8)
        # Duplicating all examples of one class must not change class-balanced loss.
        c2, b2, _ = fit_logistic(np.vstack([x[:2], x[:2], x[2:]]), [0, 0, 0, 0, 1, 1])
        np.testing.assert_allclose(c, c2, atol=1e-8)
        self.assertAlmostEqual(b, b2, places=8)
        self.assertLess(fit['gradient_norm'], 1e-6)
        with self.assertRaises(ValueError):
            fit_logistic([[1], [2]], [1, 1])

    def rows(self):
        return [dict(row_id=f'{g}{p}', book_group=g, label=int(p != 'n'),
                     **({'annotation_author_id': p} if p != 'n' else {}),
                     features_dart={} if p != 'p2' else None, has_ink_targets=True)
                for g in ('A', 'B', 'C') for p in ('n', 'p1', 'p2')]

    def test_heldout_assignment_and_full_denominator_hard_gate(self):
        rows = self.rows()
        x = np.array([[r['label']] for r in rows], float)
        margins, predicted, folds = evaluate_variant(rows, x, ['synthetic'], ['A', 'B', 'C'], 'p1')
        self.assertTrue(np.isfinite(margins).all())
        for group, fold in folds.items():
            self.assertTrue(all(not s.startswith(group) for s in fold['train_row_ids']))
            self.assertFalse(any(s.endswith('p2') for s in fold['train_row_ids']))
        report = summarize(rows, predicted, 'p1')
        self.assertEqual(report['annotators']['p1']['tp'], 3)
        self.assertEqual(report['annotators']['p2']['fn'], 3)
        self.assertEqual(report['annotators']['p2']['hard_subset']['positive_count'], 0)
        self.assertEqual(report['by_body_group']['A']['annotators']['p1']['hard_subset']['tp'], 1)
        self.assertEqual(report['normal_ink']['negative_count'], 3)
        self.assertEqual(report['ineligible_counts'], {'positive': 3, 'negative': 0})
        for groups in (['A', 'B'], ['A', 'A', 'B', 'C']):
            with self.assertRaises(ValueError):
                evaluate_variant(rows, x, ['synthetic'], groups, 'p1')

    def test_macro_omits_groups_without_that_authors_positive_rows(self):
        rows = self.rows()[:3] + [self.rows()[3]]
        report = summarize(rows, np.array([False, True, False, False]), 'p1')
        self.assertEqual(report['macro_recall_nonempty_groups']['p1'], 1)
        self.assertEqual(report['annotators']['p2']['positive_count'], 1)
        self.assertIsNone(confusion([], [])['recall'])

    def test_feature_checkpoint_and_geometry_schema(self):
        rows = [{'row_id': 'x', 'points': [[0, 0], [1, 1]]}]
        stream = io.StringIO()
        with patch('ml_workspace.research.evaluate.frozen.row_feature_values', return_value={}):
            names, x, _, _ = feature_matrix(rows, lambda p: {'extra': 3}, ['extra'], stream)
            self.assertEqual(x[0, -1], 3)
            self.assertIn('"row_id": "x"', stream.getvalue())
            for f in (lambda p: {'other': 3}, lambda p: {'extra': np.nan}):
                with self.assertRaises(ValueError):
                    feature_matrix(rows, f, ['extra'])

    def test_existing_output_rejected_before_input_or_extraction(self):
        with tempfile.TemporaryDirectory() as folder:
            (Path(folder)/'existing').write_text('keep', encoding='utf-8')
            with self.assertRaises(FileExistsError):
                run('no-such-manifest.json', folder)
            self.assertEqual((Path(folder)/'existing').read_text(encoding='utf-8'), 'keep')

    def test_change_report_distinguishes_four_error_transitions(self):
        rows = [dict(row_id=str(i),label=label,book_group='A') for i,label in enumerate([0,0,1,1])]
        predictions = {str(i): {'a': {'predicted': before}, 'b': {'predicted': not before}}
                       for i,before in enumerate([False,True,False,True])}
        changes = comparison_changes(rows, predictions, 'a', 'b')
        self.assertEqual([c['change'] for c in changes], ['new_fp','removed_fp','removed_fn','new_fn'])

    def test_prefix_cache_rejects_wrong_order_schema_and_nonfinite(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder)/'features.jsonl'
            rows = [{'row_id': 'a'}, {'row_id': 'b'}]
            for entry, valid in [({'row_id': 'a', 'features': {'x': 2}}, True),
                                 ({'row_id': 'b', 'features': {'x': 2}}, False),
                                 ({'row_id': 'a', 'features': {'other': 2}}, False),
                                 ({'row_id': 'a', 'features': {'x': float('inf')}}, False)]:
                path.write_text(json.dumps(entry)+'\n',encoding='utf-8')
                if valid:
                    self.assertEqual(len(read_feature_prefix(path,rows,['x'])),1)
                else:
                    with self.assertRaises(ValueError):
                        read_feature_prefix(path,rows,['x'])


if __name__ == '__main__':
    unittest.main()
