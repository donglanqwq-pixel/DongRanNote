"""Saved geometry reuse must preserve identities and partial-result changes."""
from copy import deepcopy
import unittest

from ml_workspace.research.range_replay_delta import compare


class RangeReplayDeltaTest(unittest.TestCase):
    def setUp(self):
        self.prior = dict(original_geometry={'p:o': {'points': [[0, 0]]}}, units=[dict(
            id='u', group='B', scope_state='single_scope_reference',
            associations=[dict(page_id='p', scope_id='s')], objects=[dict(
                page_id='p', object_id='o', geometry_key='p:o', truth='delete_whole', reference={},
                baseline=dict(status='full', remaining_fragments=[]),
                candidate=dict(status='unchanged', remaining_fragments=[]))])])
        self.metrics = dict(objects=[dict(unit='u', group='B', page_id='p', object_id='o',
            previous_truth='delete_whole', reference={}, training_label='delete_whole',
            label_source='existing_reference_label', outcomes=dict(baseline='full', candidate='unchanged'))])

    def test_choose_prior_variant_and_do_not_mutate(self):
        saved = deepcopy(self.prior)
        report = compare(self.prior, self.prior, self.metrics, 'baseline')
        self.assertEqual(report['prior_variant'], 'baseline')
        self.assertEqual(report['candidate_variant'], 'candidate')
        self.assertEqual(report['summary']['B']['whole_target_regressions'], 1)
        current = compare(self.prior, self.prior, self.metrics)
        self.assertEqual(current['prior_variant'], 'candidate')
        self.assertEqual(current['changes'], [])
        self.assertEqual(self.prior, saved)

    def test_changed_geometry_reference_or_labels_rejected(self):
        for field in ('original_geometry', 'reference', 'label'):
            candidate, metrics = deepcopy(self.prior), deepcopy(self.metrics)
            if field == 'original_geometry':
                candidate['original_geometry']['p:o']['points'] = [[1, 0]]
            elif field == 'reference':
                candidate['units'][0]['objects'][0]['reference'] = {'scope_ids': ['other']}
            else:
                metrics['objects'][0]['outcomes']['candidate'] = 'full'
            with self.assertRaises(ValueError):
                compare(self.prior, candidate, metrics)

    def test_partial_geometry_change_is_not_hidden_by_equal_status(self):
        old, new = deepcopy(self.prior), deepcopy(self.prior)
        old['units'][0]['objects'][0]['candidate'] = dict(status='partial', remaining_fragments=[dict(points=[[0, 0]])])
        new['units'][0]['objects'][0]['candidate'] = dict(status='partial', remaining_fragments=[dict(points=[[1, 0]])])
        self.metrics['objects'][0]['outcomes']['candidate'] = 'partial'
        report = compare(old, new, self.metrics)
        self.assertEqual(report['summary']['B']['geometry_changes'], 1)
        self.assertEqual(len(report['changes']), 1)


if __name__ == '__main__':
    unittest.main()
