"""Synthetic contact geometry tests; no manuscript or classifier scores."""
from pathlib import Path
import sys
import unittest
import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from ml_workspace.research.body_contacts import extract_contacts, prepare_body, FEATURE_NAMES


class BodyContactsTest(unittest.TestCase):
    def test_empty_context_is_observed_zero_not_missing(self):
        values = extract_contacts([[0, 0], [10, 0]], [])
        self.assertIsNone(values['nearest_body_gap_over_extent'])
        self.assertTrue(all(v == 0 for k,v in values.items() if k != 'nearest_body_gap_over_extent'))
        self.assertIsNone(extract_contacts([[0, 0], [0, 0]], []))

    def test_one_dot_remains_a_valid_contact(self):
        values = extract_contacts([[-1, 0], [1, 0]], [prepare_body([[0, 0]])])
        self.assertEqual(values['touched_body_objects'], 1)
        self.assertEqual(values['touched_body_dots'], 1)
        self.assertEqual(values['body_crossings'], 0)
        self.assertEqual(values['nearest_body_gap_over_extent'], 0)
        self.assertGreater(values['gesture_body_contact_fraction'], 0)
        self.assertEqual(values['body_covered_fraction'], 0)

    def test_transverse_crossing_vs_touch_and_parallel_contact(self):
        gesture = [[-1, 0], [1, 0]]
        cross = extract_contacts(gesture, [prepare_body([[0, -1], [0, 1]])])
        self.assertEqual(cross['body_crossings'], 1)
        tangent = extract_contacts(gesture, [prepare_body([[-.5, 1], [0, 0], [.5, 1]])])
        # Resampling can bridge the tangent corner but cannot create a transverse crossing.
        self.assertEqual(tangent['body_crossings'], 0)
        parallel = extract_contacts(gesture, [prepare_body([[-1, .02], [1, .02]])])
        self.assertEqual(parallel['body_crossings'], 0)
        self.assertEqual(parallel['touched_body_objects'], 1)
        self.assertAlmostEqual(parallel['gesture_body_contact_fraction'], 1)
        self.assertAlmostEqual(parallel['body_covered_fraction'], 1)

    def test_whole_neighbor_length_is_used_for_coverage(self):
        values = extract_contacts([[-1, 0], [1, 0]], [prepare_body([[0, -10], [0, 10]])])
        self.assertEqual(values['body_crossings'], 1)
        self.assertGreater(values['body_covered_fraction'], 0)
        self.assertLess(values['body_covered_fraction'], .02)
        self.assertAlmostEqual(values['local_body_length_over_extent'], 2, places=10)

    def test_similarity_and_sampling_diagnostics(self):
        gesture = np.array([[-1, 0], [1, 0]], float)
        body = np.array([[0, -1], [0, 1]], float)
        original = extract_contacts(gesture, [prepare_body(body)])
        for angle, scale, offset in ((.37, 13, [20, -3]), (-.9, .1, [-5, 7])):
            rotation = np.array([[np.cos(angle), -np.sin(angle)], [np.sin(angle), np.cos(angle)]])
            changed = extract_contacts(gesture@rotation.T*scale+offset,
                        [prepare_body(body@rotation.T*scale+offset)])
            np.testing.assert_allclose([changed[k] for k in FEATURE_NAMES],
                                       [original[k] for k in FEATURE_NAMES], atol=1e-8)
        for count in (64, 256):
            values = extract_contacts(gesture, [prepare_body(body, count)], count)
            self.assertEqual(values['body_crossings'], 1)
            self.assertLess(abs(values['gesture_body_contact_fraction']-original['gesture_body_contact_fraction']), .01)

    def test_collapsed_body_cannot_become_a_fictitious_dot(self):
        square = [[0,0], [1,0], [1,1], [0,1]]*127+[[0,0]]
        with self.assertRaisesRegex(ValueError, 'collapsed'):
            prepare_body(square)


if __name__ == '__main__':
    unittest.main()
