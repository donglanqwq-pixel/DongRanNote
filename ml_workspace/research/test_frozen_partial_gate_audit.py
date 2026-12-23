"""Boundary regressions for recorded predicates, never a model fit."""
import math
import unittest

from ml_workspace.research.frozen_partial_gate_audit import nonvertical_call_work, score


class PartialPredicateTests(unittest.TestCase):
    def test_tree_boundary_and_recorded_missing_direction(self):
        model = {'base': 0.0, 'trees': [[
            [0, 1.0, 1, 2, False, 0.0, True],
            [0, 0.0, 0, 0, True, -2.0, False],
            [0, 0.0, 0, 0, True, 2.0, False],
        ]]}
        self.assertAlmostEqual(score(model, [1.0]), 1 / (1 + math.exp(2)))
        self.assertAlmostEqual(score(model, [1.01]), 1 / (1 + math.exp(-2)))
        self.assertEqual(score(model, [float('nan')]), score(model, [1.0]))

    def fixture(self):
        scene = {'trace': [
            {'stage': 'base_geometric_ownership', 'whole': []},
            {'stage': '_completeRowBoundaryStrokes', 'proposed': []},
            {'stage': 'learnedWholeProposals', 'destination': 'removed', 'proposed': ['c']},
        ]}
        snapshot = {'reserved': ['reserved'], 'rows': [{'stage': 'before_rows', 'entries': [
            {'id': 'c', 'clipped': False, 'vertical_reachable': True},
            {'id': 'a', 'clipped': True, 'vertical_reachable': False},
            {'id': 'reserved', 'clipped': True, 'vertical_reachable': False},
        ]}]}
        return scene, {'points': [[0, 0], [1, 1], [2, 2], [3, 3]]}, snapshot

    def test_completed_initial_candidate_still_counts_in_shared_budget(self):
        scene, input_scene, snapshot = self.fixture()
        result = nonvertical_call_work(scene, input_scene, snapshot, {'c': 2, 'a': 3},
            {'work': 399, 'candidate_count': 1, 'limit': 800})
        self.assertEqual(result['initial_work'], 399)
        self.assertEqual(result['combined_work'], 810)
        self.assertEqual(result['additional_ids'], ['a'])
        self.assertFalse(result['allowed'])

    def test_fixed_budget_equality_is_allowed(self):
        scene, input_scene, snapshot = self.fixture()
        result = nonvertical_call_work(scene, input_scene, snapshot, {'c': 2, 'a': 3},
            {'work': 399, 'candidate_count': 1, 'limit': 810})
        self.assertTrue(result['allowed'])

    def test_recorded_initial_work_must_match_before_inference(self):
        scene, input_scene, snapshot = self.fixture()
        with self.assertRaisesRegex(ValueError, 'actual native candidate-work'):
            nonvertical_call_work(scene, input_scene, snapshot, {'c': 3, 'a': 3},
                {'work': 399, 'candidate_count': 1, 'limit': 800})


if __name__ == '__main__':
    unittest.main()
