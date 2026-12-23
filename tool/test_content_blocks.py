"""Synthetic contracts for gesture-independent content partitioning."""
import sys
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import unittest
import numpy as np
from ml_workspace.research.body_context import Stroke
from ml_workspace.research.content_blocks import partition_content, _intrinsic_body_box


def stroke(name, points):
    p = np.asarray(points, float)
    return Stroke(name, 0, p, (*p.min(axis=0), *p.max(axis=0)), False, 1.)


def membership(result):
    return {frozenset(block.members) for block in result.blocks}


class ContentBlocksTest(unittest.TestCase):
    def test_diagonal_connector_is_structural(self):
        result = partition_content([stroke('upper', [[10, 0], [10, 10]]),
                                    stroke('lower', [[30, 30], [30, 40]]),
                                    stroke('connector', [[0, 0], [40, 40]])])
        self.assertEqual(result.roles['connector'], 'structure')
        self.assertIn(frozenset(['connector']), membership(result))

    def test_dense_tiny_marks_do_not_redefine_the_body_scale(self):
        bodies = [stroke(f'b{i}', [[i*14, 0], [i*14, 10]]) for i in range(20)]
        marks = [stroke(f'm{i}-{j}', [[i*14+j*.02, 4], [i*14+j*.02+.01, 4.01]])
                 for i in [4, 5] for j in range(14)]
        before = membership(partition_content(bodies))
        result = partition_content(bodies + marks)
        names = {s.object_id for s in bodies}
        after = {frozenset(b.members) & names for b in result.blocks} - {frozenset()}
        self.assertEqual(after, before)
        self.assertTrue(all(result.roles[s.object_id] == 'body' for s in bodies))
        self.assertTrue(all(result.roles[s.object_id] == 'mark' for s in marks))

    def test_distant_larger_text_does_not_turn_small_text_into_marks(self):
        for small_count in [4, 15]:
            small = [stroke(f's{i}', [[i*14, 0], [i*14, 10]]) for i in range(small_count)]
            large = [stroke(f'l{i}', [[i*140, 1000], [i*140, 1100]]) for i in range(15)]
            result = partition_content(small + large)
            self.assertTrue(all(result.roles[s.object_id] == 'body' for s in small + large))
            names = {s.object_id for s in small}
            self.assertEqual({frozenset(b.members) & names for b in result.blocks} - {frozenset()},
                             membership(partition_content(small)))

    def test_two_rows_and_bracket_do_not_form_one_block(self):
        strokes = [stroke(f'{row}-{x}', [[x, row], [x, row + 10]])
                   for row in [0, 30] for x in [10, 20, 30]]
        strokes += [stroke('bracket', [[0, -5], [-2, -5], [-2, 45], [0, 45]])]
        result = partition_content(strokes)
        self.assertEqual(result.roles['bracket'], 'structure')
        self.assertEqual(membership(result), {
            frozenset(f'0-{x}' for x in [10, 20, 30]),
            frozenset(f'30-{x}' for x in [10, 20, 30]), frozenset(['bracket'])})

    def test_satellite_dot_attaches_without_becoming_a_bridge(self):
        strokes = [stroke('stem', [[10, 10], [10, 30]]),
                   stroke('neighbor', [[25, 10], [25, 30]]),
                   stroke('dot', [[10, 2], [11, 3]]),
                   stroke('upper', [[0, -25], [0, -5]])]
        groups = membership(partition_content(strokes))
        self.assertIn(frozenset(['dot', 'stem', 'neighbor']), groups)
        self.assertIn(frozenset(['upper']), groups)

    def test_scale_translation_reversal_order_and_subdivision(self):
        original = [stroke('a', [[10, 0], [10, 10]]), stroke('b', [[25, 0], [25, 10]]),
                    stroke('c', [[10, 35], [10, 45]]), stroke('dot', [[10, -3]])]
        expected = membership(partition_content(original))
        for scale, offset in [(.5, np.array([90, -40])), (4., np.array([-200, 700]))]:
            changed = []
            for s in original[::-1]:
                p = s.points
                if len(p) > 1:
                    p = np.concatenate([np.array([a+(b-a)*t/7 for t in range(7)])
                                        for a, b in zip(p, p[1:])] + [p[-1:]])
                changed.append(stroke(s.object_id, p[::-1]*scale + offset))
            self.assertEqual(membership(partition_content(changed)), expected)

    def test_query_never_changes_the_partition(self):
        result = partition_content([stroke('a', [[0, 0], [0, 10]]),
                                    stroke('b', [[100, 100], [100, 110]])])
        before = membership(result)
        self.assertEqual(len(result.query([-1, -1, 1, 11])), 1)
        self.assertEqual(len(result.query([99, 99, 101, 111])), 1)
        self.assertEqual(membership(result), before)

    def test_all_strokes_have_exactly_one_owner(self):
        strokes = [stroke('p', [[0, 0]]), stroke('q', [[1, 1]]),
                   stroke('line', [[30, 0], [50, 0]])]
        result = partition_content(strokes)
        members = [i for b in result.blocks for i in b.members]
        self.assertCountEqual(members, ['p', 'q', 'line'])
        self.assertEqual(len(members), len(set(members)))
        self.assertEqual(partition_content([]).blocks, ())

    def test_duplicate_identity_and_nonfinite_geometry_are_rejected(self):
        with self.assertRaises(ValueError):
            partition_content([stroke('a', [[0, 0]]), stroke('a', [[2, 2]])])
        with self.assertRaises(ValueError):
            partition_content([stroke('a', [[np.nan, 0]])])


