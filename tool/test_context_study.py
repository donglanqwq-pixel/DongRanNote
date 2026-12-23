import gzip
import json
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from ml_workspace.research.context_study import extract_context


class ContextStudyTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.rows = [{'row_id': 'n', 'label': 0, 'points': [[-1, 0], [1, 0]]},
                     {'row_id': 'p', 'label': 1, 'points': [[-1, 0], [1, 0]]}]
        self.index = {
            'schema_version': 1, 'coordinates': 'page_local',
            'pages': {'page': {'strokes': [
                {'object_id': 'earlier', 'source_index': 0, 'points': [[0, 0]],
                 'bounds': [0, 0, 0, 0], 'locked': False, 'opacity': 1},
                {'object_id': 'current', 'source_index': 1, 'points': [[-1, 0], [1, 0]],
                 'bounds': [-1, 0, 1, 0], 'locked': False, 'opacity': 1},
            ]}},
            'bindings': {
                'n': {'page_key': 'page', 'prefix_count': 1, 'context_order_policy': 'negative_page_prefix', 'context_status': 'resolved'},
                'p': {'page_key': 'page', 'prefix_count': None, 'context_order_policy': 'positive_original_body', 'context_status': 'resolved'},
            },
        }

    def extract(self):
        path = self.root/'context.gz'
        with gzip.open(path, 'wt', encoding='utf-8') as stream:
            json.dump(self.index, stream)
        return extract_context(self.rows, path, self.root/'output')

    def test_negative_prefix_and_positive_body_are_distinct(self):
        rows = self.extract()
        self.assertEqual([r['neighbors'] for r in rows], [1, 2])
        self.assertEqual(rows[0]['features']['touched_body_dots'], 1)
        self.assertIsNone(rows[0]['feature_missing_reason'])

    def test_unresolved_is_not_observed_empty(self):
        self.index['bindings']['n'].update(context_status='missing', context_missing_reason='missing-source', page_key=None)
        rows = self.extract()
        self.assertIsNone(rows[0]['neighbors'])
        self.assertEqual(rows[0]['feature_missing_reason'], 'missing-source')
        self.assertTrue(all(v is None for v in rows[0]['features'].values()))

    def test_temporal_policy_mismatch_is_rejected(self):
        self.index['bindings']['n']['prefix_count'] = None
        with self.assertRaisesRegex(ValueError, 'temporal policy'):
            self.extract()

    def test_index_must_cover_exact_rows(self):
        del self.index['bindings']['p']
        with self.assertRaisesRegex(ValueError, 'binding IDs'):
            self.extract()


if __name__ == '__main__':
    unittest.main()
