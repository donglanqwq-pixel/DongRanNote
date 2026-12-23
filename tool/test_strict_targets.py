from copy import deepcopy
import gzip
import json
from pathlib import Path
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch
from zipfile import ZipFile

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from ml_workspace.research.strict_targets import derive_targets, run


class StrictTargetsTest(unittest.TestCase):
    def derive(self, note, cache):
        return derive_targets(note, cache, research_policy={'roles': {'p1': 'strict_standard', 'p2': 'nonstandard_test'}})

    def fixture(self):
        polygon = [[0, 0], [10, 0], [10, 10], [0, 10], [0, 0]]
        annotation = {'source_key': 'purple', 'page_id': 'page', 'page_index': 0,
                      'kind': 'purple', 'points_page': polygon, 'points_doc': polygon,
                      'raw_object': {'points': [[x, y, i*10, .5, 0, 0]
                                                for i, (x, y) in enumerate(polygon)]}}
        note = {'annotation_set_id': 'strict', 'annotation_author_id': 'p1', 'body_group': 'B1',
                'pages': [{'page_id': 'page', 'page_index': 0, 'height': 100,
                           'doc_offset': [0, 0], 'body_context_key': 'context'}],
                'annotations': [annotation]}
        paths = {'whole': [[2, 2], [8, 8]], 'partial': [[2, 5], [11, 5]],
                 'crossing': [[-1, 5], [11, 5]], 'outside': [[12, 3], [15, 3]],
                 'dot': [[5, 5]], 'boundary': [[0, 2], [0, 8]],
                 'tiny_tail': [[5, 5], [10.000001, 5]],
                 'locked': [[3, 4], [4, 5]], 'hidden': [[3, 4], [4, 5]]}
        cache = {'context': {'strokes': [
            {'object_id': key, 'source_index': i, 'points': points,
             'locked': key == 'locked', 'opacity': 0 if key == 'hidden' else 1}
            for i, (key, points) in enumerate(paths.items())]}}
        return note, cache

    def test_only_enclosed_erasable_ink_is_a_target_without_red_requirement(self):
        note, cache = self.fixture()
        before = deepcopy((note, cache))
        result = self.derive(note, cache)
        bodies = {b['object_id']: b for b in result['bodies']}
        self.assertEqual({k for k, b in bodies.items() if b['target']}, {'whole', 'dot', 'boundary'})
        for key in ('partial', 'crossing', 'tiny_tail'):
            self.assertEqual(bodies[key]['classification'], 'boundary_unresolved')
        self.assertEqual(bodies['outside']['classification'], 'unassigned')
        for key in ('locked', 'hidden'):
            self.assertEqual(bodies[key]['classification'], 'not_erasable')
        self.assertEqual(result['summary']['body_objects'], 9)
        self.assertEqual((note, cache), before)

    def test_closed_vertices_do_not_hide_a_segment_outside_concave_scope(self):
        note, cache = self.fixture()
        polygon = [[0, 0], [10, 0], [10, 3], [3, 3], [3, 10], [0, 10], [0, 0]]
        obj = note['annotations'][0]
        obj.update(points_page=polygon, points_doc=polygon)
        obj['raw_object']['points'] = [[x, y, i*10, .5] for i, (x, y) in enumerate(polygon)]
        cache['context']['strokes'] = [{'object_id': 'bridge', 'source_index': 0,
                                      'points': [[1, 9], [9, 1]], 'locked': False, 'opacity': 1}]
        self.assertIsNone(self.derive(note, cache)['bodies'][0]['target'])

    def test_incomplete_and_degenerate_scopes_do_not_grant_targets(self):
        note, cache = self.fixture()
        obj = note['annotations'][0]
        obj['points_doc'] = obj['points_page'] = [[0, 0], [10, 0], [10, 10]]
        obj['raw_object']['points'] = [[x, y, i*10, .5] for i, (x, y) in enumerate(obj['points_doc'])]
        result = self.derive(note, cache)
        self.assertEqual(result['summary']['usable_scopes'], 0)
        self.assertFalse(any(b['target'] for b in result['bodies']))
        obj['points_doc'] = obj['points_page'] = [[5, 5]]
        obj['raw_object']['points'] = [[5, 5, 0, .5]]
        result = self.derive(note, cache)
        self.assertIn('invalid_scope_geometry', result['scopes'][0]['flags'])
        self.assertFalse(any(b['target'] for b in result['bodies']))

    def test_missing_page_or_duplicate_body_identity_fails(self):
        note, cache = self.fixture()
        with self.assertRaises(ValueError):
            self.derive(note, {})
        cache['context']['strokes'].append(deepcopy(cache['context']['strokes'][0]))
        with self.assertRaisesRegex(ValueError, 'unique'):
            self.derive(note, cache)

    def test_transparent_color_is_not_an_executable_target(self):
        note, cache = self.fixture()
        cache['context']['strokes'][0]['alpha'] = 0
        result = self.derive(note, cache)
        self.assertEqual(result['bodies'][0]['classification'], 'not_erasable')
        self.assertIsNone(result['bodies'][0]['target'])

    def test_helper_requires_explicit_strict_role(self):
        note, cache = self.fixture()
        note['annotation_author_id'] = 'p2'
        with self.assertRaisesRegex(ValueError, 'strict-standard'):
            self.derive(note, cache)
        with self.assertRaisesRegex(ValueError, 'strict-standard'):
            derive_targets(note, cache, research_policy={})

    def test_short_open_endpoint_uses_documented_lasso_closure(self):
        note, cache = self.fixture()
        annotation = note['annotations'][0]
        annotation['points_doc'][-1] = annotation['points_page'][-1] = [0, 4]
        annotation['raw_object']['points'][-1][:2] = [0, 4]
        result = self.derive(note, cache)
        self.assertTrue(result['scopes'][0]['usable_for_enclosure'])
        self.assertEqual(result['bodies'][0]['target'], 'delete_whole')

    def manifest(self, role='strict_standard'):
        return SimpleNamespace(manifest={
            'research_policy': {'roles': {'p1': role}},
            'annotation_sets': {'strict': {
                'annotation_author_id': 'p1', 'body_group': 'B1',
                'red_objects': 0, 'purple_objects': 1,
                'original_annotation': {'path': 'unused', 'status': 'original_reference',
                                        'notebook_id': 'note', 'catalog_record_id': 'source'}}}})

    def test_nonstandard_and_missing_sources_are_rejected_before_reading(self):
        with tempfile.TemporaryDirectory() as tmp:
            output = Path(tmp)/'targets.json.gz'
            with patch('ml_workspace.research.strict_targets.load_study', return_value=self.manifest('nonstandard_test')):
                with self.assertRaisesRegex(ValueError, 'strict-standard'):
                    run('unused', 'strict', output)
            manifest = self.manifest()
            manifest.manifest['annotation_sets']['strict']['original_annotation']['status'] = 'original_annotation_unavailable'
            with patch('ml_workspace.research.strict_targets.load_study', return_value=manifest):
                with self.assertRaisesRegex(ValueError, 'verified source'):
                    run('unused', 'strict', output)
            self.assertFalse(output.exists())

    def test_full_source_pipeline_keeps_complete_body_inventory_and_refuses_overwrite(self):
        note, _ = self.fixture()
        raw = {'id': 'note', 'pages': [{'id': 'page', 'width': 100, 'height': 100, 'objects': [
            {'id': 'purple', 'type': 'ink', 'color': 0xff8030b0, 'width': 100, 'height': 100,
             'points': note['annotations'][0]['raw_object']['points']},
            {'id': 'ink', 'type': 'ink', 'color': 0xff203040, 'points': [[2, 2, 0, .5], [8, 8, 10, .5]]}]}]}
        with tempfile.TemporaryDirectory() as tmp:
            output = Path(tmp)/'targets.json.gz'
            with patch('ml_workspace.research.strict_targets.load_study', return_value=self.manifest()), patch(
                    'ml_workspace.research.strict_targets.load_notebook', return_value=raw):
                summary = run('unused', 'strict', output)
                self.assertEqual(summary['classifications'], {'delete_whole': 1})
                with self.assertRaises(FileExistsError):
                    run('unused', 'strict', output)
            with gzip.open(output, 'rt', encoding='utf-8') as stream:
                result = json.load(stream)
            self.assertFalse(result['canonical_modified'])
            self.assertEqual(result['bodies'][0]['target'], 'delete_whole')
            self.assertEqual(result['source']['catalog_record_id'], 'source')

    def test_registered_notebook_identity_conflict_is_rejected(self):
        with tempfile.TemporaryDirectory() as tmp:
            output = Path(tmp)/'targets.json.gz'
            with patch('ml_workspace.research.strict_targets.load_study', return_value=self.manifest()), patch(
                    'ml_workspace.research.strict_targets.load_notebook', return_value={'id': 'wrong-note'}):
                with self.assertRaisesRegex(ValueError, 'identity conflicts'):
                    run('unused', 'strict', output)
            self.assertFalse(output.exists())

    def test_implicit_archive_identity_is_checked_and_missing_type_matches_decoder(self):
        raw = {'id': 'note', 'pages': [{'id': 'page', 'width': 100, 'height': 100, 'objects': [
            {'id': 'purple', 'color': 0xff8030b0,
             'type': None,
             'points': self.fixture()[0]['annotations'][0]['raw_object']['points']},
            {'id': 'ink', 'type': None, 'color': None, 'opacity': None,
             'points': [[2, 2, 0, .5], [8, 8, 10, .5]]}]}]}
        with tempfile.TemporaryDirectory() as tmp:
            manifest = self.manifest()
            source = manifest.manifest['annotation_sets']['strict']['original_annotation']
            source.pop('notebook_id')
            for wrong_id in (False, True):
                raw['id'] = 'wrong' if wrong_id else 'note'
                archive = Path(tmp)/f'source-{wrong_id}.dlnote'
                with ZipFile(archive, 'w') as z:
                    z.writestr('library.json', json.dumps({'notebooks': ['note']}))
                    z.writestr('notebooks/note.json', json.dumps(raw))
                source['path'] = str(archive)
                output = Path(tmp)/f'targets-{wrong_id}.json.gz'
                with patch('ml_workspace.research.strict_targets.load_study', return_value=manifest):
                    if wrong_id:
                        with self.assertRaisesRegex(ValueError, 'identity conflicts'):
                            run('unused', 'strict', output)
                        self.assertFalse(output.exists())
                    else:
                        self.assertEqual(run('unused', 'strict', output)['classifications'], {'delete_whole': 1})


if __name__ == '__main__':
    unittest.main()
