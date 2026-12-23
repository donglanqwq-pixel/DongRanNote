from copy import deepcopy
import unittest

from ml_workspace.research.unified_review_queue import refresh_saved_scope


class ScopeSnapshotTests(unittest.TestCase):
    def fixture(self):
        queue = {'items': [{'id': 'u', 'population': 'reserved_red_observation',
            'current_model': {'triggered': True}, 'risk_flags': ['protected_changed_pairs'],
            'diagnostic_counts': {'protected_changed_pairs': 1}}],
            'priority_order': ['protected_changed_pairs', 'target_residual_pairs']}
        obj = {'page_id': 'p', 'object_id': 'a', 'truth': 'unreviewed',
               'candidate': {'status': 'unchanged'}}
        replay = {'units': [{'id': 'u', 'group': 'B1',
            'scope_state': 'single_scope_reference', 'candidate_aborts': 0, 'objects': [obj]}]}
        metrics = {'objects': [{'unit': 'u', 'group': 'B1', 'page_id': 'p', 'object_id': 'a',
            'previous_truth': 'unreviewed', 'training_label': 'protect'}]}
        return queue, replay, metrics

    def test_recovered_protection_removes_stale_risk_without_relabeling(self):
        queue, replay, metrics = self.fixture()
        original = deepcopy(metrics)
        result = refresh_saved_scope(queue, replay, metrics, 'current/receipt.json')
        self.assertEqual(result['items'][0]['risk_flags'], [])
        self.assertEqual(result['scope_counts']['protected_changed_pairs'], 0)
        self.assertEqual(result['items'][0]['historical_diagnostic_counts'],
                         {'protected_changed_pairs': 1})
        self.assertEqual(queue['items'][0]['risk_flags'], ['protected_changed_pairs'])
        self.assertEqual(metrics, original)

    def test_unresolved_boundary_stays_unresolved_and_identity_mismatch_fails(self):
        queue, replay, metrics = self.fixture()
        metrics['objects'][0]['training_label'] = None
        replay['units'][0]['objects'][0]['candidate']['status'] = 'partial'
        result = refresh_saved_scope(queue, replay, metrics, 'current/receipt.json')
        self.assertEqual(result['scope_counts']['unresolved_pairs'], 1)
        self.assertIn('boundary_changed_pairs', result['items'][0]['risk_flags'])
        metrics['objects'][0]['object_id'] = 'wrong'
        with self.assertRaises(ValueError):
            refresh_saved_scope(queue, replay, metrics, 'current/receipt.json')


if __name__ == '__main__':
    unittest.main()
