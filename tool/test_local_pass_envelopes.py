import unittest
import numpy as np
from ml_workspace.research.local_pass_envelopes import LocalPassEnvelopes


class LocalEnvelopeTests(unittest.TestCase):
    path = np.array([[0, 0], [100, 0], [0, 10], [100, 20], [0, 30],
                     [60, 40], [0, 50], [60, 60]], float)
    def test_notch_without_losing_between_pass_interior(self):
        model = LocalPassEnvelopes(self.path, 5)
        outside = model.measure([[80, 33], [82, 34]])
        inside = model.measure([[25, 42], [35, 42]])
        self.assertTrue(outside['global_center'])
        self.assertFalse(outside['local_center'])
        self.assertEqual(outside['local_interior_arc_ratio'], 0)
        self.assertTrue(inside['local_center'])
        self.assertAlmostEqual(inside['local_interior_arc_ratio'], 1)

    def test_same_polyline_subdivision_and_duplicates(self):
        body = np.array([[80, 33], [20, 40], [30, 42]])
        def subdivide(path):
            return np.array([a+(b-a)*t for a,b in zip(path[:-1],path[1:])
                             for t in (0, .1, .4, .7, 1, 1)])
        expected = LocalPassEnvelopes(self.path, 5).measure(body)
        actual = LocalPassEnvelopes(subdivide(self.path), 5).measure(subdivide(body))
        for key in expected:
            self.assertAlmostEqual(expected[key], actual[key], places=9)

    def test_rigid_transform_and_scale(self):
        body = np.array([[80, 33], [20, 40], [30, 42]])
        expected = LocalPassEnvelopes(self.path, 5).measure(body)
        for angle, scale in ((.37,.2),(1.8,7),(3.1,100)):
            rotation = np.array([[np.cos(angle),-np.sin(angle)],
                                 [np.sin(angle),np.cos(angle)]])
            transform = lambda p: p @ rotation * scale + [1700,-900]
            actual = LocalPassEnvelopes(transform(self.path),5*scale).measure(transform(body))
            for key in expected:
                self.assertAlmostEqual(expected[key],actual[key],places=8)

    def test_degenerate_and_unknown_are_not_empty_context(self):
        for path in ([[0,0]], [[0,0],[float('nan'),1]]):
            with self.assertRaises(ValueError): LocalPassEnvelopes(path,5)
        with self.assertRaises(ValueError): LocalPassEnvelopes(self.path,0)


if __name__ == '__main__': unittest.main()
