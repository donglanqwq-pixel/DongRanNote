from copy import deepcopy
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from ml_workspace.datasets.action_workflow import extract
from ml_workspace.research.independent_book_intake import build_fixture, match_body


class IndependentBookIntakeTest(unittest.TestCase):
    def test_body_remapping_allows_only_exact_ordered_compaction(self):
        points = [[x, x, x * 10, .5, 0, 0] for x in range(5)]
        original = {'pages': [dict(width=100, height=100, objects=[
            dict(id='old', color=0xff233346, type='ink', points=points)])]}
        annotated = deepcopy(original)
        obj = annotated['pages'][0]['objects'][0]
        obj.update(id='new', points=[points[i] for i in [0, 2, 4]], inkCompacted=True)
        mapping = match_body(original, annotated)
        self.assertEqual(mapping[0]['annotation_samples'], 3)
        for field, value in [('color', 0xff223346), ('points', [points[1], points[4]]),
                             ('points', [points[0], points[3], points[2], points[4]])]:
            changed = deepcopy(annotated)
            changed['pages'][0]['objects'][0][field] = value
            with self.assertRaises(ValueError):
                match_body(original, changed)

    def test_independent_extraction_keeps_the_approval_comparison(self):
        with tempfile.TemporaryDirectory(dir='build') as directory:
            root = Path(directory).resolve()
            (root / 'labels').mkdir()
            data = dict(source={'manifest': 'reviewed-path'}, units=[dict(group='heldout')])
            files = {
                'labels/index.json': dict(artifacts={
                    'independent_book_recipe': {'path': 'recipe.json'},
                    'action_cleaning_review': {'path': 'review.json'}}),
                'review.json': dict(status='approved', pending_items=[], approved_preview='preview.json'),
                'preview.json': data,
            }
            for name, value in files.items():
                (root / name).write_text(json.dumps(value), encoding='utf-8')
            with patch('ml_workspace.research.independent_book_intake.build_fixture',
                       return_value=deepcopy(data)):
                result = extract(root / 'labels/index.json')
                self.assertEqual(result['workflow']['scope'], 'heldout')
            changed = deepcopy(data)
            changed['units'].append(dict(group='other'))
            with patch('ml_workspace.research.independent_book_intake.build_fixture', return_value=changed):
                with self.assertRaisesRegex(ValueError, 'Sources or cleaning decisions changed'):
                    extract(root / 'labels/index.json')

    def test_source_recipe_rejects_unreviewed_associations_and_inventory_drift(self):
        with tempfile.TemporaryDirectory(dir='build') as directory:
            root = Path(directory).resolve()
            (root / 'labels').mkdir()
            manifest = root / 'labels/index.json'
            manifest.write_text(json.dumps(dict(artifacts={
                'independent_book_recipe': {'path': 'recipe.json'}})), encoding='utf-8')
            recipe = dict(schema='dongran.independent-book-recipe.v1', group='heldout', participant_id='p1',
                          body_source='body.bin', annotation_source='annotation.bin',
                          intake='intake.json', associations='associations.json')
            for name, value in [('recipe.json', recipe), ('intake.json', {'pages': 1}),
                                ('associations.json', {'status': 'pending'})]:
                (root / name).write_text(json.dumps(value), encoding='utf-8')
            for name in ['body.bin', 'annotation.bin']:
                (root / name).write_bytes(b'synthetic')
            with patch('ml_workspace.research.independent_book_intake.prepare', return_value={'pages': 2}):
                with self.assertRaisesRegex(ValueError, 'inventory changed'):
                    build_fixture(manifest)
            with patch('ml_workspace.research.independent_book_intake.prepare', return_value={'pages': 1}):
                with self.assertRaisesRegex(ValueError, 'association review'):
                    build_fixture(manifest)


if __name__ == '__main__':
    unittest.main()
