from copy import deepcopy
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from ml_workspace.research.gesture_corrections import build_view, touched_edges


class GestureCorrectionsTest(unittest.TestCase):
    def fixture(self):
        def obj(identifier, color, points):
            return {'id': identifier, 'color': color, 'points': points}
        note = {'id': 'note', 'pages': [{'id': 'page', 'width': 100, 'height': 100,
            'objects': [obj('a', 0xffff0000, [[10, 20, 0, .5, 0, 0], [0, 20, 10, .5, 0, 0]]),
                        obj('b', 0xffff0000, [[0, 30, 20, .5, 0, 0], [10, 30, 30, .5, 0, 0]]),
                        obj('scope', 0xff8800ff, [[0, 0, 0, .5, 0, 0]])]}]}
        refs = {'r1': {'page_index': 0, 'active_ids': ['a']},
                'r2': {'page_index': 0, 'active_ids': ['b']}}
        decisions = [{'gesture_id': 'g', 'source_row_ids': ['r1', 'r2'],
                      'purple_sources': [{'page_index': 0, 'object_id': 'scope'}]}]
        return note, refs, decisions

    def test_missing_path_is_not_drawn_and_rows_are_traceable(self):
        args = self.fixture()
        original = deepcopy(args)
        view = build_view(*args)
        gesture = view['gestures'][0]
        self.assertEqual([s['source_row_id'] for s in gesture['segments']], ['r1', 'r2'])
        self.assertEqual(gesture['joins'], [{'before_segment': 0, 'after_segment': 1,
            'state': 'unobserved_gap', 'duration_ms': 10, 'draw_connector': False}])
        self.assertNotIn('points', gesture)
        self.assertEqual(gesture['trajectory_completeness'], 'clipped_or_unobserved')
        self.assertEqual(args, original)

    def test_unconfirmed_rows_are_not_physical_gestures(self):
        note, refs, _ = self.fixture()
        view = build_view(note, refs, [])
        self.assertEqual(view['summary']['unresolved_source_rows'], ['r1', 'r2'])
        self.assertTrue(all(not g['physical_gesture_denominator_eligible'] for g in view['gestures']))

    def test_exact_seams_preserve_both_original_samples(self):
        note, refs, decisions = self.fixture()
        note['pages'][0]['objects'][1]['points'][0] = [0, 20, 10, .5, 0, 0]
        g = build_view(note, refs, decisions)['gestures'][0]
        self.assertEqual(g['joins'][0]['state'], 'exact_seam')
        self.assertEqual(sum(len(s['samples6']) for s in g['segments']), 4)

    def test_duplicate_claims_and_incomplete_source_coverage_fail(self):
        note, refs, decisions = self.fixture()
        with self.assertRaisesRegex(ValueError, 'unique rows'):
            build_view(note, refs, decisions+decisions)
        with self.assertRaisesRegex(ValueError, 'exactly once'):
            build_view(note, {'r1': refs['r1']}, [])

    def test_nonpurple_and_overlap_fail(self):
        note, refs, decisions = self.fixture()
        decisions[0]['purple_sources'][0]['object_id'] = 'a'
        with self.assertRaisesRegex(ValueError, 'purple ink'):
            build_view(note, refs, decisions)
        note, refs, decisions = self.fixture()
        note['pages'][0]['objects'][1]['points'][0][2] = 5
        with self.assertRaisesRegex(ValueError, 'overlap'):
            build_view(note, refs, decisions)

    def test_all_page_edges(self):
        self.assertEqual(touched_edges([[0, 0], [100, 100]], 100, 100),
                         ['left', 'right', 'top', 'bottom'])


if __name__ == '__main__':
    unittest.main()
