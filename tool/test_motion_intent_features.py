"""Tiny fixtures for denominator preservation; no corpus extraction or fitting."""
from copy import deepcopy
import unittest
from types import SimpleNamespace
from unittest.mock import patch

from ml_workspace.research.motion_geometry import FEATURE_NAMES, VERSION
from ml_workspace.research.motion_intent_features import append_motion, recover_paths


class MotionIntentFeaturesTest(unittest.TestCase):
    def fixture(self):
        rows = [dict(id='action', population='primary_p1', group='B1', label=1,
                     observed_continuous=True, fit_allowed=True, reserved_test_group=False),
                dict(id='gap', population='primary_p1', group='B1', label=1,
                     observed_continuous=False, fit_allowed=False, reserved_test_group=False),
                dict(id='normal', population='normal', group='B4', label=0,
                     observed_continuous=True, fit_allowed=False, reserved_test_group=True),
                dict(id='secondary', population='diagnostic_p2', group='B2', label=1,
                     observed_continuous=True, fit_allowed=False, reserved_test_group=False),
                dict(id='dot', population='normal', group='B2', label=0,
                     observed_continuous=True, fit_allowed=True, reserved_test_group=False)]
        for row in rows:
            row['values'] = list(range(55))
        data = dict(feature_names=[f'base{i}' for i in range(55)], rows=rows,
                    protocol={'reserved_test_groups': ['B4', 'B5', 'B6']}, counts={'unchanged': 5})
        zigzag = [[i*4, 10*(i % 2)] for i in range(9)]
        return data, dict(action=zigzag, gap=None, normal=[[0, 0], [1, 0]], secondary=zigzag, dot=[[0, 0]])

    def test_append_preserves_base_roles_and_denominator(self):
        data, paths = self.fixture()
        original = deepcopy(data)
        result = append_motion(data, paths)
        self.assertEqual(data, original)
        self.assertEqual(result['motion_version'], VERSION)
        self.assertEqual(result['feature_names'][55:], list(FEATURE_NAMES))
        self.assertEqual(len(result['rows']), len(data['rows']))
        for old, new in zip(data['rows'], result['rows']):
            self.assertEqual(new['values'][:55], old['values'])
            for key in old:
                if key != 'values':
                    self.assertEqual(new[key], old[key])
        self.assertEqual(result['rows'][1]['values'][55:], [None]*6)
        self.assertEqual(result['rows'][-1]['motion_missing_reason'], 'invalid_or_collapsed_geometry')

    def test_missing_continuous_path_is_not_silently_dropped(self):
        data, paths = self.fixture()
        paths['action'] = None
        with self.assertRaisesRegex(ValueError, 'lost its observed trajectory'):
            append_motion(data, paths)

    def test_discontinuous_actions_cannot_gain_connectors(self):
        data, paths = self.fixture()
        paths['gap'] = [[0, 0], [1, 1]]
        with self.assertRaisesRegex(ValueError, 'invented path'):
            append_motion(data, paths)

    def test_observation_membership_and_base_width_are_fixed(self):
        data, paths = self.fixture()
        del paths['secondary']
        with self.assertRaisesRegex(ValueError, 'exactly once'):
            append_motion(data, paths)
        data, paths = self.fixture()
        data['rows'][0]['values'].pop()
        with self.assertRaisesRegex(ValueError, 'row width changed'):
            append_motion(data, paths)

    def recovery_fixture(self):
        data = dict(approved_dataset='approved', source=dict(manifest='manifest', normal='normal'), rows=[
            dict(id='action', source_row='P1', group='B1', label=1, population='primary_p1', observed_continuous=True),
            dict(id='normal', source_row='normal', group='B4', label=0, population='normal', observed_continuous=True)])
        units = [dict(id='action', source_rows=['P1'], joins=[], fragments=[{'points': [[0, 0], [1, 1]]}])]
        sources = [dict(row_id='P1', book_group='B1', label=1, points=[[0, 0], [1, 1]]),
                   dict(row_id='normal', book_group='B4', label=0, points=[[2, 0], [2, 1]],
                        context={'context_stroke_count': 4})]
        normal = {'page': {'samples': [dict(id='normal', pts=[[2, 0], [2, 1]], prefix=4)]}}
        return data, units, sources, normal

    def recover_mock(self, data, units, sources, normal):
        module = 'ml_workspace.research.motion_intent_features'
        with patch(module+'.load_ready', return_value={'units': units}), \
                patch(module+'.load_study', return_value=SimpleNamespace(rows=sources)), \
                patch(module+'.read', return_value=normal):
            return recover_paths(data)

    def test_recovery_uses_approved_action_and_same_normal_prefix(self):
        data, units, sources, normal = self.recovery_fixture()
        result = self.recover_mock(data, units, sources, normal)
        self.assertEqual(result['action'], units[0]['fragments'][0]['points'])
        self.assertEqual(result['normal'], sources[1]['points'])

    def test_changed_approved_geometry_cannot_reuse_frozen_base(self):
        data, units, sources, normal = self.recovery_fixture()
        units[0]['fragments'][0]['points'][-1][0] += .1
        with self.assertRaisesRegex(ValueError, 'frozen source row'):
            self.recover_mock(data, units, sources, normal)

    def test_changed_normal_prefix_is_not_accepted_as_same_source(self):
        data, units, sources, normal = self.recovery_fixture()
        normal['page']['samples'][0]['prefix'] += 1
        with self.assertRaisesRegex(ValueError, 'prefix changed'):
            self.recover_mock(data, units, sources, normal)


if __name__ == '__main__':
    unittest.main()
