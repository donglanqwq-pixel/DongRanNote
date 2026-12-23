"""Effect calibration must preserve every normal identity and basic input gate."""
from copy import deepcopy
import unittest

from ml_workspace.training.calibrate_intent_effect import effect_index, margin_threshold


class EffectCalibrationTests(unittest.TestCase):
    def setUp(self):
        self.data = dict(rows=[dict(id='N1',population='normal',runtime_eligible=True),
                              dict(id='N2',population='normal',runtime_eligible=False)])
        self.effect = dict(role='fixed_executor_normal_prefix_effect_not_model_predictions',
            prefix_policy='before current stroke only', rows=[
                dict(id='N1',eligible=True,would_edit=True,aborted=False),
                dict(id='N2',eligible=False,would_edit=False,aborted=False)])

    def test_nonediting_rows_stay_in_complete_denominator(self):
        before = deepcopy(self.effect)
        result = effect_index(self.data, self.effect)
        self.assertEqual(set(result), {'N1','N2'})
        self.assertEqual(self.effect,before)

    def test_standard_margin_preserves_the_calibration_positive_gap(self):
        floor, middle = margin_threshold([.2,.4],[.1,.4,.6,.8])
        self.assertEqual(floor,.4)
        self.assertEqual(middle,.5)
        self.assertFalse(.4>floor)
        self.assertTrue(.6>middle)
        self.assertEqual(margin_threshold([.9],[.1,.5]),(.9,1.))
        self.assertEqual(margin_threshold([], [.5]),(1.,1.))

    def test_missing_or_duplicate_normal_cannot_change_calibration_population(self):
        self.effect['rows'].pop()
        with self.assertRaisesRegex(ValueError,'complete source denominator'):
            effect_index(self.data,self.effect)
        self.effect['rows'].append(deepcopy(self.effect['rows'][0]))
        with self.assertRaisesRegex(ValueError,'complete source denominator'):
            effect_index(self.data,self.effect)

    def test_effects_cannot_bypass_eligibility(self):
        self.effect['rows'][1]['eligible']=True
        with self.assertRaisesRegex(ValueError,'eligibility differs'):
            effect_index(self.data,self.effect)
        self.effect['rows'][1]['eligible']=False
        self.effect['rows'][1]['would_edit']=True
        with self.assertRaisesRegex(ValueError,'Ineligible'):
            effect_index(self.data,self.effect)


if __name__ == '__main__':
    unittest.main()
