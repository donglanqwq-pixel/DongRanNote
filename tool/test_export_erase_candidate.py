from pathlib import Path
import sys
import unittest

sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
from ml_workspace.research.export_candidate import primary_fit_indices


class ExportCandidateTest(unittest.TestCase):
    def test_full_fit_still_excludes_supplementary_positives(self):
        rows=[{'label':0},{'label':1,'annotation_author_id':'p2'},
              {'label':1,'annotation_author_id':'p1'},{'label':0}]
        self.assertEqual(primary_fit_indices(rows).tolist(),[0,2,3])


if __name__=='__main__':
    unittest.main()
