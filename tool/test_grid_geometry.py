"""Regression for the recovered continuation's sampling-density defect."""
import unittest

import numpy as np

from ml_workspace.research.grid_geometry import FEATURE_NAMES, extract_grid


def subdivide(points, factor):
    return np.vstack([a+(b-a)*j/factor for a, b in zip(points[:-1], points[1:])
                      for j in range(factor)] + [points[-1]])


class GridGeometryTest(unittest.TestCase):
    def setUp(self):
        self.points = np.array([[4*i, 10 if i % 2 else 0] for i in range(9)], float)

    def assert_same(self, actual, expected):
        self.assertIsNotNone(actual)
        np.testing.assert_allclose(list(actual.values()), list(expected.values()),
                                   atol=1e-8, rtol=1e-8)

    def test_collinear_subdivision_keeps_features(self):
        expected = extract_grid(self.points, 16)
        for factor in (1, 4, 64):
            self.assert_same(extract_grid(subdivide(self.points, factor), 16), expected)

    def test_rigid_motion_and_uniform_scale(self):
        expected = extract_grid(self.points, 16)
        for angle in (.23, 1.37, -2.4):
            rotation = np.array([[np.cos(angle), -np.sin(angle)],
                                 [np.sin(angle), np.cos(angle)]])
            for scale in (.2, 7):
                changed = self.points @ rotation.T * scale + [431, -72]
                self.assert_same(extract_grid(changed, 16*scale), expected)

    def test_duplicate_points_are_not_visits(self):
        self.assert_same(extract_grid(np.repeat(self.points, 5, axis=0), 16),
                         extract_grid(self.points, 16))

    def test_missing_geometry_is_not_zero_features(self):
        for points in ([], [[0, 0]], [[0, 0], [0, 0]], [[0, 0], [np.nan, 1]], [[1, 2, 3]]):
            self.assertIsNone(extract_grid(points, 16))
        for height in (0, -1, np.nan, np.inf, None):
            self.assertIsNone(extract_grid(self.points, height))

    def test_two_points_and_fraction_ranges(self):
        for points in (self.points, np.array([[0, 0], [10, 0]], float)):
            result = extract_grid(points, 16)
            self.assertEqual(tuple(result), FEATURE_NAMES)
            for name, value in result.items():
                self.assertTrue(np.isfinite(value))
                if name not in ('grid_max_cell_visits', 'turn_abs_sum_per_local_height'):
                    self.assertGreaterEqual(value, -1e-12)
                    self.assertLessEqual(value, 1+1e-12)


if __name__ == '__main__':
    unittest.main()
