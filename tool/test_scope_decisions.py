from copy import deepcopy
from pathlib import Path
import sys
import unittest

sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
from ml_workspace.research.scope_decisions import apply_decisions


class ScopeDecisionsTest(unittest.TestCase):
    def fixture(self):
        queue=[{'review_key':'scope:a|body:b','source_keys':['purple:a'],'kind':'body','truth':None,'review_status':'pending'},
               {'review_key':'scope:c|scope','source_keys':['purple:c'],'kind':'scope','truth':None,'review_status':'pending'}]
        decision={'schema_version':1,'reviewer_id':'reviewer',
                  'decisions':[{'review_key':'scope:a|body:b','source_keys':['purple:a'],'decision':'protect'}]}
        return queue,decision

    def test_confirmed_truth_requires_explicit_human_decision_and_does_not_mutate_source(self):
        queue,decision=self.fixture();before=deepcopy(queue)
        result=apply_decisions(queue,decision)
        self.assertEqual(queue,before)
        self.assertEqual(result['queue'][0]['truth'],'protect')
        self.assertEqual(result['queue'][1]['review_status'],'pending')
        self.assertFalse(result['canonical_truth_modified'])

    def test_unknown_duplicate_or_changed_source_is_rejected(self):
        for mode in ['unknown','duplicate','source']:
            queue,document=self.fixture()
            if mode=='unknown':document['decisions'][0]['review_key']='other'
            elif mode=='duplicate':document['decisions']*=2
            else:document['decisions'][0]['source_keys']=['purple:different']
            with self.assertRaises(ValueError):apply_decisions(queue,document)

    def test_non_body_cannot_authorize_deletion(self):
        queue,document=self.fixture()
        document['decisions'][0]={'review_key':'scope:c|scope','source_keys':['purple:c'],'decision':'delete_whole'}
        with self.assertRaises(ValueError):apply_decisions(queue,document)

    def test_uncertain_and_ignore_do_not_create_truth(self):
        for choice in ['uncertain','ignore']:
            queue,document=self.fixture();document['decisions'][0]['decision']=choice
            row=apply_decisions(queue,document)['queue'][0]
            self.assertIsNone(row['truth'])
            self.assertIn(row['review_status'],['uncertain','ignored'])


if __name__=='__main__':
    unittest.main()
