import importlib.util
import json
import tempfile
import unittest
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('erase_study', ROOT/'ml_workspace/datasets/study.py')
study = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = study
spec.loader.exec_module(study)


class StudyTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)/'datasets'
        (self.root/'labels').mkdir(parents=True)
        (self.root/'processed').mkdir()
        self.rows = [
            {'row_id':'p1','label':1,'book_group':'body-a'},
            {'row_id':'p2','label':1,'book_group':'body-a'},
            {'row_id':'p3','label':1,'book_group':'body-b'},
            {'row_id':'n1','label':0,'book_group':'body-a'},
            {'row_id':'n2','label':0,'book_group':'body-b'},
        ]
        self.manifest = {
            'schema_version':1,'study_id':'synthetic','split_key':'book_group',
            'participants':{'a':{},'b':{}},
            'body_groups':{'body-a':{},'body-b':{}},
            'row_sources':{'rows':{'path':'processed/rows.jsonl','expected_rows':5}},
            'annotation_sets':{
                'old-version':{'annotation_author_id':'a','body_group':'body-a',
                               'row_source_id':'rows','expected_rows':1,'row_ids':['p1']},
                'other-annotator':{'annotation_author_id':'b','body_group':'body-a',
                                   'row_source_id':'rows','expected_rows':1,'row_ids':['p2']},
                'new-version':{'annotation_author_id':'a','body_group':'body-b',
                               'row_source_id':'rows','expected_rows':1,'row_ids':['p3']},
            },
            'expected_counts':{'positive':3,'negative':2},
        }

    def load(self):
        (self.root/'processed/rows.jsonl').write_text(
            ''.join(json.dumps(r)+'\n' for r in self.rows),encoding='utf-8')
        target=self.root/'labels/study.json'
        target.write_text(json.dumps(self.manifest),encoding='utf-8')
        return study.load_study(target)

    def test_same_body_and_multiple_annotators_remain_in_one_fold(self):
        data=self.load()
        train,test=data.held_out('body-a')
        self.assertEqual({r['row_id'] for r in test},{'p1','p2','n1'})
        self.assertEqual({r['row_id'] for r in train},{'p3','n2'})

    def test_versions_do_not_create_another_annotation_author(self):
        data=self.load()
        self.assertEqual(data.summary()['positive_by_annotator'],{'a':2,'b':1})
        negatives=[r for r in data.rows if r['label']==0]
        self.assertTrue(all('annotation_author_id' not in r for r in negatives))
        self.assertEqual(data.summary()['negative'],2)

    def research_policy(self):
        return {'primary_annotator_id':'a',
                'roles':{'a':'strict_standard','b':'nonstandard_test'},
                'nonstandard_use':'diagnostic_test_only'}

    def test_registered_evaluation_roles_preserve_row_identity_and_labels(self):
        self.manifest['research_policy']=self.research_policy()
        data=self.load()
        self.assertEqual([(r['row_id'],r['label']) for r in data.rows],
                         [(r['row_id'],r['label']) for r in self.rows])
        self.assertEqual([r.get('evaluation_role') for r in data.rows],
                         ['strict_standard','nonstandard_test','strict_standard',None,None])
        self.assertTrue(all('annotation_author_id' not in r for r in data.rows if r['label']==0))
        self.assertEqual(data.summary()['evaluation_roles'],self.research_policy()['roles'])
        self.assertEqual(data.summary()['primary_annotator_id'],'a')

    def test_generic_study_does_not_require_or_invent_research_policy(self):
        data=self.load()
        self.assertNotIn('evaluation_roles',data.summary())
        self.assertNotIn('primary_annotator_id',data.summary())
        self.assertTrue(all('evaluation_role' not in r for r in data.rows))

    def test_invalid_research_role_registration_is_rejected(self):
        for roles in ({'a':'strict_standard'},
                      {'a':'strict_standard','b':'nonstandard_test','c':'strict_standard'},
                      {'a':'strict_standard','b':'supplementary'}):
            with self.subTest(roles=roles):
                self.manifest['research_policy']={**self.research_policy(),'roles':roles}
                with self.assertRaises(study.StudyError):self.load()

    def test_unknown_or_nonstandard_primary_is_rejected(self):
        for primary in ('unknown','b'):
            with self.subTest(primary=primary):
                self.manifest['research_policy']={**self.research_policy(),'primary_annotator_id':primary}
                with self.assertRaises(study.StudyError):self.load()

    def test_invalid_policy_or_nonstandard_use_is_rejected(self):
        for policy in (None,[],{**self.research_policy(),'nonstandard_use':'train'}):
            with self.subTest(policy=policy):
                self.manifest['research_policy']=policy
                with self.assertRaises(study.StudyError):self.load()

    def test_source_evaluation_role_must_match_confirmed_author_policy(self):
        self.manifest['research_policy']=self.research_policy()
        self.rows[1]['evaluation_role']='nonstandard_test'
        self.assertEqual(self.load().rows[1]['evaluation_role'],'nonstandard_test')
        for role in ('strict_standard','unknown',None):
            with self.subTest(role=role):
                self.rows[1]['evaluation_role']=role
                with self.assertRaises(study.StudyError):self.load()

    def test_unknown_body_cannot_be_held_out(self):
        with self.assertRaises(study.StudyError):self.load().held_out('not-a-body')

    def test_author_split_is_rejected(self):
        self.manifest['split_key']='annotation_author_id'
        with self.assertRaises(study.StudyError):self.load()

    def test_unregistered_or_duplicated_positive_is_rejected(self):
        for mode in ['missing','duplicate']:
            with self.subTest(mode=mode):
                rows=self.manifest['annotation_sets']['other-annotator']
                old=rows['row_ids'][:]
                rows['row_ids']=[] if mode=='missing' else ['p1']
                rows['expected_rows']=len(rows['row_ids'])
                with self.assertRaises(study.StudyError):self.load()
                rows['row_ids']=old;rows['expected_rows']=1

    def test_an_annotation_cannot_claim_negative_or_another_body(self):
        for row_id in ['n1','p3']:
            with self.subTest(row_id=row_id):
                self.manifest['annotation_sets']['old-version']['row_ids']=[row_id]
                with self.assertRaises(study.StudyError):self.load()

    def test_unknown_annotator_is_rejected(self):
        self.manifest['annotation_sets']['old-version']['annotation_author_id']='source-revision'
        with self.assertRaises(study.StudyError):self.load()

    def test_extracted_author_aliases_match_registered_participants(self):
        self.manifest['annotation_aliases']={'u-a':'a','u-b':'b'}
        self.rows[0]['annotation_author']='u-a'
        self.rows[1]['annotation_author']='u-b'
        self.assertEqual(self.load().summary()['positive_by_annotator'],{'a':2,'b':1})
        self.rows[1]['annotation_author']='u-a'
        with self.assertRaises(study.StudyError):self.load()

    def test_unknown_alias_and_contradicting_author_identity_are_rejected(self):
        self.rows[0]['annotation_author']='unregistered'
        with self.assertRaises(study.StudyError):self.load()
        self.rows[0].pop('annotation_author')
        self.rows[0]['annotation_author_id']='b'
        with self.assertRaises(study.StudyError):self.load()

    def test_unannotated_body_is_not_attributed_to_an_annotator(self):
        self.rows[-1]['annotation_author_id']='a'
        with self.assertRaises(study.StudyError):self.load()

    def test_alias_configuration_references_known_participants(self):
        self.manifest['annotation_aliases']={'u-a':'not-registered'}
        with self.assertRaises(study.StudyError):self.load()

    def test_duplicate_row_identity_is_rejected(self):
        self.rows[-1]['row_id']='p1'
        with self.assertRaises(study.StudyError):self.load()

    def test_source_snapshot_counts_are_checked(self):
        self.manifest['row_sources']['rows']['expected_rows']=6
        with self.assertRaises(study.StudyError):self.load()

    def test_annotation_source_and_class_totals_are_checked(self):
        self.manifest['annotation_sets']['old-version']['row_source_id']='different'
        with self.assertRaises(study.StudyError):self.load()
        self.manifest['annotation_sets']['old-version']['row_source_id']='rows'
        self.manifest['expected_counts']['positive']=4
        with self.assertRaises(study.StudyError):self.load()

    def test_boolean_label_is_not_an_integer_label(self):
        self.rows[0]['label']=True
        with self.assertRaises(study.StudyError):self.load()

    def test_managed_artifacts_cannot_escape_private_data_root(self):
        self.manifest['artifacts']={'bad':{'path':'../outside.json'}}
        with self.assertRaises(study.StudyError):self.load()


if __name__=='__main__':unittest.main()
