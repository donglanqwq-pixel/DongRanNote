import unittest

import numpy as np

from ml_workspace.research.body_contacts import prepare_body
from ml_workspace.research.body_repeat_geometry import FEATURE_NAMES, extract_body_repeat


class BodyRepeatGeometryTest(unittest.TestCase):
    def setUp(self):
        self.gesture = np.array([[0, -2], [4, 2], [8, -2], [12, 2], [16, -2]], float)
        self.body = np.array([[-2, 0], [20, 0]], float)

    def measure(self, gesture=None, bodies=None):
        return extract_body_repeat(self.gesture if gesture is None else gesture,
                                   [prepare_body(self.body)] if bodies is None else bodies)

    def test_repeated_crossings_are_not_many_single_contacts(self):
        one = self.measure()
        separate = self.measure(bodies=[prepare_body([[x-1, 0], [x+1, 0]]) for x in (2, 6, 10, 14)])
        self.assertEqual(tuple(one), FEATURE_NAMES)
        self.assertEqual(one['body_repeat_max_crossings'], 4)
        self.assertEqual(one['body_repeat_multi_object_fraction'], 1)
        self.assertEqual(one['body_repeat_redundant_fraction'], .75)
        self.assertEqual(one['body_repeat_fourfold_object_count'], 1)
        self.assertEqual(separate['body_repeat_max_crossings'], 1)
        self.assertEqual(separate['body_repeat_multi_object_fraction'], 0)

    def test_rigid_transform_and_uniform_scale(self):
        expected = self.measure()
        for angle in (.23, 1.37, -2.4):
            rotation = np.array([[np.cos(angle), -np.sin(angle)], [np.sin(angle), np.cos(angle)]])
            for scale in (.2, 7):
                change = lambda path: path @ rotation.T*scale+[431, -72]
                actual = self.measure(change(self.gesture), [prepare_body(change(self.body))])
                np.testing.assert_allclose(list(actual.values()), list(expected.values()), atol=1e-8, rtol=1e-8)

    def test_duplicate_and_collinear_samples_do_not_invent_contacts(self):
        dense = np.vstack([a+(b-a)*t/32 for a, b in zip(self.gesture[:-1], self.gesture[1:])
                           for t in range(32)] + [self.gesture[-1]])
        expected = self.measure()
        for path in (dense, np.repeat(self.gesture, 4, axis=0)):
            np.testing.assert_allclose(list(self.measure(path).values()), list(expected.values()), atol=1e-8, rtol=1e-8)

    def test_known_empty_context_is_not_unresolved_context(self):
        result = self.measure(bodies=[])
        self.assertEqual(list(result.values())[:4], [0, 0, 0, 0])
        self.assertIsNone(result['body_repeat_crossing_dispersion'])
        self.assertIsNone(result['body_repeat_crossing_center_offset'])
        with self.assertRaisesRegex(ValueError, 'Unresolved'):
            extract_body_repeat(self.gesture, None)

    def test_open_endpoint_touch_does_not_count_as_crossing(self):
        result = self.measure([[0, 0], [1, 0]], [prepare_body([[1, -1], [1, 1]])])
        self.assertEqual(result['body_repeat_max_crossings'], 0)

    def test_invalid_gesture_keeps_missing_state(self):
        for points in ([], [[0, 0]], [[0, 0], [0, 0]], [[0, 0], [np.nan, 1]]):
            self.assertIsNone(self.measure(points))


if __name__ == '__main__':
    unittest.main()
