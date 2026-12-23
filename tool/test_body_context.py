"""Synthetic-only body context checks: no private archives or manuscript paths."""
import json
import math
from pathlib import Path
import sys
import tempfile
import unittest
from zipfile import ZipFile

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from ml_workspace.research.body_context import (
    PageContext, load_notebook, object_points_page, page_strokes,
)


def ink(identifier, points, **kwargs):
    return dict(id=identifier, type='ink', points=points, **kwargs)


class BodyContextTest(unittest.TestCase):
    def test_rotation_nonuniform_scale_about_center(self):
        obj = ink('a', [[10, 5, 999], [0, 0]], width=10, height=6,
                  scaleX=2, scaleY=3, rotation=math.pi / 2, position=[20, 30])
        np.testing.assert_allclose(object_points_page(obj), [[19, 43], [34, 23]], atol=1e-12)

    def test_empty_singleton_and_repeated_points(self):
        self.assertEqual(object_points_page(ink('e', [])).shape, (0, 2))
        np.testing.assert_array_equal(object_points_page(ink('s', [[2, 3]])), [[2, 3]])
        points = [[2, 3], [2, 3], [4, 5]]
        np.testing.assert_array_equal(object_points_page(ink('r', points)), points)
        strokes = page_strokes({'objects': [ink('empty', []), ink('dot', [[2, 3]], locked=True, opacity=.3)]})
        self.assertEqual(len(strokes), 1)
        self.assertEqual(strokes[0].source_index, 1)
        self.assertEqual(strokes[0].bounds, (2, 3, 2, 3))
        self.assertTrue(strokes[0].locked)
        self.assertEqual(strokes[0].opacity, .3)

    def test_original_indices_strict_prefix_and_complete_polylines(self):
        objects = [ink('before', [[-100, 0], [100, 0]]),
                   dict(id='image', type='image'), ink('empty', []),
                   ink('self', [[0, 0]]), ink('after', [[0, 0]])]
        context = PageContext(page_strokes({'objects': objects}))
        found = context.neighbors([[0, 0], [1, 0]], prefix_count=3)
        self.assertEqual([s.object_id for s in found], ['before'])
        np.testing.assert_array_equal(found[0].points, [[-100, 0], [100, 0]])
        self.assertIs(found[0], context.strokes[0])
        self.assertEqual(len(context.neighbors([[0, 0]])), 3)
        self.assertEqual(context.neighbors([[0, 0]], prefix_count=0), [])

    def test_color_exclusion_is_opt_in_and_allowed_ids_use_original_id(self):
        colors = [0xffff0000, 0xffaa22cc, 0xff101010, 0xff0000ff]
        page = {'objects': [ink(str(i), [[0, 0]], color=c) for i, c in enumerate(colors)]}
        self.assertEqual(len(page_strokes(page)), 4)
        self.assertEqual([s.object_id for s in page_strokes(page, True)], ['2', '3'])
        strokes = page_strokes(page, allowed_ids=['1', '3'])
        self.assertEqual([s.source_index for s in strokes], [1, 3])
        self.assertEqual(page_strokes(page, allowed_ids=[]), [])

    def test_bbox_diagonal_padding_and_degenerate_minimum(self):
        page = {'objects': [ink('diagonal', [[8.9, 4]]), ink('far', [[9.1, 4]]),
                            ink('dot-edge', [[-1, -1]])]}
        context = PageContext(page_strokes(page))
        self.assertEqual([s.object_id for s in context.neighbors([[0, 0], [3, 4]], padding_ratio=1)],
                         ['dot-edge'])
        # bbox diameter = 5; x maximum = 8, irrespective of polyline length.
        self.assertEqual([s.object_id for s in context.neighbors([[0, 0], [3, 4]], padding_ratio=1.2)],
                         ['diagonal', 'dot-edge'])
        self.assertEqual([s.object_id for s in context.neighbors([[0, 0]], padding_ratio=0)], ['dot-edge'])
        self.assertEqual(context.neighbors([[100, 100]]), [])
        self.assertEqual(PageContext([]).neighbors([[0, 0]]), [])

    def test_invalid_coordinates_and_transforms_fail_explicitly(self):
        for value in (math.nan, math.inf, -math.inf):
            for key in ('width', 'height', 'rotation', 'scaleX', 'scaleY'):
                with self.subTest(value=value, key=key), self.assertRaises(ValueError):
                    object_points_page(ink('x', [[0, 0]], **{key: value}))
            for kwargs in ({'points': [[value, 0]]}, {'points': [[0, value]]},
                           {'points': [[0, 0]], 'position': [value, 0]}):
                with self.assertRaises(ValueError):
                    object_points_page(dict(id='x', type='ink', **kwargs))
            with self.assertRaises(ValueError):
                PageContext([]).neighbors([[value, 0]])
        for points in ([[1]],):
            with self.assertRaises(ValueError):
                object_points_page(ink('bad', points))
        with self.assertRaises(ValueError):
            object_points_page(ink('overflow', [[1e308, 0]], scaleX=1e308))
        for gesture, ratio in (([], 1), ([[0, 0]], -1), ([[0, 0]], math.nan)):
            with self.assertRaises(ValueError):
                PageContext([]).neighbors(gesture, padding_ratio=ratio)

    def test_nullable_optional_fields_match_production_defaults(self):
        obj = ink('a', [[2, 3], [4, 5]])
        for key in ('type', 'width', 'height', 'position', 'rotation', 'scaleX',
                    'scaleY', 'locked', 'opacity', 'color'):
            obj[key] = None
        strokes = page_strokes({'objects': [obj]}, exclude_annotations=True)
        self.assertEqual(len(strokes), 1)
        np.testing.assert_array_equal(strokes[0].points, [[2, 3], [4, 5]])
        self.assertFalse(strokes[0].locked)
        self.assertEqual(strokes[0].opacity, 1)
        self.assertEqual(page_strokes({'objects': [dict(obj, points=None)]}), [])
        self.assertEqual(object_points_page(dict(obj, points=None)).shape, (0, 2))

    def test_archive_selection_and_source_is_unchanged(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / 'synthetic.zip'
            for ids in (['one'], ['one', 'two'], []):
                with ZipFile(path, 'w') as archive:
                    archive.writestr('library.json', json.dumps({'notebooks': ids}))
                    for identifier in ids:
                        archive.writestr(f'notebooks/{identifier}.json', json.dumps({'id': identifier, 'pages': []}))
                original = path.read_bytes()
                if len(ids) == 1:
                    self.assertEqual(load_notebook(path), {'id': 'one', 'pages': []})
                else:
                    with self.assertRaises(ValueError):
                        load_notebook(path)
                for identifier in ids:
                    self.assertEqual(load_notebook(path, identifier)['id'], identifier)
                with self.assertRaises(ValueError):
                    load_notebook(path, 'absent')
                self.assertEqual(path.read_bytes(), original)


if __name__ == '__main__':
    unittest.main()
