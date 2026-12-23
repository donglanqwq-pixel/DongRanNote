from pathlib import Path
import math
import json
import sys
import time
import unittest
import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from ml_workspace.research.scope_geometry import PolygonRegion, PolylineSet, length_in_box
from ml_workspace.research.scope_geometry import _cuts, _distances, _lengths, _path


def relation_oracle(region, path):
    """Original exhaustive implementation, retained only as an optimization oracle."""
    p = (_path(path)-region._origin)/region._scale
    lengths = _lengths(p)
    total = float(lengths.sum())
    touched = any(region._boundary(q) for q in p)
    inside = 0.
    for a, b, length in zip(p[:-1], p[1:], lengths):
        if length == 0:
            continue
        cuts = [0., 1.]
        for c, d in zip(region._a, region._b):
            hits = _cuts(a, b, c, d)
            touched = touched or bool(hits)
            cuts.extend(hits)
        cuts = sorted(set(cuts))
        for lo, hi in zip(cuts[:-1], cuts[1:]):
            if region._contains(a+(b-a)*((lo+hi)/2)):
                inside += (hi-lo)*length
    return {'inside_length': inside*region._scale, 'total_length': total*region._scale,
            'inside_ratio': min(1., max(0., inside/total)) if total else float(region._contains(p[0])),
            'boundary_touched': bool(touched)}


def minimum_distance_oracle(lines, path):
    p = (_path(path)-lines._origin)/lines._scale
    if not len(lines._a):
        return math.inf
    best = float(_distances(p, lines._a, lines._b).min())
    if len(p) > 1:
        best = min(best, float(_distances(lines._a, p[:-1], p[1:]).min()),
                   float(_distances(lines._b, p[:-1], p[1:]).min()))
        for a, b in zip(p[:-1], p[1:]):
            for c, d in zip(lines._a, lines._b):
                if _cuts(a, b, c, d):
                    return 0.
    return best*lines._scale


def coverage_oracle(lines, path, radius):
    p = _path(path)
    lengths = _lengths(p)
    total = float(lengths.sum())
    if not total:
        return float(lines.distances(p[:1])[0] <= radius)
    fractions = np.array([.1, .3, .5, .7, .9])
    covered = 0.
    for a, b, length in zip(p[:-1], p[1:], lengths):
        if length:
            probes = a+(b-a)*fractions[:, None]
            covered += float(np.count_nonzero(lines.distances(probes) <= radius))*length/5
    return covered/total


def benchmark():
    """Deterministic synthetic workload; timings are evidence, not test thresholds."""
    theta = np.linspace(0, 2*np.pi, 257)[:-1]
    polygon = PolygonRegion(np.column_stack([10*np.cos(theta), 10*np.sin(theta)]))
    x = np.linspace(-1, 1, 161)
    body = np.column_stack([x, .2*np.sin(x*8)])
    paths = [body+[30, 30], body, body*12]
    red_x = np.linspace(-10, 10, 301)
    lines = PolylineSet([np.column_stack([red_x, np.sin(red_x)])])
    query = np.column_stack([red_x, np.sin(red_x)+5])
    cases = {
        'relation_disjoint': (lambda: relation_oracle(polygon, paths[0]), lambda: polygon.relation(paths[0])),
        'relation_contained': (lambda: relation_oracle(polygon, paths[1]), lambda: polygon.relation(paths[1])),
        'relation_crossing': (lambda: relation_oracle(polygon, paths[2]), lambda: polygon.relation(paths[2])),
        'minimum_distance': (lambda: minimum_distance_oracle(lines, query), lambda: lines.minimum_distance(query)),
        'coverage': (lambda: coverage_oracle(lines, query-5, .5), lambda: lines.coverage(query-5, .5)),
    }
    result = {}
    for name, (old, new) in cases.items():
        start = time.perf_counter()
        before = old()
        old_seconds = time.perf_counter()-start
        start = time.perf_counter()
        after = new()
        new_seconds = time.perf_counter()-start
        if isinstance(before, dict):
            difference = max(abs(float(before[k])-float(after[k])) for k in before)
        else:
            difference = abs(before-after)
        result[name] = {'oracle_seconds': old_seconds, 'optimized_seconds': new_seconds,
                        'speedup': old_seconds/new_seconds, 'maximum_absolute_difference': difference}
    print(json.dumps(result, indent=2))


