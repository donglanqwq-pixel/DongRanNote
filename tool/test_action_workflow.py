import json
from copy import deepcopy
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from ml_workspace.datasets.action_workflow import adjust, extract, load_ready, write_new, score


class ActionWorkflowTest(unittest.TestCase):
    def setUp(self):
        scratch = Path('build/action-workflow-tests')
        scratch.mkdir(parents=True, exist_ok=True)
        self.temp = tempfile.TemporaryDirectory(dir=scratch)
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        (self.root/'labels').mkdir()
        self.manifest = self.root/'labels/index.json'
        self.review = dict(status='approved', pending_items=[], approved_preview='preview.json')
        self.data = dict(units=[dict(id='a', group='B1', source_units=['r1', 'r2'],
            associations=[dict(page_id='p', scope_id='s')]),
            dict(id='b', group='B2', source_units=['r3'], associations=[])], scopes=[],
            pages={'p': {'objects': [{'id': 'o'}]}}, source={'manifest': str(self.manifest)})
        self.targets = dict(role='explicit_human_review', queue=[dict(unit='r1',
            page_id='p', object_id='o', kind='body', review_status='confirmed',
            truth='delete_whole', human_decision='delete_whole', source_keys=['p:o','p:s'])])
        self.save(self.manifest, {'artifacts': {'action_cleaning_review': {'path': 'review.json'},
                                              'current_range_review': {'path': 'targets.json'}}})
        self.save(self.root/'review.json', self.review)
        self.save(self.root/'preview.json', self.data)
        self.save(self.root/'targets.json', self.targets)

    def save(self, path, value):
        path.write_text(json.dumps(value), encoding='utf-8')

    def extracted(self):
        with patch('ml_workspace.datasets.action_workflow.build_fixture', return_value=deepcopy(self.data)):
            return extract(str(self.manifest))

    def test_complete_flow_preserves_data_and_groups_source_book(self):
        source = self.extracted()
        result = adjust(source, self.targets)
        self.assertEqual(source['units'], result['units'])
        self.assertEqual(result['adjustment']['reviewed_targets']['queue'][0]['unit'], 'a')
        self.assertEqual(result['adjustment']['folds'][0]['test_actions'], ['a'])
        out = self.root/'ready.json.gz'
        write_new(out, result)
        self.assertEqual(load_ready(out), result)
        with self.assertRaises(FileExistsError):
            write_new(out, result)

    def test_pending_cleaning_and_source_drift_are_rejected(self):
        self.review['pending_items'] = ['needs visual review']
        self.save(self.root/'review.json', self.review)
        with self.assertRaisesRegex(ValueError, 'visual cleaning'):
            self.extracted()
        self.review['pending_items'] = []
        self.save(self.root/'review.json', self.review)
        changed = deepcopy(self.data)
        changed['units'][0]['group'] = 'B3'
        with patch('ml_workspace.datasets.action_workflow.build_fixture', return_value=changed):
            with self.assertRaisesRegex(ValueError, 'Sources or cleaning decisions changed'):
                extract(str(self.manifest))

    def test_unreviewed_geometry_change_and_invalid_target_are_rejected(self):
        source = self.extracted()
        source['units'][0]['source_units'].append('new')
        with self.assertRaisesRegex(ValueError, 'outside its reviewed'):
            adjust(source, self.targets)
        source = self.extracted()
        self.targets['queue'][0]['source_keys'] = ['p:wrong']
        with self.assertRaisesRegex(ValueError, 'approved review'):
            adjust(source, self.targets)

    def test_target_changes_and_nonexistent_body_are_rejected(self):
        source = self.extracted()
        result = adjust(source, self.targets)
        result['adjustment']['reviewed_targets']['queue'] = []
        path = self.root/'ready.json'
        self.save(path, result)
        with self.assertRaisesRegex(ValueError, 'approved review'):
            load_ready(path)
        self.targets['queue'][0]['object_id'] = 'missing'
        self.targets['queue'][0]['source_keys'] = ['p:missing','p:s']
        self.save(self.root/'targets.json', self.targets)
        with self.assertRaisesRegex(ValueError, 'nonexistent body'):
            adjust(source, self.targets)

    def test_manifest_spelling_does_not_change_content_and_folds_are_unique(self):
        changed = deepcopy(self.data)
        changed['source']['manifest'] = str(self.manifest.resolve())
        with patch('ml_workspace.datasets.action_workflow.build_fixture', return_value=changed):
            source = extract(str(self.manifest.resolve()))
        result = adjust(source, self.targets)
        result['adjustment']['folds'].append(deepcopy(result['adjustment']['folds'][0]))
        path = self.root/'ready.json'
        self.save(path, result)
        with self.assertRaisesRegex(ValueError, 'source-book folds'):
            load_ready(path)

    def test_leakage_and_unadjusted_input_are_rejected(self):
        path = self.root/'ready.json'
        source = self.extracted()
        self.save(path, source)
        with self.assertRaisesRegex(ValueError, 'adjusted action'):
            load_ready(path)
        result = adjust(source, self.targets)
        result['adjustment']['folds'][0]['train_actions'] = ['a']
        self.save(path, result)
        with self.assertRaisesRegex(ValueError, 'split leakage'):
            load_ready(path)

    def test_partial_replay_cannot_be_scored_as_complete_dataset(self):
        with self.assertRaisesRegex(ValueError, 'every adjusted action'):
            score(self.data, {'units': [{'id': 'a'}]})


if __name__ == '__main__':
    unittest.main()
