import unittest

from ml_workspace.research.reserved_range_audit import bind_replay, score_triggers


class ReservedRangeAuditTest(unittest.TestCase):
    def test_replay_cannot_omit_a_body_object(self):
        fixture = dict(pages={'B4:0': {'objects': [{'id': 'one'}, {'id': 'two'}]}},
                       units=[dict(id='red', group='B4')])
        replay = dict(candidate_universe='all_original_body_objects_on_the_page',
                      original_geometry={}, observations=[dict(
                          id='red', page_key='B4:0', objects=[dict(object_id='one')])])
        with self.assertRaisesRegex(ValueError, 'omitted or duplicated'):
            bind_replay(fixture, replay)

    def test_all_objects_are_bound_without_legacy_csv_labels(self):
        fixture = dict(pages={'B4:0': {'objects': [{'id': 'one'}, {'id': 'two'}]}},
                       units=[dict(id='red', group='B4')])
        objects = [dict(object_id=i, geometry_key=i, status='unchanged') for i in ('one', 'two')]
        replay = dict(candidate_universe='all_original_body_objects_on_the_page',
                      original_geometry={}, observations=[dict(id='red', page_key='B4:0', objects=objects)])
        bound = bind_replay(fixture, replay)
        self.assertEqual(len(bound['units'][0]['objects']), 2)
        self.assertTrue(all(o['truth'] == 'unreviewed' for o in bound['units'][0]['objects']))

    def test_missing_trigger_keeps_targets_and_protected_objects(self):
        unit = {'scope_state': 'single_scope_reference'}
        conditional = {'objects': [
            dict(training_label='delete_whole', outcomes={'candidate': 'full'}),
            dict(training_label='protect', outcomes={'candidate': 'partial'})]}
        result = score_triggers(unit, conditional, False)
        self.assertEqual(result['target_residual_pairs'], 1)
        self.assertEqual(result['protected_changed_pairs'], 0)
        self.assertEqual(result['geometry_complete_units'], 0)

    def test_changed_unreviewed_boundary_is_not_counted_as_success(self):
        unit = {'scope_state': 'single_scope_reference'}
        conditional = {'objects': [
            dict(training_label='delete_whole', outcomes={'candidate': 'full'}),
            dict(training_label=None, outcomes={'candidate': 'partial'})]}
        result = score_triggers(unit, conditional, True)
        self.assertEqual(result['boundary_changed_pairs'], 1)
        self.assertEqual(result['geometry_complete_units'], 0)

    def test_no_provable_target_does_not_pass_vacuously(self):
        unit = {'scope_state': 'single_scope_reference'}
        conditional = {'objects': [dict(training_label='protect', outcomes={'candidate': 'unchanged'})]}
        result = score_triggers(unit, conditional, True)
        self.assertEqual(result['no_provable_target_units'], 1)
        self.assertEqual(result['geometry_complete_units'], 0)

    def test_missing_scope_stays_in_denominator(self):
        result = score_triggers({'scope_state': 'no_scope_reference'}, {'objects': []}, True)
        self.assertEqual(result['units'], 1)
        self.assertEqual(result['unresolved_scope_units'], 1)
        self.assertEqual(result['geometry_complete_units'], 0)


if __name__ == '__main__':
    unittest.main()
