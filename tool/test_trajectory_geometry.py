"""Synthetic mathematical checks only; never opens a handwriting corpus."""
from __future__ import annotations

import json
import math
from pathlib import Path
import sys
import time
import unittest

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from ml_workspace.research.trajectory_geometry import FEATURE_NAMES, extract_geometry, proper_crossings

EVIDENCE = Path(__file__).resolve().parents[1] / "artifacts/reports/verification/expanded-corpus-20261117/morphology-v2/geometry"


def fixtures():
    t = np.linspace(0, 2 * math.pi, 257)
    return {
        "line": np.array([[0., 0.], [1., 0.]]),
        "dense_line": np.column_stack([np.linspace(0, 1, 301), np.zeros(301)]),
        "circle": np.column_stack([np.cos(t), np.sin(t)]),
        "cursive": np.column_stack([t / 3 + 0.5 * np.sin(3 * t), 0.5 * np.cos(3 * t)]),
        "retracing": np.array([[0., 0.], [1., 0.], [0., 0.], [1., 0.], [0., 0.], [1., 0.]]),
        "bow": np.array([[-1., -1.], [1., 1.], [-1., 1.], [1., -1.]]),
    }


class GeometryTests(unittest.TestCase):
    def test_resampling_collapse_similarity_missing(self):
        # Exactly 127 unit-square circuits alias to one point at N=128.
        loop = np.array([[0., 0.], [1., 0.], [1., 1.], [0., 1.]])
        points = np.vstack([np.tile(loop, (127, 1)), loop[0]])
        transforms = ((0., 1., [0, 0]), (0.37, 1., [0, 0]),
                      (0.37, 37., [27, -91]), (1.93, 0.001, [27, -91]),
                      (0., 0.001, [27, -91]), (-2.5, 2., [-10, 30]))
        results = []
        for theta, scale, shift in transforms:
            rotation = np.array([[math.cos(theta), -math.sin(theta)],
                                 [math.sin(theta), math.cos(theta)]])
            value = extract_geometry(points @ rotation.T * scale + shift)
            self.assertIsNone(value, (theta, scale, shift))
            results.append(dict(theta=theta, scale=scale, shift=shift, missing=value is None))
        # Finite inputs whose origin subtraction overflows are missing too.
        self.assertIsNone(extract_geometry([[-1e308, 0], [1e308, 0]]))
        EVIDENCE.mkdir(parents=True, exist_ok=True)
        (EVIDENCE / "collapse-regression.json").write_text(
            json.dumps({"sample_count": 128, "square_circuits": 127,
                        "transforms": results, "overflow_missing": True}, indent=2) + "\n",
            encoding="utf-8")

    def test_invalid_and_duplicates(self):
        for p in ([], [[1, 1]], [[1, 1], [1, 1]], [[0, 0], [float("nan"), 1]], [[0, 0], [1, float("inf")]], [1, 2]):
            self.assertIsNone(extract_geometry(p))
        self.assertEqual(extract_geometry([[0, 0], [0, 0], [1, 0]]), extract_geometry([[0, 0], [1, 0]]))
        with self.assertRaises(ValueError):
            extract_geometry([[0, 0], [1, 0]], 96)

    def test_sparse_line(self):
        f = fixtures()
        a, b = extract_geometry(f["line"]), extract_geometry(f["dense_line"])
        for key in FEATURE_NAMES:
            self.assertAlmostEqual(a[key], b[key], places=10, msg=key)
        self.assertEqual(a["relative_length"], 1.)
        self.assertEqual(a["self_crossings"], 0.)
        self.assertEqual(a["overlap_r02"], 0.)

    def test_proper_crossings(self):
        horizontal = [[-1, 0], [1, 0]]
        vertical = [[0, -1], [0, 1]]
        event = proper_crossings(horizontal, vertical)
        self.assertEqual(len(event), 1)
        self.assertEqual(event[0], dict(arc_a=1., arc_b=1., position=[0., 0.]))
        self.assertEqual(len(proper_crossings([[-1, 0], [0, 0], [1, 0]], [[0, -1], [0, 0], [0, 1]])), 1)
        self.assertEqual(proper_crossings(horizontal, [[-1, 1], [0, 0], [1, 1]]), [])
        self.assertEqual(proper_crossings(horizontal, [[0, 0], [0, 1]]), [])
        self.assertEqual(proper_crossings(horizontal, [[-0.5, 0], [0.5, 0]]), [])
        self.assertEqual(proper_crossings([[0, 0], [1, 1], [2, 0]]), [])
        self.assertEqual(proper_crossings(fixtures()["circle"]), [])
        self.assertEqual(len(proper_crossings(fixtures()["bow"])), 1)
        # One branch visits the origin twice: same space, different time pairs.
        repeated = [[0, -1], [0, 1], [2, 1], [2, -1], [0, -1], [0, 1]]
        events = proper_crossings(horizontal, repeated)
        self.assertEqual(len(events), 2)
        self.assertNotEqual(events[0]["arc_b"], events[1]["arc_b"])
        self.assertEqual(events[0]["position"], events[1]["position"])
        self_repeated = [[-1, 0], [1, 0], [2, 1], [0, 1], [0, -1], [2, -1], [2, 2], [0, 2], [0, -2]]
        origin_events = [e for e in proper_crossings(self_repeated) if np.linalg.norm(e["position"]) < 1e-10]
        self.assertEqual(len(origin_events), 2)
        self.assertNotEqual(origin_events[0]["arc_b"], origin_events[1]["arc_b"])
        # Closed path's seam is a vertex, counted once when genuinely transverse.
        diamond = [[0, 1], [1, 0], [0, -1], [-1, 0], [0, 1]]
        self.assertEqual(len(proper_crossings(diamond, [[-2, 1], [2, 1]])), 0)
        self.assertEqual(len(proper_crossings(diamond, [[0, 2], [0, -2]])), 2)
        # Exact isotropic cloud exercises the canonical-PCA tie rule.
        square = np.array([[0, 0], [1, 0], [1, 1], [0, 1], [0, 0]], dtype=float)
        theta = 0.73
        rotation = np.array([[math.cos(theta), -math.sin(theta)], [math.sin(theta), math.cos(theta)]])
        base = proper_crossings(square, [[-1, 0.5], [2, 0.5]])
        moved = proper_crossings(square @ rotation.T * 7 + 3, np.array([[-1, 0.5], [2, 0.5]]) @ rotation.T * 7 + 3)
        self.assertEqual(len(base), len(moved))
        for a, b in zip(base, moved):
            self.assertAlmostEqual(a["arc_a"] * 7, b["arc_a"])
            self.assertAlmostEqual(a["arc_b"] * 7, b["arc_b"])

    def test_overlap_and_structure(self):
        f = {k: extract_geometry(p) for k, p in fixtures().items()}
        self.assertGreater(f["retracing"]["overlap_r02"], 0.7)
        self.assertGreater(f["retracing"]["parallel_overlap_r02"], 0.7)
        self.assertGreater(f["retracing"]["packing_r05"], 4 * f["line"]["packing_r05"])
        self.assertEqual(f["retracing"]["self_crossings"], 0)
        self.assertEqual(f["circle"]["self_crossings"], 0)
        self.assertGreater(f["cursive"]["self_crossings"], 0)
        self.assertEqual(f["bow"]["self_crossings"], 1)
        # A single transverse crossing does not mark an entire segment covered.
        self.assertLess(f["bow"]["overlap_r02"], 0.08)
        self.assertLess(f["bow"]["parallel_overlap_r02"], f["bow"]["overlap_r02"])

    def test_finite_and_fraction_ranges(self):
        for p in fixtures().values():
            f = extract_geometry(p)
            self.assertEqual(list(f), FEATURE_NAMES)
            self.assertTrue(all(math.isfinite(v) for v in f.values()))
            for k, v in f.items():
                self.assertGreaterEqual(v, 0, k)
                if k.startswith(("overlap_", "parallel_overlap_")):
                    self.assertLessEqual(v, 1, k)
            for prefix in ("overlap_", "parallel_overlap_", "footprint_"):
                self.assertLessEqual(f[prefix + "r02"], f[prefix + "r05"])
                self.assertLessEqual(f[prefix + "r05"], f[prefix + "r10"])

    def test_similarity_invariance(self):
        cases = fixtures()
        cases["square"] = np.array([[0, 0], [1, 0], [1, 1], [0, 1], [0, 0]], dtype=float)
        for name, p in cases.items():
            a = extract_geometry(p)
            for theta, scale in ((0.37, 0.001), (1.93, 37.), (-2.5, 2.)):
                rotation = np.array([[math.cos(theta), -math.sin(theta)], [math.sin(theta), math.cos(theta)]])
                b = extract_geometry(p @ rotation.T * scale + [27, -91])
                for key in FEATURE_NAMES:
                    # Canonical raster is identical except potential boundary pixels.
                    tolerance = 0.001 if key.startswith("footprint_") else 1e-7
                    self.assertAlmostEqual(a[key], b[key], delta=tolerance, msg=f"{name}: {key}")

    def test_sampling_diagnostic_semantics(self):
        for name, p in fixtures().items():
            fs = [extract_geometry(p, n) for n in (64, 128, 256)]
            self.assertEqual(len({f["self_crossings"] for f in fs}), 1, name)
            for f in fs:
                self.assertGreaterEqual(f["relative_length"], 1 - 1e-12)
            if name == "line":
                for f in fs:
                    self.assertAlmostEqual(f["relative_length"], 1.)
                    # Analytic capsule area 2rL + pi*r², normalized D=L=1.
                    for suffix, radius in (("02", 0.02), ("05", 0.05), ("10", 0.10)):
                        pixel_half_diagonal = math.sqrt(2) / 256
                        boundary_bound = (2 + 2 * math.pi * radius) * pixel_half_diagonal + math.pi * pixel_half_diagonal**2
                        self.assertAlmostEqual(f["footprint_r" + suffix], 2 * radius + math.pi * radius**2, delta=boundary_bound)


def report():
    results = {}
    for name, p in fixtures().items():
        results[name] = {}
        for n in (64, 128, 256):
            start = time.perf_counter()
            values = extract_geometry(p, n)
            results[name][str(n)] = {"features": values, "elapsed_ms": (time.perf_counter() - start) * 1000}
    EVIDENCE.mkdir(parents=True, exist_ok=True)
    (EVIDENCE / "synthetic-diagnostics.json").write_text(json.dumps(results, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")


if __name__ == "__main__":
    started = time.perf_counter()
    suite = unittest.defaultTestLoader.loadTestsFromTestCase(GeometryTests)
    result = unittest.TextTestRunner(verbosity=2).run(suite)
    report()
    print(f"Synthetic checks and diagnostics elapsed: {time.perf_counter() - started:.3f}s")
    sys.exit(0 if result.wasSuccessful() else 1)
