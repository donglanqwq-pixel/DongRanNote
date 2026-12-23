from pathlib import Path
import sys
import unittest
import numpy as np

sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
from ml_workspace.research.temporal_geometry import FEATURE_NAMES, extract_temporal


class TemporalGeometryTest(unittest.TestCase):
    def test_straight_progression_has_no_long_lag_repeat(self):
        f = extract_temporal([[0,0],[10,0]])
        self.assertEqual(f['long_lag_parallel_overlap_25'],0)
        self.assertEqual(f['long_lag_parallel_overlap_40'],0)
        self.assertAlmostEqual(f['quarter_centroid_progress'],1)
        self.assertAlmostEqual(f['quarter_centroid_path'],.75)
        self.assertAlmostEqual(f['mean_quarter_diameter'],.25)

    def test_sweeps_return_to_earlier_space_but_progressing_loops_do_not(self):
        sweeps = [[0,0],[10,0],[0,0],[10,0],[0,0],[10,0]]
        t = np.linspace(0,6*np.pi,400)
        writing = np.column_stack([t+np.sin(t),np.cos(t)])
        a,b = extract_temporal(sweeps),extract_temporal(writing)
        self.assertGreater(a['long_lag_parallel_overlap_40'],.3)
        self.assertGreater(a['mean_quarter_diameter'],b['mean_quarter_diameter'])
        self.assertLess(a['quarter_centroid_progress'],b['quarter_centroid_progress'])
        # Odd sweep phases can move quarter centers further than handwriting.
        # Centroid path alone is therefore not a monotonic class discriminator.
        self.assertGreater(a['quarter_centroid_path'],b['quarter_centroid_path'])

    def test_similarity_and_nonuniform_extra_samples(self):
        p = np.array([[0,0],[3,1],[0,2],[3,3],[0,4]],float)
        f = extract_temporal(p)
        rotation = np.array([[np.cos(.42),-np.sin(.42)],[np.sin(.42),np.cos(.42)]])
        changed = extract_temporal(p@rotation.T*8+[50,-30])
        np.testing.assert_allclose([f[n] for n in FEATURE_NAMES],[changed[n] for n in FEATURE_NAMES],atol=1e-9)
        dense = np.vstack([p[0]+(p[1]-p[0])*np.linspace(0,1,123)[:,None],p[2:]])
        changed = extract_temporal(dense)
        np.testing.assert_allclose([f[n] for n in FEATURE_NAMES],[changed[n] for n in FEATURE_NAMES],atol=1e-9)

    def test_missing_and_sampling_collapse_are_not_false_features(self):
        for p in ([],[[1,1]],[[0,0],[0,0]],[[0,float('nan')],[1,0]],
                  [[0,0],[1,0],[1,1],[0,1]]*127+[[0,0]]):
            self.assertIsNone(extract_temporal(p))


if __name__=='__main__':
    unittest.main()