class ScopeGeometryTest(unittest.TestCase):
    def setUp(self):
        self.square = PolygonRegion([[0, 0], [2, 0], [2, 2], [0, 2]])

    def test_rectangle_true_length_not_sample_count(self):
        path = [[-1, 1], [3, 1]]
        result = self.square.relation(path)
        self.assertEqual(result, dict(inside_length=2., total_length=4., inside_ratio=.5, boundary_touched=True))
        dense = np.vstack([np.column_stack([np.linspace(-1, -.1, 91), np.ones(91)]), [3, 1]])
        changed = self.square.relation(dense)
        for name in ('inside_length', 'total_length', 'inside_ratio'):
            self.assertAlmostEqual(changed[name], result[name])
        self.assertFalse(self.square.contains([-1, 1]))
        self.assertTrue(self.square.contains([0, 1]))
        self.assertTrue(self.square.contains([1, 1]))

    def test_concave_and_even_odd_bowtie(self):
        region = PolygonRegion([[0, 0], [3, 0], [3, 1], [1, 1], [1, 3], [0, 3]])
        self.assertFalse(region.contains([2, 2]))
        self.assertTrue(region.contains([.5, 2]))
        self.assertAlmostEqual(region.relation([[-1, 2], [4, 2]])['inside_length'], 1)
        bowtie = PolygonRegion([[0, 0], [2, 2], [0, 2], [2, 0]])
        self.assertTrue(bowtie.contains([1, .25]))
        self.assertFalse(bowtie.contains([.1, 1]))
        self.assertTrue(bowtie.contains([1, 1]))
        self.assertAlmostEqual(bowtie.relation([[-1, .5], [3, .5]])['inside_length'], 1)

    def test_vertex_touch_collinear_overlap_and_repeated_closure(self):
        region = PolygonRegion([[0, 0], [0, 0], [2, 0], [2, 2], [0, 2], [0, 0], [0, 0]])
        touched = region.relation([[-1, 1], [1, -1]])
        self.assertTrue(touched['boundary_touched'])
        self.assertAlmostEqual(touched['inside_length'], 0)
        boundary = region.relation([[-1, 0], [3, 0]])
        self.assertAlmostEqual(boundary['inside_length'], 2)
        self.assertTrue(boundary['boundary_touched'])
        outside = region.relation([[-1, -1], [-2, -2]])
        self.assertFalse(outside['boundary_touched'])

    def test_dots_zero_length_and_empty_red_set(self):
        for path in ([[1, 1]], [[1, 1], [1, 1]]):
            self.assertEqual(self.square.relation(path), dict(inside_length=0., total_length=0., inside_ratio=1., boundary_touched=False))
        self.assertEqual(self.square.relation([[3, 1]])['inside_ratio'], 0)
        self.assertTrue(self.square.relation([[0, 1], [0, 1]])['boundary_touched'])
        dots = PolylineSet([[[0, 0]]])
        np.testing.assert_allclose(dots.distances([[3, 4], [0, 0]]), [5, 0])
        self.assertEqual(dots.minimum_distance([[-1, 0], [1, 0]]), 0)
        self.assertEqual(dots.coverage([[0, 0], [0, 0]], 0), 1)
        self.assertEqual(dots.coverage([[1, 0]], 0), 0)
        empty = PolylineSet([])
        self.assertTrue(math.isinf(empty.minimum_distance([[0, 0]])))
        self.assertTrue(np.isinf(empty.distances([[0, 0]])).all())
        self.assertEqual(empty.coverage([[0, 0]], 2), 0)

    def test_segment_interiors_cross_and_collinear_contact(self):
        lines = PolylineSet([[[0, -2], [0, 2]], [[10, 10]]])
        self.assertEqual(lines.minimum_distance([[-2, 0], [2, 0]]), 0)
        self.assertEqual(lines.minimum_distance([[0, 2], [0, 4]]), 0)
        self.assertEqual(lines.minimum_distance([[0, -1], [0, 1]]), 0)
        self.assertAlmostEqual(lines.minimum_distance([[2, -1], [2, 1]]), 2)
        np.testing.assert_allclose(lines.distances([[1, 0], [0, 3], [10, 11]]), [1, 1, 1])

    def test_similarity_polygon_and_line_geometry(self):
        poly = np.array([[0, 0], [2, 0], [2, 2], [0, 2]], float)
        path = np.array([[-1, .5], [3, .5], [3, 3]], float)
        red = np.array([[0, -1], [0, 3]], float)
        angle = .73
        rotation = np.array([[math.cos(angle), -math.sin(angle)], [math.sin(angle), math.cos(angle)]])
        baseline = PolygonRegion(poly).relation(path)
        for scale, offset in ((1e-7, [0, 0]), (1e7, [1e10, -2e10]), (7., [50, -90])):
            def transform(p):
                return np.asarray(p)@rotation.T*scale+offset
            result = PolygonRegion(transform(poly)).relation(transform(path))
            self.assertAlmostEqual(result['inside_ratio'], baseline['inside_ratio'], places=7)
            self.assertAlmostEqual(result['inside_length']/scale, baseline['inside_length'], places=7)
            lines = PolylineSet([transform(red)])
            self.assertAlmostEqual(lines.minimum_distance(transform([[1, 0], [1, 2]]))/scale, 1, places=7)
            self.assertAlmostEqual(lines.minimum_distance(transform([[-1, 0], [1, 0]])), 0)

    def test_box_clips_original_segments_without_bridging(self):
        self.assertAlmostEqual(length_in_box([[-100, 1], [100, 1]], [0, 0, 2, 2]), 2)
        self.assertAlmostEqual(length_in_box([[-1, 0], [3, 0]], [0, 0, 2, 2]), 2)
        self.assertEqual(length_in_box([[1, 1]], [0, 0, 2, 2]), 0)
        self.assertEqual(length_in_box([[-1, 1], [-1, 3], [3, 3], [3, 1]], [0, 0, 2, 2]), 0)
        self.assertAlmostEqual(length_in_box([[-1, -1], [3, 3]], [0, 0, 2, 2]), math.sqrt(8))
        self.assertEqual(length_in_box([[-1, 1], [3, 1]], [1, 0, 1, 2]), 0)

    def test_five_probe_coverage_is_length_weighted_and_approximate(self):
        red = PolylineSet([[[0, 0], [10, 0]]])
        self.assertAlmostEqual(red.coverage([[0, 0], [10, 0], [10, 30]], .01), .25)
        dot = PolylineSet([[[0, 0]]])
        # A narrow hit between the five probes can be missed. Subdivision can
        # change this estimator; no exact arc-length coverage claim is made.
        self.assertEqual(dot.coverage([[-1, 0], [1, 0]], .05), .2)
        self.assertEqual(dot.coverage([[-1, 0], [-.06, 0], [.06, 0], [1, 0]], .05), .06)

    def test_coverage_clips_full_coverage_roundoff_only(self):
        path = np.column_stack([[0., .76, 1.13, 1.17], np.zeros(4)])
        lengths = _lengths(path)
        unbounded = float(np.repeat(lengths/5, 5).sum())/float(lengths.sum())
        self.assertEqual(unbounded, 1.0000000000000002)
        full = PolylineSet([[[0., 0.], [1.17, 0.]]])
        self.assertEqual(full.coverage(path, .01), 1.)
        self.assertEqual(PolylineSet([]).coverage(path, .01), 0.)
        partial = PolylineSet([[[0., 0.], [.5, 0.]]])
        probes = (path[:-1, None, :]+np.diff(path, axis=0)[:, None, :]
                  *np.array([.1, .3, .5, .7, .9])[None, :, None]).reshape(-1, 2)
        weights = np.repeat(lengths/5, 5)
        expected = float(weights[partial.distances(probes) <= .01].sum())/float(lengths.sum())
        self.assertGreater(expected, 0.)
        self.assertLess(expected, 1.)
        self.assertEqual(partial.coverage(path, .01), expected)
        self.assertAlmostEqual(expected, coverage_oracle(partial, path, .01), places=15)

    def test_chunked_distances_match_direct_point_segment_reference(self):
        rng = np.random.default_rng(123)
        red = rng.normal(size=(277, 2))
        points = rng.normal(size=(301, 2))
        lines = PolylineSet([red])
        a, v = red[:-1], np.diff(red, axis=0)
        delta = points[:, None]-a[None]
        t = np.clip(np.sum(delta*v[None], axis=2)/np.sum(v*v, axis=1), 0, 1)
        expected = np.linalg.norm(delta-t[..., None]*v[None], axis=2).min(axis=1)
        np.testing.assert_allclose(lines.distances(points), expected, atol=1e-12)

    def test_invalid_input_rejected(self):
        for p in ([], [[0, 0]], [[0, 0], [1, 0], [2, 0]], [[0, 0], [1, 1], [float('inf'), 0]]):
            with self.assertRaises(ValueError):
                PolygonRegion(p)
        for p in ([], [[0, float('nan')]], [[0, 0, 0]]):
            with self.assertRaises(ValueError):
                self.square.relation(p)
            with self.assertRaises(ValueError):
                PolylineSet([p])
            with self.assertRaises(ValueError):
                length_in_box(p, [0, 0, 2, 2])
        for radius in (-1, float('inf'), float('nan')):
            with self.assertRaises(ValueError):
                PolylineSet([]).coverage([[0, 0]], radius)
        for box in ([2, 0, 1, 1], [0, 0, math.inf, 1], [0, 1]):
            with self.assertRaises(ValueError):
                length_in_box([[0, 0]], box)

    def test_pruning_matches_exhaustive_oracles(self):
        rng = np.random.default_rng(841)
        regions = [self.square, PolygonRegion([[0, 0], [3, 0], [3, 1], [1, 1], [1, 3], [0, 3]]),
                   PolygonRegion([[0, 0], [2, 2], [0, 2], [2, 0]])]
        paths = [rng.uniform(-2, 4, (9, 2)) for _ in range(8)]
        paths += [np.array(p, float) for p in (
            [[-3, 1], [-2, 1]], [[.2, .2], [.4, .2], [.4, .4]],
            [[-1, 0], [3, 0]], [[-1, 1], [1, -1]], [[0, 0]],
            [[1, 1], [1, 1]], [[-1, -1e-10], [3, -1e-10]])]
        for region in regions:
            for path in paths:
                expected, actual = relation_oracle(region, path), region.relation(path)
                self.assertEqual(expected['boundary_touched'], actual['boundary_touched'])
                for key in ('inside_length', 'total_length', 'inside_ratio'):
                    self.assertAlmostEqual(expected[key], actual[key], places=11)
        for lines in (PolylineSet([rng.uniform(-2, 4, (19, 2))]),
                      PolylineSet([[[0, 0], [2, 0]], [[1, 1]]]), PolylineSet([])):
            for path in paths:
                self.assertEqual(minimum_distance_oracle(lines, path), lines.minimum_distance(path))
                self.assertAlmostEqual(coverage_oracle(lines, path, .4), lines.coverage(path, .4), places=14)

    def test_pruning_keeps_two_endpoint_tolerance_extensions(self):
        # Each segment may extend EPS toward the intersection: their bboxes
        # can therefore be almost 2*EPS apart without _cuts rejecting contact.
        for gap, slope in ((1.2e-9, 1.), (1.98e-9, .1)):
            for direction in (1., -1.):
                for swapped in (False, True):
                    transform = lambda p: (np.asarray(p, float)*[direction, 1.])[:, ::-1] if swapped else np.asarray(p, float)*[direction, 1.]
                    red = transform([[gap, 0], [1, -slope]])
                    path = transform([[-1, -slope], [0, 0]])
                    lines = PolylineSet([red])
                    self.assertEqual(minimum_distance_oracle(lines, path), 0.)
                    self.assertEqual(lines.minimum_distance(path), 0.)


if __name__ == '__main__':
    if '--benchmark' in sys.argv:
        benchmark()
    else:
        unittest.main()
