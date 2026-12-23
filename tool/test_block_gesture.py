"""Local gesture geometry must preserve breaks and intrinsic block identity."""
import sys
from pathlib import Path
import unittest

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from ml_workspace.research.block_gesture import clip_visits, measure_visits, query_block_gestures
from ml_workspace.research.body_context import Stroke
from ml_workspace.research.content_blocks import partition_content


class BlockGestureTest(unittest.TestCase):
    def test_exterior_excursion_is_not_joined_at_same_boundary_point(self):
        visits = clip_visits([[[1, 1], [4, 1], [1, 1]]], [0, 0, 2, 2])
        self.assertEqual(visits, [[[1., 1.], [2., 1.]], [[2., 1.], [1., 1.]]])
        values = measure_visits(visits, 2)
        self.assertEqual(values['within_visit_reversals'], 0)
        self.assertEqual(values['opposing_travel_fraction'], 1)

    def test_input_fragments_are_never_connected(self):
        visits = clip_visits([[[0, 1], [1, 1]], [[2, 1], [1, 1]]], [0, 0, 2, 2])
        self.assertEqual(len(visits), 2)
        values = measure_visits(visits, 1)
        self.assertEqual(values['travel_over_scale'], 2)
        self.assertEqual(values['within_visit_reversals'], 0)

    def test_coherent_local_sweep(self):
        p = [[0, 0], [10, 0], [0, 0], [10, 0], [0, 0]]
        values = measure_visits([p], 10)
        self.assertEqual(values['axis_concentration'], 1)
        self.assertEqual(values['axis_travel_over_span'], 4)
        self.assertEqual(values['within_visit_reversals'], 3)

    def test_equal_orthogonal_motion_has_no_arbitrary_axis(self):
        result = measure_visits([[[0, 0], [10, 0], [10, 10]]], 10)
        self.assertEqual(result['axis_concentration'], 0)
        self.assertIsNone(result['within_visit_reversals'])

    def test_initial_excursion_counts_in_both_directions(self):
        p = [[0, 0], [.1, 0], [-.1, 0], [1, 0]]
        self.assertEqual(measure_visits([p], 1)['within_visit_reversals'], 1)
        self.assertEqual(measure_visits([p[::-1]], 1)['within_visit_reversals'], 1)

    def test_extreme_finite_similarity_uses_normalized_arithmetic(self):
        base = measure_visits([[[0, 0], [1, 0]]], 1)
        for scale in [1e-200, 1e200]:
            result = measure_visits([[[0, 0], [scale, 0]]], scale)
            self.assertEqual(result, base)

    def test_distant_fragment_does_not_erase_a_short_edge(self):
        visits = [[[1e16, 0], [1e16, 1]], [[0, 0], [1, 0]]]
        for paths in [visits, visits[::-1]]:
            result = measure_visits(paths, 1)
            self.assertEqual(result['travel_over_scale'], 2)
            self.assertEqual(result['axis_concentration'], 0)
            self.assertIsNone(result['within_visit_reversals'])

    def test_subdivision_scale_translation_and_reversal(self):
        p = np.array([[-3, 1], [8, 1], [2, 2], [8, 3], [-3, 3]], float)
        box = np.array([0, 0, 6, 4], float)
        base = measure_visits(clip_visits([p], box), 4)
        dense = np.concatenate([np.array([a+(b-a)*i/7 for i in range(7)])
                                for a, b in zip(p, p[1:])] + [p[-1:]])
        for scale, shift in [(.01, np.array([70, -23])), (100, np.array([-600, 900]))]:
            result = measure_visits(clip_visits([dense[::-1]*scale+shift],
                                               box*scale+np.tile(shift, 2)), 4*scale)
            for key in base:
                self.assertAlmostEqual(base[key], result[key], places=9, msg=key)

    def test_query_does_not_regroup_content(self):
        p = np.array([[0, 0], [0, 10]], float)
        partition = partition_content([Stroke('a', 0, p, (0, 0, 0, 10), False, 1)])
        before = partition.blocks
        first = query_block_gestures(partition, [[[-5, 5], [5, 5]]])
        second = query_block_gestures(partition, [[[100, 100], [110, 100]]])
        self.assertEqual(len(first), 1)
        self.assertEqual(second, [])
        self.assertEqual(partition.blocks, before)

    def test_touch_and_zero_motion_have_no_travel(self):
        self.assertEqual(clip_visits([[[-1, 1], [0, 0], [-1, -1]]], [0, 0, 2, 2]), [])
        result = measure_visits([[[1, 1], [1, 1]]], 1)
        self.assertEqual(result['travel_over_scale'], 0)
        self.assertIsNone(result['axis_concentration'])

    def test_invalid_inputs_are_rejected(self):
        with self.assertRaises(ValueError):
            clip_visits([[[0, 0], [1, float('nan')]]], [0, 0, 1, 1])
        with self.assertRaises(ValueError):
            measure_visits([[[0, 0], [1, 1]]], 0)


if __name__ == '__main__':
    unittest.main()
