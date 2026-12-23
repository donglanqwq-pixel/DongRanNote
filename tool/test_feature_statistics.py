"""Synthetic-only descriptive statistics checks."""
import json
from pathlib import Path
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from ml_workspace.research.statistics_report import describe, eigensystem, run, univariate_auc, _feature_rows


class FeatureStatisticsTest(unittest.TestCase):
    def rows(self):
        return [dict(row_id=str(i), label=int(p != 'normal'), book_group=g,
                     **({'annotation_author_id': p} if p != 'normal' else {}))
                for i, (p, g) in enumerate([('normal', 'A'), ('p1', 'A'), ('p2', 'A'),
                                             ('normal', 'B'), ('p1', 'B'), ('p2', 'C')])]

    def test_auc_ties_direction_missing_and_absent_class(self):
        self.assertEqual(univariate_auc([2, 2], [2, 2]), .5)
        self.assertEqual(univariate_auc([2, 3], [0, 1]), 1)
        self.assertEqual(univariate_auc([0, 1], [2, 3]), 0)
        self.assertEqual(univariate_auc([np.nan, 2], [np.inf, 0]), 1)
        self.assertIsNone(univariate_auc([], [1]))
        self.assertIsNone(univariate_auc([np.nan], [1]))

    def test_diagonal_spectrum(self):
        report, vectors = eigensystem(np.diag([1., 4., 0.]))
        np.testing.assert_allclose(report['eigenvalues'], [4, 1, 0])
        np.testing.assert_allclose(report['explained_ratio'], [.8, .2, 0])
        self.assertEqual(report['trace'], 5)
        self.assertEqual(report['numerical_rank'], 2)
        self.assertAlmostEqual(report['entropy_effective_rank'], np.exp(-.8*np.log(.8)-.2*np.log(.2)))
        np.testing.assert_allclose(vectors.T @ vectors, np.eye(3))

    def test_missing_constant_and_p2_do_not_manufacture_rank_or_change_fit(self):
        x = np.array([[0, np.nan, 5], [1, np.nan, 5], [100, 300, 700],
                      [2, np.nan, 5], [np.nan, np.nan, 5], [-100, -300, -700]], float)
        report, prep, vectors, _ = describe(self.rows(), x, ['variable', 'missing', 'constant'])
        self.assertEqual(report['pca']['numerical_rank'], 1)
        self.assertTrue(report['features']['missing']['all_missing_main'])
        self.assertTrue(report['features']['constant']['constant_main'])
        self.assertEqual(report['correlation']['feature_names'], ['variable'])
        self.assertEqual(report['features']['variable']['main']['missing_rate'], .25)
        self.assertIsNone(report['features']['variable']['auc']['p2']['by_body_group']['B'])
        self.assertEqual(report['features']['variable']['auc']['p2']['macro_nonempty_groups'], 1)
        changed = x.copy()
        changed[[2, 5]] = [[1e12, -1e12, 0], [-1e12, 1e12, 0]]
        other, prep2, vectors2, _ = describe(self.rows(), changed, ['variable', 'missing', 'constant'])
        self.assertEqual(report['pca'], other['pca'])
        self.assertEqual(report['preprocessing'], other['preprocessing'])
        np.testing.assert_array_equal(vectors, vectors2)
        np.testing.assert_array_equal(prep.means, prep2.means)
        json.dumps(report, allow_nan=False)

    def test_zero_rank_and_correlated_columns(self):
        report, *_ = describe(self.rows(), np.ones((6, 2)), ['a', 'b'])
        self.assertEqual(report['pca']['numerical_rank'], 0)
        self.assertEqual(report['pca']['entropy_effective_rank'], 0)
        self.assertEqual(report['correlation']['matrix'], [])
        report, *_ = describe(self.rows(), np.column_stack([np.arange(6), np.arange(6)*2]), ['a', 'b'])
        self.assertEqual(len(report['correlation']['absolute_at_least_0_9']), 1)

    def test_checkpoint_order_and_columns_are_exact(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / 'features.jsonl'
            entries = [{'row_id': row['row_id'], 'features': {'a': None}} for row in self.rows()]
            path.write_text('\n'.join(json.dumps(e) for e in entries), encoding='utf-8')
            self.assertTrue(np.isnan(_feature_rows(path, self.rows(), ['a'])).all())
            entries.reverse()
            path.write_text('\n'.join(json.dumps(e) for e in entries), encoding='utf-8')
            with self.assertRaisesRegex(ValueError, 'order'):
                _feature_rows(path, self.rows(), ['a'])

    def test_existing_output_rejected_before_loading(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / 'keep'
            path.write_text('unchanged', encoding='utf-8')
            with patch('ml_workspace.research.statistics_report.load_study') as load:
                with self.assertRaises(FileExistsError):
                    run('not-read', 'not-read', folder)
                load.assert_not_called()
            self.assertEqual(path.read_text(encoding='utf-8'), 'unchanged')

    def test_synthetic_end_to_end_context_and_compressed_jpgs(self):
        from PIL import Image
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            intrinsic, context, output = [root / name for name in ('intrinsic', 'context', 'output')]
            intrinsic.mkdir()
            context.mkdir()
            (intrinsic / 'evaluation.json').write_text(json.dumps({'feature_names': ['a']}), encoding='utf-8')
            names = ['context_' + str(i) for i in range(9)]
            (context / 'context-extraction.json').write_text(json.dumps({'feature_names': names}), encoding='utf-8')
            for directory, filename, columns in [(intrinsic, 'features.jsonl', ['a']),
                                                  (context, 'context-features.jsonl', names)]:
                entries = [{'row_id': row['row_id'], 'features': {n: i + j for j, n in enumerate(columns)}}
                           for i, row in enumerate(self.rows())]
                (directory / filename).write_text('\n'.join(json.dumps(e) for e in entries), encoding='utf-8')
            with patch('ml_workspace.research.statistics_report.load_study', return_value=SimpleNamespace(rows=self.rows())):
                result = run('synthetic', intrinsic, output, context)
            self.assertEqual(len(result['feature_names']), 10)
            self.assertEqual(result['main_rows'], 4)
            self.assertEqual(json.loads((output / 'statistics.json').read_text(encoding='utf-8')), result)
            self.assertEqual({p.name for p in output.iterdir()}, {'statistics.json', 'eigen-spectrum.jpg', 'pca-overview.jpg'})
            for name in ('eigen-spectrum.jpg', 'pca-overview.jpg'):
                with Image.open(output / name) as img:
                    self.assertEqual(img.format, 'JPEG')
                    self.assertLessEqual(max(img.size), 1600)


if __name__ == '__main__':
    unittest.main()
