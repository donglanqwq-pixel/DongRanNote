"""Check feature recipes using arrays only; no model fitting."""
import unittest

import numpy as np

from ml_workspace.research.motion_geometry import FEATURE_NAMES, VERSION
from ml_workspace.research.body_repeat_geometry import FEATURE_NAMES as REPEAT_NAMES, VERSION as REPEAT_VERSION
from ml_workspace.training.train_action_intent import feature_variants, validate_feature_layout, variant_feature_names


class MotionIntentVariantsTest(unittest.TestCase):
    def fixture(self, motion=False):
        data = dict(feature_names=[f'base{i}' for i in range(55)],
                    rows=[dict(values=list(range(55)))])
        if motion:
            data['feature_names'] += list(FEATURE_NAMES)
            data['motion_version'] = VERSION
            data['rows'][0]['values'] += list(range(100, 106))
        return data

    def test_old_input_keeps_all_three_old_recipes(self):
        variants = feature_variants(self.fixture())
        self.assertEqual(list(variants), ['frozen45', 'duplicate55_control', 'corrected_grid55'])
        np.testing.assert_array_equal(variants['corrected_grid55'], [list(range(55))])
        np.testing.assert_array_equal(variants['duplicate55_control'], [list(range(45))+list(range(10))])

    def test_motion_and_equal_dimension_control_preserve_base(self):
        variants = feature_variants(self.fixture(True), ['motion61', 'duplicate61_control'])
        self.assertEqual(list(variants), ['motion61', 'duplicate61_control'])
        for values in variants.values():
            self.assertEqual(values.shape, (1, 61))
            np.testing.assert_array_equal(values[:, :55], [list(range(55))])
        np.testing.assert_array_equal(variants['duplicate61_control'][:, 55:], [list(range(6))])

    def test_unknown_version_or_reordered_addition_is_rejected(self):
        data = self.fixture(True)
        data['motion_version'] = 'unknown'
        with self.assertRaises(ValueError):
            validate_feature_layout(data)
        data = self.fixture(True)
        data['feature_names'][-1], data['feature_names'][-2] = data['feature_names'][-2], data['feature_names'][-1]
        with self.assertRaises(ValueError):
            validate_feature_layout(data)

    def test_variant_selection_cannot_create_a_missing_recipe(self):
        for selected in ([], ['motion61'], ['frozen45', 'frozen45']):
            with self.assertRaisesRegex(ValueError, 'distinct available'):
                feature_variants(self.fixture(), selected)

    def test_body_repeat_extension_keeps_the_same_dimension_control(self):
        data = self.fixture()
        data['feature_names'] += list(REPEAT_NAMES)
        data['body_repeat_version'] = REPEAT_VERSION
        data['rows'][0]['values'] += list(range(100, 106))
        variants = feature_variants(data, ['body_repeat61', 'duplicate61_control'])
        np.testing.assert_array_equal(variants['body_repeat61'][:, 55:], [list(range(100, 106))])
        np.testing.assert_array_equal(variants['duplicate61_control'][:, 55:], [list(range(6))])
        runtime = feature_variants(data, ['runtime_core6', 'duplicate_runtime12_control', 'body_repeat_runtime12'])
        self.assertEqual(runtime['runtime_core6'].shape, (1, 6))
        np.testing.assert_array_equal(runtime['body_repeat_runtime12'], [list(range(6))+list(range(100, 106))])
        np.testing.assert_array_equal(runtime['duplicate_runtime12_control'], [list(range(6))*2])
        self.assertEqual(variant_feature_names(data, 'body_repeat_runtime12'),
                         data['feature_names'][:6]+list(REPEAT_NAMES))
        self.assertEqual(variant_feature_names(data, 'duplicate_runtime12_control'),
                         data['feature_names'][:6]+['duplicate_'+n for n in data['feature_names'][:6]])
        data['motion_version'] = VERSION
        with self.assertRaises(ValueError):
            validate_feature_layout(data)


if __name__ == '__main__':
    unittest.main()
