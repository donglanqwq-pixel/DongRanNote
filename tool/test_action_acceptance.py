import unittest

from ml_workspace.datasets.action_acceptance import summarize


class ActionAcceptanceTest(unittest.TestCase):
    def setUp(self):
        fragment = {'page_id': 'page'}
        self.approved = {
            'units': [
                dict(id='seen', fragments=[fragment], joins=[], source_rows=['S1']),
                dict(id='gap', fragments=[fragment, fragment],
                     joins=[{'state': 'unobserved_gap'}], source_rows=['S2', 'S3']),
            ],
            'pages': {'page': {'objects': [{'id': 'target'}]}},
        }
        self.intent = {'actions': [
            dict(action='seen', source_rows=['S1'], status='complete_observed_path',
                 runtime_is_erase=False),
            dict(action='gap', status='incomplete_observed_path'),
        ]}
        self.metrics = {'objects': [
            dict(unit=action, page_id='page', object_id='target',
                 training_label='delete_whole', outcomes={'candidate': 'full'})
            for action in ('seen', 'gap')
        ]}

    def test_forced_erase_does_not_count_as_live_success(self):
        r = summarize(self.approved, self.intent, self.metrics)
        self.assertEqual(r['continuous']['whole_target_actions_clean'], 0)
        self.assertEqual(r['continuous']['whole_objects_full'], 0)
        self.assertEqual(r['observed_fragments_only']['whole_target_actions_clean'], 1)
        self.assertIsNone(r['observed_fragments_only']['standard_gate_hits'])
        self.assertEqual(r['continuous']['circle_error_score']['inside_misses'], 1)
        self.assertEqual(r['observed_fragments_only']['circle_error_score']['inside_misses'], 0)

    def test_exterior_error_has_equal_cost_without_a_veto(self):
        self.approved['pages']['page']['objects'].append({'id': 'outside'})
        for unit in ('seen', 'gap'):
            self.metrics['objects'].append(dict(
                unit=unit, page_id='page', object_id='outside',
                training_label='protect', outcomes={'candidate': 'full'}))
        self.intent['actions'][0]['runtime_is_erase'] = True
        result = summarize(self.approved, self.intent, self.metrics)
        score = result['continuous']['circle_error_score']
        self.assertEqual((score['inside_misses'], score['outside_false_deletions'],
                          score['total_errors']), (0, 1, 1))
        self.assertFalse(result['evaluation_policy']['outside_false_delete_veto'])

    def test_untriggered_intent_does_not_inherit_forced_exterior_damage(self):
        self.approved['pages']['page']['objects'].append({'id': 'outside'})
        for unit in ('seen', 'gap'):
            self.metrics['objects'].append(dict(
                unit=unit, page_id='page', object_id='outside',
                training_label='protect', outcomes={'candidate': 'full'}))
        result = summarize(self.approved, self.intent, self.metrics)
        self.assertEqual(result['continuous']['circle_error_score']['total_errors'], 1)
        self.assertEqual(result['continuous']['circle_error_score']['outside_false_deletions'], 0)

    def test_crossing_stroke_score_uses_the_actual_intent_gate(self):
        for row in self.metrics['objects']:
            row.update(training_label='delete_inside_only',
                       original=dict(inside=10., outside=10., dot_inside=False),
                       candidate=dict(inside=0., outside=0., dot_inside=False))
        result = summarize(self.approved, self.intent, self.metrics)
        live = result['continuous']['circle_error_score']
        forced = result['observed_fragments_only']['circle_error_score']
        self.assertEqual((live['inside_misses'], live['outside_false_deletions']), (1, 0))
        self.assertEqual((forced['inside_misses'], forced['outside_false_deletions']), (0, 1))

    def test_incomplete_path_cannot_be_claimed_as_continuous(self):
        self.intent['actions'][1]['status'] = 'complete_observed_path'
        with self.assertRaisesRegex(ValueError, 'mislabeled'):
            summarize(self.approved, self.intent, self.metrics)

    def test_missing_scored_object_fails_closed(self):
        self.approved['pages']['page']['objects'].append({'id': 'unscored'})
        with self.assertRaisesRegex(ValueError, 'inventory'):
            summarize(self.approved, self.intent, self.metrics)


if __name__ == '__main__':
    unittest.main()
