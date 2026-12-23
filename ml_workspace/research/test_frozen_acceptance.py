"""Specific regressions for seen-corpus leakage and a fixed inference contract."""
from copy import deepcopy
import unittest
from unittest.mock import patch

from ml_workspace.research import frozen_acceptance as acceptance


def corpus(group='B7', object_id='fresh-object', incomplete=False):
    return {'units': [{'id': 'fresh-action', 'group': group,
                       'fragments': [{'page_id': 'page', 'points': [[0, 0], [1, 1]]}],
                       'joins': [{'state': 'unobserved_gap'}] if incomplete else []}],
            'pages': {'page': {'objects': [{'id': object_id}]}}}


def lineage(group='B7', participant='p1'):
    return {'status': 'approved_independent', 'reviewed_before_predictions': True,
            'groups': [group], 'participant_id': participant,
            'evidence': 'author-supplied source identity review'}


class FrozenAcceptanceTests(unittest.TestCase):
    def setUp(self):
        self.checkpoint = {'schema': 'dongran.frozen-acceptance.v1',
                           'seen_groups': ['B1', 'B2', 'B3', 'B4', 'B5', 'B6'],
                           'seen_body_object_ids': ['old-object'],
                           'model': {'threshold': .4872295544455185, 'trees': [1]},
                           'source_contract': {'lib/core/scribble.dart': 'frozen source'}}

    def test_unreviewed_source_is_not_unseen_even_with_new_ids(self):
        result = acceptance.preflight(self.checkpoint, corpus())
        self.assertFalse(result['independent_evaluation_ready'])
        self.assertIn('independent_lineage_review_required', result['reasons'])
        self.assertFalse(result['predictions_run'])

    def test_known_group_or_body_cannot_be_promoted_by_lineage_claim(self):
        for data, review in [(corpus('B1'), lineage('B1')),
                             (corpus(object_id='old-object'), lineage())]:
            with self.subTest(data=data):
                result = acceptance.preflight(self.checkpoint, data, review)
                self.assertFalse(result['independent_evaluation_ready'])

    def test_weak_participant_and_post_prediction_review_stay_blocked(self):
        for review in [lineage(participant='p2'),
                       {**lineage(), 'reviewed_before_predictions': False}]:
            self.assertFalse(acceptance.preflight(self.checkpoint, corpus(), review)
                             ['independent_evaluation_ready'])

    def test_incomplete_actions_remain_in_full_inventory(self):
        result = acceptance.preflight(self.checkpoint, corpus(incomplete=True), lineage())
        self.assertTrue(result['independent_evaluation_ready'])
        self.assertEqual(result['actions_total'], 1)
        self.assertEqual(result['incomplete_observation_actions'], ['fresh-action'])

    def test_malformed_participant_and_lineage_cannot_pass(self):
        for participant in [['p2'], True, 2, {}, ' P2', 'P2', ' ']:
            with self.subTest(participant=participant):
                result = acceptance.preflight(self.checkpoint, corpus(), lineage(participant=participant))
                self.assertFalse(result['independent_evaluation_ready'])
        for review in [True, [], {**lineage(), 'groups': ['B7', 'B7']},
                       {**lineage(), 'evidence': True}]:
            self.assertFalse(acceptance.preflight(self.checkpoint, corpus(), review)
                             ['independent_evaluation_ready'])

    def test_empty_corpus_cannot_pass(self):
        with self.assertRaisesRegex(ValueError, 'Empty corpus'):
            acceptance.preflight(self.checkpoint, {'units': [], 'pages': {}})

    def test_model_and_core_source_drift_are_rejected(self):
        with patch.object(acceptance, 'read', return_value=self.checkpoint['model']), \
                patch.object(acceptance, 'source_contract', return_value=self.checkpoint['source_contract']):
            self.assertTrue(acceptance.verify(self.checkpoint)['model_unchanged'])
            changed = deepcopy(self.checkpoint)
            changed['model']['threshold'] = .5
            with self.assertRaisesRegex(ValueError, 'Model or thresholds changed'):
                acceptance.verify(changed)
            changed = deepcopy(self.checkpoint)
            changed['source_contract']['lib/core/scribble.dart'] += ' altered'
            with self.assertRaisesRegex(ValueError, 'source changed'):
                acceptance.verify(changed)


if __name__ == '__main__':
    unittest.main()
