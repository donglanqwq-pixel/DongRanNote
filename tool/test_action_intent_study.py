"""Specific regression for source leakage and the interrupted calibration."""
import unittest

import numpy as np

from ml_workspace.training.train_action_intent import factory, training_indices
from ml_workspace.research.linear_study import choose_threshold


class ActionIntentStudyTest(unittest.TestCase):
    def test_two_held_sources_and_diagnostics_never_train(self):
        rows = [dict(population='primary_p1', group='B1', fit_allowed=True),
                dict(population='normal', group='B2', fit_allowed=True),
                dict(population='normal', group='B3', fit_allowed=True),
                dict(population='diagnostic_p2', group='B3', fit_allowed=False),
                dict(population='primary_p1', group='B3', fit_allowed=False)]
        self.assertEqual(training_indices(rows, {'B1', 'B2'}).tolist(), [2])
        rows[3]['fit_allowed'] = True
        with self.assertRaisesRegex(ValueError, 'Diagnostic'):
            training_indices(rows, set())

    def test_strict_threshold_keeps_boundary_ties_protected(self):
        scores = np.array([.1, .2, .2, .8])
        threshold = choose_threshold(scores, .25)
        self.assertEqual(threshold, .2)
        self.assertEqual(int((scores > threshold).sum()), 1)
        self.assertFalse((scores > choose_threshold(scores, 0)).any())

    def test_reserved_body_is_not_allowed_through_an_old_copy(self):
        row = dict(population='normal', group='B4', fit_allowed=True, reserved_test_group=True)
        with self.assertRaisesRegex(ValueError, 'Reserved test body'):
            training_indices([row], set())
        row['fit_allowed'] = False
        self.assertEqual(training_indices([row], set()).tolist(), [])

    def test_inner_and_outer_factory_use_same_estimator(self):
        for name in ('ExtraTrees', 'Logistic'):
            for first, second in zip(factory(name).steps, factory(name).steps):
                self.assertEqual(first[0], second[0])
                self.assertEqual(type(first[1]), type(second[1]))
                self.assertEqual(first[1].get_params(), second[1].get_params())
        tree = factory('ExtraTrees').steps[-1][1]
        self.assertEqual(tree.n_estimators, 450)
        self.assertEqual(tree.n_jobs, 2)


if __name__ == '__main__':
    unittest.main()
