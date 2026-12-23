"""Check six-book role changes without fitting private data or changing models."""
from copy import deepcopy
import unittest

from ml_workspace.research.body_repeat_geometry import FEATURE_NAMES, VERSION
from ml_workspace.training.six_book_intent import PROTOCOL, add_motion, add_returns, assemble, fold_indices
from ml_workspace.research.body_return_geometry import FEATURE_NAMES as RETURN_NAMES, VERSION as RETURN_VERSION


class SixBookIntentTests(unittest.TestCase):
    def setUp(self):
        self.policy = dict(protocol=PROTOCOL, primary='p1',
            standard_training_groups=[f'B{i}' for i in range(1, 7)],
            diagnostic=dict(participant='p2', fit_allowed=False, threshold_selection_allowed=False))
        names = [f'old_{i}' for i in range(55)] + list(FEATURE_NAMES)
        self.old = dict(feature_names=names, body_repeat_version=VERSION, rows=[])
        self.new = dict(feature_names=names, body_repeat_version=VERSION, rows=[])
        for i, group in enumerate(self.policy['standard_training_groups']):
            row = dict(id=f'N{i}', group=group, label=0, population='normal',
                observed_continuous=True, fit_allowed=i < 3, reserved_test_group=i >= 3,
                runtime_eligible=True, values=[float(j) for j in range(61)])
            self.old['rows'].append(row)
            if i >= 3:
                self.new['rows'].append(dict(row, id=f'R{i}', label=1,
                    population='reserved_p1_red_observation'))
        self.old['rows'] += [dict(self.old['rows'][0], id='action', label=1, population='primary_p1'),
            dict(self.old['rows'][0], id='gap', label=1, population='primary_p1',
                 observed_continuous=False, fit_allowed=False),
            dict(self.old['rows'][0], id='diagnostic', label=1, population='diagnostic_p2', fit_allowed=False)]

    def test_all_six_fit_but_gaps_and_diagnostics_do_not(self):
        before = deepcopy((self.old, self.new))
        result = assemble(self.old, self.new, self.policy)
        self.assertEqual(before, (self.old, self.new))
        self.assertEqual(len(result['rows']), 12)
        self.assertEqual(result['unresolved_primary'], 1)
        for row in result['rows']:
            self.assertFalse(row['reserved_test_group'])
            self.assertEqual(row['fit_allowed'], row['id'] not in ('gap', 'diagnostic'))
            self.assertEqual(row['values'], list(map(float, range(6))) + list(map(float, range(55, 61))))

    def test_outer_book_never_enters_inner_training_or_calibration(self):
        data = assemble(self.old, self.new, self.policy)
        rows, groups = data['rows'], self.policy['standard_training_groups']
        for outer in groups:
            train, inner = fold_indices(rows, groups, outer)
            self.assertNotIn(outer, {rows[i]['group'] for i in train})
            for held, indices, calibration in inner:
                self.assertFalse({outer, held} & {rows[i]['group'] for i in indices})
                self.assertEqual({rows[i]['group'] for i in calibration}, {held})
                self.assertTrue(all(rows[i]['population'] == 'normal' for i in calibration))
                self.assertTrue(all(rows[i]['id'] not in ('gap', 'diagnostic') for i in indices))

    def test_duplicate_identity_and_changed_source_label_rejected(self):
        self.new['rows'][0]['id'] = self.old['rows'][0]['id']
        with self.assertRaisesRegex(ValueError, 'Repeated'):
            assemble(self.old, self.new, self.policy)
        self.new['rows'][0]['id'] = 'unique'
        self.new['rows'][0]['label'] = 0
        with self.assertRaisesRegex(ValueError, 'standard red'):
            assemble(self.old, self.new, self.policy)

    def test_diagnostics_cannot_be_enabled_by_policy(self):
        self.policy['diagnostic']['fit_allowed'] = True
        with self.assertRaisesRegex(ValueError, 'diagnostic-only'):
            assemble(self.old, self.new, self.policy)

    def test_extensions_preserve_roles_and_reject_unexamined_combinations(self):
        data = assemble(self.old, self.new, self.policy)
        raw = dict(rows=[dict(id=r['id'], population=('reserved_p1_red_observation'
            if r['population']=='standard_p1_observation' else r['population']),
            expected_values=r['values'], points=None if r['id']=='gap' else [[0.,0.],[3.,1.],[1.,2.]])
            for r in data['rows']])
        motion = add_motion(data, raw)
        control = add_motion(data, raw, control=True)
        for original, actual, duplicate in zip(data['rows'], motion['rows'], control['rows']):
            self.assertEqual(actual['values'][:6]+actual['values'][12:], original['values'])
            self.assertEqual(duplicate['values'][6:12], original['values'][:6])
            self.assertEqual(actual['fit_allowed'], original['fit_allowed'])
        returns = dict(version=RETURN_VERSION, feature_names=list(RETURN_NAMES),
            rows=[dict(id=r['id'], population=s['population'], values=[0.]*4)
                  for r,s in zip(data['rows'],raw['rows'])])
        extra = add_returns(data, returns)
        self.assertEqual(extra['feature_names'][:12], data['feature_names'])
        self.assertTrue(all(len(r['values'])==16 for r in extra['rows']))
        with self.assertRaisesRegex(ValueError, 'twelve-column'):
            add_returns(motion, returns)


if __name__ == '__main__':
    unittest.main()