class BodyBoxTest(unittest.TestCase):

    def test_intrinsic_envelope_keeps_straight_endpoints(self):
        np.testing.assert_allclose(_intrinsic_body_box([[0, 0], [0, 40]], 20), [0, 0, 0, 40])

    def test_body_envelope_reversal_subdivision_scale_translation(self):
        p = np.array([[50, 10], [52, 10], [50, 15], [52, 15], [52, 25], [58, 30]], float)
        expected = _intrinsic_body_box(p, 30)
        for scale, shift in [(1.0, np.array([0, 0])), (0.5, np.array([90, -30])), (4.0, np.array([-50, 80]))]:
            dense = np.concatenate([np.array([a + (b - a) * t / 7 for t in range(7)]) for a, b in zip(p, p[1:])] + [p[-1:]])
            actual = _intrinsic_body_box(dense[::-1] * scale + shift, 30 * scale)
            np.testing.assert_allclose(actual, expected * scale + np.tile(shift, 2), rtol=1e-10, atol=1e-10)

    def test_pi_boundary_does_not_depend_on_collinear_sampling(self):
        p = np.array([[0, 40], [0, 0], [10, -10], [20, 0], [20, 100]], float)
        dense = np.concatenate([np.array([a + (b - a) * t / 11 for t in range(11)]) for a, b in zip(p, p[1:])] + [p[-1:]])
        expected = _intrinsic_body_box(p, 50)
        np.testing.assert_allclose(_intrinsic_body_box(dense, 50), expected, atol=1e-10)
        np.testing.assert_allclose(_intrinsic_body_box(dense[::-1], 50), expected, atol=1e-10)

    def test_staggered_bodies_cannot_form_unbounded_vertical_chain(self):
        for step in [8.0, 10.2]:
            strokes = [stroke(str(i), [[0, i * step], [5, i * step + 10]]) for i in range(6)]
            result = partition_content(strokes)
            self.assertLessEqual(max((len(b.members) for b in result.blocks)), 2)

    def test_equal_raw_boxes_with_different_bodies_are_order_invariant(self):
        import itertools
        a = np.array([[0, 0], [10, 0], [0, 5], [10, 5], [10, 30]], float)
        b = a.copy()
        b[:, 1] = 30 - b[:, 1]
        strokes = [stroke('a', a), stroke('b', b), stroke('c', [[5, -20], [5, 60]])]
        expected = membership(partition_content(strokes))
        for order in itertools.permutations(strokes):
            self.assertEqual(membership(partition_content(list(order))), expected)

    def test_equal_body_boxes_join_before_a_long_competitor(self):
        import itertools
        strokes = [stroke('a', [[0, 0], [10, 30]]), stroke('b', [[0, 0], [10, 30]]), stroke('c', [[5, -20], [5, 60]])]
        expected = membership(partition_content(strokes))
        self.assertTrue(any(({'a', 'b'} <= set(group) for group in expected)))
        for order in itertools.permutations(strokes):
            self.assertEqual(membership(partition_content(list(order))), expected)


if __name__ == '__main__':
    unittest.main()
