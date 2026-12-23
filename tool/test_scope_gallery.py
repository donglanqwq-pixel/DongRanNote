from pathlib import Path
import gzip
import json
import sys
import tempfile
import unittest

import numpy as np
from PIL import Image

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from ml_workspace.research.scope_gallery import (
    build_case, run, select_cases, _caption, _render_sheet, _row_heights, plt,
    CAPTION_FONT_SIZE, CAPTION_HEIGHT, COLUMN_DATA_WIDTH, PURPLE, RED, TARGET)


class ScopeGalleryTest(unittest.TestCase):
    def fixture(self):
        purple = [[100, 200], [120, 200], [120, 220], [100, 220], [100, 202]]
        note = {'annotation_set_id': 'set', 'annotation_author_id': 'p1', 'body_group': 'B1',
                'pages': [{'page_id': 'page', 'page_index': 0, 'doc_offset': [100, 200],
                           'width': 100, 'height': 100, 'body_context_key': 'context'}],
                'annotations': [
                    {'source_key': 'purple', 'kind': 'purple', 'page_id': 'page',
                     'page_index': 0, 'points_doc': purple},
                    {'source_key': 'red', 'kind': 'red', 'page_id': 'page',
                     'page_index': 0, 'points_doc': [[102, 205], [108, 205]]}]}
        scope = {'scope_id': 'scope', 'source_keys': ['purple'], 'points_doc': list(purple),
                 'connectors': [], 'red_links': [{'row_id': 'row'}],
                 'environment': {'red_radius': 1}}
        units = {'row': {'source_keys': ['red']}}
        cache = {'context': {'strokes': [
            {'object_id': 'body', 'points': [[2, 9], [18, 9]]},
            {'object_id': 'long', 'points': [[-100, 10], [100, 10]]},
            {'object_id': 'outside', 'points': [[1000, 1000], [1001, 1001]]}]}}
        item = {'kind': 'body', 'review_id': 'weak-review-00420', 'review_order': 420,
                'review_key': 'scope|body:page:body', 'annotation_set_id': 'set',
                'scope_id': 'scope', 'body_key': 'page:body', 'annotation_author_id': 'p1',
                'body_group': 'B1', 'review_role': 'inside_candidate', 'inside_ratio': 1,
                'consistency': .25, 'red_coverage': 0, 'red_gap': 4, 'density': .1}
        return note, scope, units, cache, item

    def test_source_piece_coordinates_body_identity_and_viewport(self):
        note, scope, units, cache, item = self.fixture()
        case = build_case(item, note, scope, units, cache)
        np.testing.assert_array_equal(case['target'], [[102, 209], [118, 209]])
        self.assertEqual([key for key, _ in case['bodies']], ['page:body', 'page:long'])
        np.testing.assert_array_equal(case['bodies'][1][1], [[0, 210], [200, 210]])
        self.assertEqual(len(case['purple']), 1)
        self.assertEqual(len(case['connectors']), 1)
        np.testing.assert_array_equal(case['connectors'][0], [[100, 202], [100, 200]])
        self.assertTrue(np.all(case['viewport'][2:] - case['viewport'][:2] >= 40))
        # A seam is dashed independently of the two unmodified source pieces.
        note['annotations'].append({'source_key': 'piece2', 'points_doc': [[101, 202], [101, 200]]})
        scope['source_keys'].append('piece2')
        scope['points_doc'] += [[101, 202], [101, 200]]
        scope['connectors'] = [{'from': 'purple', 'to': 'piece2'}]
        case = build_case(item, note, scope, units, cache)
        self.assertEqual([len(p) for p in case['purple']], [5, 2])
        self.assertEqual(len(case['connectors']), 2)

    def test_single_point_and_red_without_scope_are_locatable(self):
        note, scope, units, cache, item = self.fixture()
        note['annotations'][0]['points_doc'] = [[110, 210]]
        scope['points_doc'] = [[110, 210]]
        item = {**item, 'kind': 'scope', 'body_key': None}
        case = build_case(item, note, scope, units, cache)
        self.assertEqual(len(case['purple'][0]), 1)
        self.assertEqual(case['connectors'], [])
        self.assertTrue(np.all(case['viewport'][2:] - case['viewport'][:2] >= 40))
        red_case = build_case({**item, 'kind': 'red_without_scope', 'red_row_id': 'row'},
                              note, None, units, cache)
        self.assertEqual(red_case['purple'], [])
        np.testing.assert_array_equal(red_case['red'][0], [[102, 205], [108, 205]])
        np.testing.assert_allclose((red_case['viewport'][:2] + red_case['viewport'][2:]) / 2, [105, 205])

    def test_selection_deduplicates_and_preserves_persistent_identity(self):
        _, scope, _, _, item = self.fixture()
        queue = [{**item, 'inside_ratio': .5},
                 {**item, 'review_key': 'same-scope-other-body', 'consistency': .8},
                 {**item, 'scope_id': 'second', 'review_key': 'second|body', 'consistency': .7},
                 {**item, 'kind': 'scope', 'review_key': 'scope|scope', 'consistency': None}]
        selected = select_cases(queue, {('set', 'scope'): scope, ('set', 'second'): scope})
        self.assertEqual(selected['boundary-cases'], [queue[0]])
        self.assertEqual(selected['enclosed-weak-red-support'], [queue[1], queue[2]])
        self.assertEqual(selected['high-consistency-examples'], [queue[1], queue[2]])
        self.assertEqual(selected['unresolved-scopes'], [queue[3]])
        self.assertEqual(select_cases([], {}), {})
        partial = {**item, 'reasons': ['partial_or_uncertain_closure']}
        self.assertEqual(select_cases([partial], {('set', 'scope'): scope})['unresolved-scopes'], [partial])

    def test_gzip_cli_inputs_jpeg_size_manifest_and_refuse_nonempty(self):
        note, scope, units, cache, item = self.fixture()
        queue = [item, {**item, 'kind': 'scope', 'body_key': None,
                       'review_key': 'scope|scope', 'review_id': 'weak-review-00421',
                       'review_order': 421, 'consistency': None}]
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            paths = self.write_inputs(root, note, scope, units, cache, queue)
            result = run(*paths, root / 'gallery')
            self.assertEqual(len(result['sheets']), 3)
            self.assertEqual(result['sheets']['high-consistency-examples.jpg'][0]['review_key'], item['review_key'])
            self.assertEqual(result['sheets']['high-consistency-examples.jpg'][0]['review_order'], 420)
            self.assertEqual(list((root / 'gallery').glob('*.png')), [])
            for path in (root / 'gallery').glob('*.jpg'):
                with Image.open(path) as image:
                    self.assertLessEqual(max(image.size), 1600)
                    self.assertEqual(image.format, 'JPEG')
            with self.assertRaises(FileExistsError):
                run(*paths, root / 'gallery')

    def test_adaptive_rows_readable_captions_and_unchanged_plot_geometry(self):
        note, scope, units, cache, item = self.fixture()
        # A horizontal source enclosure produces a compact row, without stretching ink.
        note['annotations'][0]['points_doc'] = [[100, 200], [700, 200], [700, 220], [100, 220]]
        scope['points_doc'] = list(note['annotations'][0]['points_doc'])
        case = build_case(item, note, scope, units, cache)
        np.testing.assert_allclose(_row_heights([case]), [.28 * COLUMN_DATA_WIDTH + CAPTION_HEIGHT])
        square = {**case, 'viewport': np.array([0., 0., 100., 100.])}
        np.testing.assert_allclose(_row_heights([case, square]), [COLUMN_DATA_WIDTH + CAPTION_HEIGHT])
        self.assertEqual(len(_caption(item, 'p1').splitlines()), 3)
        self.assertIn('p1 / B1 / inside_candidate', _caption(item, 'p1'))
        figure = _render_sheet([item] * 12, [case] * 12, ['p1'] * 12)
        try:
            figure.canvas.draw()
            self.assertLess(figure.get_size_inches()[1], 6)
            self.assertEqual(len(figure.axes), 25)  # legend + 12 caption/data pairs
            for text in [text for axis in figure.axes for text in axis.texts]:
                self.assertGreaterEqual(text.get_fontsize(), 8.5)
            self.assertGreaterEqual(CAPTION_FONT_SIZE, 8.5)
            axis = figure.axes[2]
            self.assertEqual(axis.get_aspect(), 1)
            purple = [line for line in axis.lines if line.get_color() == PURPLE]
            np.testing.assert_array_equal(purple[0].get_xydata(), case['purple'][0])
            self.assertEqual(purple[0].get_linestyle(), '-')
            self.assertEqual(purple[1].get_linestyle(), '--')
            for color, points in [(RED, case['red'][0]), (TARGET, case['target'])]:
                line = next(line for line in axis.lines if line.get_color() == color)
                np.testing.assert_array_equal(line.get_xydata(), points)
            caption_box = figure.axes[1].get_window_extent()
            ink_box = axis.get_window_extent()
            self.assertGreaterEqual(caption_box.y0, ink_box.y1)
            with tempfile.TemporaryDirectory() as directory:
                path = Path(directory) / 'horizontal.jpg'
                image = Image.fromarray(np.asarray(figure.canvas.buffer_rgba())[:, :, :3])
                image.thumbnail((1600, 1600))
                image.save(path, 'JPEG', quality=85)
                with Image.open(path) as saved:
                    self.assertLessEqual(max(saved.size), 1600)
                    self.assertLess(saved.height, 600)
                    self.assertEqual(saved.format, 'JPEG')
                self.assertEqual(list(Path(directory).glob('*.png')), [])
        finally:
            plt.close(figure)

    @staticmethod
    def write_inputs(root, note, scope, units, cache, queue):
        values = [('analysis.json', [{'annotation_set_id': 'set', 'scopes': [scope]}]),
                  ('queue.json', queue), ('inventory.json.gz', {'sets': [note], 'red_units': units}),
                  ('context.json.gz', {'coordinates': 'page_local', 'pages': cache}),
                  ('extra.json.gz', {'coordinates': 'page_local', 'pages': {}})]
        paths = []
        for name, value in values:
            path = root / name
            if name.endswith('.gz'):
                with gzip.open(path, 'wt', encoding='utf-8') as stream:
                    json.dump(value, stream)
            else:
                path.write_text(json.dumps(value), encoding='utf-8')
            paths.append(path)
        return paths


if __name__ == '__main__':
    unittest.main()
