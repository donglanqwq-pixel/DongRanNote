from copy import deepcopy
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from ml_workspace.research.target_associations import associate


class TargetAssociationsTest(unittest.TestCase):
    def fixture(self):
        def annotation(identifier, kind, points):
            return {'source_key': identifier, 'page_id': 'page', 'kind': kind,
                    'raw_object': {'id': identifier, 'points': [[x, y, i*10, .5, 0, 0] for i, (x, y) in enumerate(points)]}}
        note = {'annotation_set_id': 'strict', 'annotation_author_id': 'p1', 'body_group': 'B1',
                'notebook_id': 'note', 'pages': [{'page_id': 'page', 'doc_offset': [0, 0]}],
                'annotations': [annotation('r1', 'red', [[2, 5], [8, 5]]),
                                annotation('r2', 'red', [[12, 5], [18, 5]]),
                                annotation('r3', 'red', [[2, 5], [18, 5]])]}
        targets = {k: note[k] for k in ('annotation_set_id', 'annotation_author_id', 'body_group')}
        targets.update(role='strict_reference_derived_enclosure', source={'notebook_id': 'note'},
                       scopes=[{'scope_id': key, 'usable_for_enclosure': True,
                                'points_doc': [[x, 0], [x+10, 0], [x+10, 10], [x, 10], [x, 0]]}
                               for key, x in [('s1', 0), ('s2', 10)]],
                       bodies=[{'body_key': key, 'target': 'delete_whole', 'enclosing_scope_ids': [scope]}
                               for key, scope in [('b1', 's1'), ('b2', 's2')]])
        rows = [{'row_id': a['source_key'], 'label': 1, 'evaluation_role': 'strict_standard',
                 'annotation_set_id': 'strict', 'annotation_author_id': 'p1',
                 'points': [p[:2] for p in a['raw_object']['points']]} for a in note['annotations']]
        provenance = {r['row_id']: {'notebook_id': 'note', 'page_id': 'page', 'raw_object_ids': [r['row_id']]}
                      for r in rows}
        return note, targets, rows, provenance

    def test_page_targets_are_not_assigned_to_every_red_unit(self):
        args = self.fixture()
        before = deepcopy(args)
        result = associate(*args)
        rows = result['associations']
        self.assertEqual(rows[0]['reference_body_keys'], ['b1'])
        self.assertEqual(rows[1]['reference_body_keys'], ['b2'])
        self.assertEqual(rows[2]['state'], 'ambiguous_scopes')
        self.assertIsNone(rows[2]['reference_body_keys'])
        self.assertEqual(result['summary']['distinct_assigned_reference_bodies'], 2)
        self.assertEqual(args, before)

    def test_no_scope_and_unusable_scope_have_no_fallback(self):
        note, targets, rows, provenance = self.fixture()
        targets['scopes'][0]['usable_for_enclosure'] = False
        result = associate(note, targets, rows, provenance)
        self.assertEqual(result['associations'][0]['state'], 'no_usable_scope')
        self.assertIsNone(result['associations'][0]['reference_body_keys'])

    def test_source_role_and_notebook_identity_cannot_be_mixed(self):
        for change in ('role', 'author', 'notebook', 'provenance'):
            note, targets, rows, provenance = self.fixture()
            if change == 'role':
                rows[0]['evaluation_role'] = 'nonstandard_test'
            elif change == 'author':
                targets['annotation_author_id'] = 'p2'
            elif change == 'notebook':
                targets['source']['notebook_id'] = 'other'
            else:
                provenance['r1']['notebook_id'] = 'other'
            with self.subTest(change=change), self.assertRaises(ValueError):
                associate(note, targets, rows, provenance)

    def test_every_source_red_occurs_once_with_exact_seam_point_count(self):
        note, targets, rows, provenance = self.fixture()
        with self.assertRaisesRegex(ValueError, 'Every red'):
            associate(note, targets, rows[:-1], provenance)
        rows[0]['points'].append([9, 5])
        with self.assertRaisesRegex(ValueError, 'point count'):
            associate(note, targets, rows, provenance)

    def test_page_offset_is_applied_to_red_geometry(self):
        note, targets, rows, provenance = self.fixture()
        note['pages'][0]['doc_offset'] = [30, 124]
        for scope in targets['scopes']:
            scope['points_doc'] = [[x+30, y+124] for x, y in scope['points_doc']]
        result = associate(note, targets, rows, provenance)
        self.assertEqual(result['associations'][0]['reference_body_keys'], ['b1'])
        self.assertEqual(result['associations'][1]['reference_body_keys'], ['b2'])

    def test_stale_or_substituted_xy_is_rejected(self):
        note, targets, rows, provenance = self.fixture()
        rows[0]['points'] = [[12, 5], [18, 5]]
        with self.assertRaisesRegex(ValueError, 'source geometry'):
            associate(note, targets, rows, provenance)
        note, targets, rows, provenance = self.fixture()
        note['annotations'][0]['raw_object']['position'] = [10, 0]
        with self.assertRaisesRegex(ValueError, 'source geometry'):
            associate(note, targets, rows, provenance)

    def test_joined_sources_need_real_seams_not_just_point_counts(self):
        note, targets, rows, provenance = self.fixture()
        first = note['annotations'][0]
        first['raw_object']['points'] = [[2, 5, 0, .5, 0, 0], [5, 5, 10, .5, 0, 0]]
        second = deepcopy(first)
        second.update(source_key='r1b')
        second['raw_object'].update(id='r1b', points=[[5, 5, 10, .5, 0, 0], [8, 5, 20, .5, 0, 0]])
        note['annotations'].append(second)
        provenance['r1']['raw_object_ids'].append('r1b')
        rows[0]['points'] = [[2, 5], [5, 5], [8, 5]]
        self.assertEqual(associate(note, targets, rows, provenance)['associations'][0]['reference_body_keys'], ['b1'])
        for column, value in ((0, 6), (2, 11), (3, .8)):
            changed = deepcopy(second['raw_object']['points'])
            old = second['raw_object']['points']
            changed[0][column] = value
            second['raw_object']['points'] = changed
            with self.subTest(column=column), self.assertRaisesRegex(ValueError, 'exact-seam'):
                associate(note, targets, rows, provenance)
            second['raw_object']['points'] = old


if __name__ == '__main__':
    unittest.main()
