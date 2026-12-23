from pathlib import Path
import sys
import unittest

sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
from ml_workspace.research.scope_review import consistency_score,review_note,triage_groups


class ScopeReviewTest(unittest.TestCase):
    def test_support_closure_and_density_are_components_not_truth(self):
        strong=consistency_score(1,1,0,2,.8,0)
        unsupported=consistency_score(1,0,10,2,.8,0)
        self.assertEqual(strong,1)
        self.assertLess(unsupported,.3)
        self.assertLess(consistency_score(.1,0,10,2,.8,0),consistency_score(.1,0,10,2,0,0))
        self.assertEqual(consistency_score(1,1,0,2,.8,.6),0)
        self.assertIsNone(consistency_score(1,0,None,None,.8,0,False))
        with self.assertRaises(ValueError):
            consistency_score(1.1,1,0,2,.8,0)

    def fixture(self):
        purple=[[0,0],[10,0],[10,10],[0,10],[0,0]]
        note={'annotation_set_id':'set','annotation_author_id':'p1','body_group':'B1',
              'pages':[{'page_id':'page','page_index':0,'width':100,'height':100,'doc_offset':[0,0],'body_context_key':'page'}],
              'annotations':[
                  {'source_key':'purple','page_id':'page','page_index':0,'kind':'purple','points_page':purple,'points_doc':purple,
                   'raw_object':{'points':[[x,y,i*10,.5,0,0] for i,(x,y) in enumerate(purple)]}},
                  {'source_key':'red','kind':'red','page_id':'page','page_index':0,
                   'raw_object':{'strokeWidth':1,'points':[[-1,5,100,.5,0,0],[11,5,110,.5,0,0]]}},
              ]}
        inventory={'red_units':{'r':{'annotation_set_id':'set','page_id':'page','source_keys':['red']}}}
        rows={'r':{'label':1,'annotation_author_id':'p1','points':[[-1,5],[11,5]]}}
        cache={'page':{'strokes':[
            {'object_id':'target','source_index':0,'points':[[2,5],[8,5]],'locked':False,'opacity':1},
            {'object_id':'dot','source_index':1,'points':[[5,5]],'locked':False,'opacity':1},
            {'object_id':'far','source_index':2,'points':[[2,9],[8,9]],'locked':False,'opacity':1},
        ]}}
        return note,inventory,rows,cache

    def test_inside_dot_is_valid_and_all_decisions_stay_pending(self):
        result=review_note(*self.fixture())
        relations={r['object_id']:r for r in result['relations']}
        self.assertEqual(relations['dot']['consistency'],1)
        self.assertEqual(relations['dot']['total_length'],0)
        self.assertGreater(relations['target']['consistency'],relations['far']['consistency'])
        self.assertTrue(all(r['truth'] is None and r['review_status']=='pending' for r in result['queue']))

    def test_missing_body_page_is_not_empty_context(self):
        note,inventory,rows,_=self.fixture()
        with self.assertRaisesRegex(ValueError,'missing'):
            review_note(note,inventory,rows,{})

    def test_no_red_support_and_degenerate_purple_are_retained(self):
        note,inventory,rows,cache=self.fixture()
        inventory['red_units']={}
        result=review_note(note,inventory,rows,cache)
        self.assertIn('no_supporting_red_unit',result['scopes'][0]['flags'])
        self.assertTrue(all(r['consistency'] is None for r in result['relations']))
        note['annotations'][0]['points_page']=[[0,0]]
        note['annotations'][0]['points_doc']=[[0,0]]
        note['annotations'][0]['raw_object']['points']=[[0,0,0,.5,0,0]]
        result=review_note(note,inventory,rows,cache)
        self.assertIn('invalid_scope_geometry',result['scopes'][0]['flags'])
        self.assertEqual(result['queue'][0]['kind'],'scope')

    def test_red_only_guards_are_preserved_without_being_all_prioritized_as_bad_labels(self):
        analyses=[{'scopes':[{'scope_id':'s','geometry_state':'closed','flags':[],
                               'environment':{'red_radius':1}}]}]
        queue=[{'review_key':'guard','scope_id':'s','kind':'body','review_role':'red_only',
                'inside_ratio':0,'red_coverage':1,'red_gap':0,'consistency':0},
               {'review_key':'weak','scope_id':'s','kind':'body','review_role':'inside_candidate',
                'inside_ratio':1,'red_coverage':0,'red_gap':4,'consistency':.2}]
        groups=triage_groups(analyses,queue)
        self.assertEqual(groups['groups']['red_only_guards'],['guard'])
        self.assertEqual(groups['priority_review_keys'],['weak'])


if __name__=='__main__':
    unittest.main()
