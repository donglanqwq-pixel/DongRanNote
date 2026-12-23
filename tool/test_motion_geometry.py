"""Small numerical checks; no corpus extraction, fitting or native build."""
import unittest

import numpy as np

from ml_workspace.research.motion_geometry import FEATURE_NAMES, extract_motion


def subdivide(points, factor):
    return np.vstack([a+(b-a)*j/factor for a, b in zip(points[:-1], points[1:])
                      for j in range(factor)] + [points[-1]])


class MotionGeometryTest(unittest.TestCase):
    def setUp(self):
        self.points = np.array([[0 if i % 2 else 20, 4*i] for i in range(13)], float)

    def assert_same(self, actual, expected):
        self.assertIsNotNone(actual)
        self.assertEqual(tuple(actual), FEATURE_NAMES)
        for key in FEATURE_NAMES:
            if expected[key] is None:
                self.assertIsNone(actual[key])
            else:
                self.assertAlmostEqual(actual[key], expected[key], places=8)

    def test_collinear_subdivision_and_duplicate_samples(self):
        expected = extract_motion(self.points)
        for factor in (1, 4, 32):
            self.assert_same(extract_motion(subdivide(self.points, factor)), expected)
        self.assert_same(extract_motion(np.repeat(self.points, 4, axis=0)), expected)

    def test_translation_rotation_and_uniform_scale(self):
        expected = extract_motion(self.points)
        for angle in (.23, 1.37, -2.4):
            rotation = np.array([[np.cos(angle), -np.sin(angle)],
                                 [np.sin(angle), np.cos(angle)]])
            for scale in (.2, 7):
                self.assert_same(extract_motion(self.points @ rotation.T*scale+[431, -72]), expected)

    def test_sweeping_axis_is_not_the_spatial_drift_axis(self):
        result = extract_motion(self.points)
        self.assertGreater(result['motion_axial_concentration'], .8)
        self.assertLess(result['motion_spatial_axis_alignment'], .05)
        self.assertGreaterEqual(result['motion_reversals'], 10)

    def test_straight_line_is_valid_without_invented_turn_variation(self):
        result = extract_motion([[0, 0], [10, 0]])
        self.assertAlmostEqual(result['motion_axial_concentration'], 1.)
        self.assertAlmostEqual(result['motion_travel_over_span'], 1.)
        self.assertEqual(result['motion_reversals'], 0.)
        self.assertIsNone(result['motion_turn_amplitude_cv'])
        self.assertIsNone(result['motion_turn_spacing_cv'])
        self.assertAlmostEqual(result['motion_spatial_axis_alignment'], 1.)

    def test_isotropic_motion_has_no_arbitrary_axis(self):
        angles = np.linspace(0, 2*np.pi, 128)
        result = extract_motion(np.column_stack([np.cos(angles), np.sin(angles)]))
        self.assertLess(result['motion_axial_concentration'], 1e-10)
        self.assertTrue(all(result[key] is None for key in FEATURE_NAMES[1:]))

    def test_invalid_path_is_not_a_zero_feature_vector(self):
        for points in ([], [[0, 0]], [[0, 0], [0, 0]], [[0, 0], [np.nan, 1]], [[1, 2, 3]]):
            self.assertIsNone(extract_motion(points))


if __name__ == '__main__':
    unittest.main()
