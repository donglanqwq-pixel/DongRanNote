"""Same crossing count, different gesture return structure."""
import unittest
import numpy as np

from ml_workspace.research.body_contacts import prepare_body
from ml_workspace.research.body_repeat_geometry import extract_body_repeat
from ml_workspace.research.body_return_geometry import extract_body_returns


class BodyReturnTests(unittest.TestCase):
    def setUp(self):
        self.sweep = np.array([[-10, -4], [10, -2], [-10, 0], [10, 2], [-10, 4]], float)
        self.body = np.array([[0, -8], [0, 8]], float)

    def test_wiggly_body_is_not_repeated_gesture_return(self):
        line = np.array([[-7, 0], [7, 0]], float)
        wiggly = np.array([[-6, -2], [-3, 2], [0, -2], [3, 2], [6, -2]], float)
        sweep_bodies, line_bodies = [prepare_body(self.body)], [prepare_body(wiggly)]
        self.assertEqual(extract_body_repeat(self.sweep, sweep_bodies)['body_repeat_max_crossings'], 4)
        self.assertEqual(extract_body_repeat(line, line_bodies)['body_repeat_max_crossings'], 4)
        returning = extract_body_returns(self.sweep, sweep_bodies)
        passing = extract_body_returns(line, line_bodies)
        self.assertGreater(returning['body_return_max_opposition'], 2.8)
        self.assertGreater(returning['body_return_max_detour'], 2.5)
        self.assertAlmostEqual(passing['body_return_max_opposition'], 0)
        self.assertAlmostEqual(passing['body_return_max_detour'], 0)

    def test_sampling_and_rigid_similarity_invariance(self):
        expected = extract_body_returns(self.sweep, [prepare_body(self.body)])
        for factor in (1, 3, 24):
            p = np.vstack([a+(b-a)*j/factor for a,b in zip(self.sweep[:-1],self.sweep[1:])
                           for j in range(factor)] + [self.sweep[-1]])
            p = np.repeat(p, 2, axis=0)
            for angle in (0, .51, 1.8):
                rotation = np.array([[np.cos(angle),-np.sin(angle)],[np.sin(angle),np.cos(angle)]])
                for scale in (.1, 9):
                    body = self.body@rotation.T*scale+[240,-38]
                    actual = extract_body_returns(p@rotation.T*scale+[240,-38], [prepare_body(body)])
                    for name in expected:
                        self.assertAlmostEqual(actual[name], expected[name], places=7)

    def test_empty_known_context_and_unknown_context_differ(self):
        self.assertTrue(all(v == 0 for v in extract_body_returns(self.sweep, []).values()))
        with self.assertRaises(ValueError):
            extract_body_returns(self.sweep, None)
        self.assertIsNone(extract_body_returns([[0,0]], []))


if __name__ == '__main__':
    unittest.main()
