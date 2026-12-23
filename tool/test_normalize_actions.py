from copy import deepcopy
from pathlib import Path
import sys
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from ml_workspace.research.normalize_actions import normalize, source_segments, reviewed_scope_points


class NormalizeActionsTest(unittest.TestCase):
    def test_reviewed_loop_uses_observed_crossing_without_inventing_chord(self):
        scope = dict(source_keys=['source'], points_doc=[[0,0],[4,4],[0,4],[4,0],[5,0]])
        before = deepcopy(scope)
        decision = dict(method='observed_self_intersection_loop', source_keys=['source'],
                        segments=[0,2], reason='Reviewed existing loop', evidence=['page.jpg'])
        self.assertEqual(reviewed_scope_points(scope, decision), [[2,2],[4,4],[0,4],[2,2]])
        self.assertEqual(scope, before)
        decision['segments'] = [0,3]
        with self.assertRaisesRegex(ValueError, 'do not intersect'):
            reviewed_scope_points(scope, decision)
        decision['source_keys'] = ['other']
        with self.assertRaisesRegex(ValueError, 'source identity'):
            reviewed_scope_points(scope, decision)

    def fixture(self):
        def segment(row, page, xy, times):
            return dict(source_row=row, source_object='ink-'+row, page_id=page, source_index=0,
                        points=xy, samples6=[[x,y,t,.5,0,0] for (x,y),t in zip(xy,times)])
        sources = {'r1':[segment('r1','p1',[[10,90],[10,100]],[0,10])],
                   'r2':[segment('r2','p2',[[10,0],[10,10]],[20,30])]}
        data = dict(pages={p:dict(group='B',page_index=i,width=100,height=100,objects=[],truths={})
                          for i,p in enumerate(['p1','p2'])},
            scopes=[dict(page_id=p,id='circle',sources=['purple-'+p],points=[[0,0],[100,0],[100,100],[0,100]])
                    for p in ['p1','p2']],
            units=[dict(id=r,group='B',source_rows=[r],associations=[dict(page_id=s[0]['page_id'],scope_id='circle')],
                        fragments=[dict(page_id=s[0]['page_id'],points=deepcopy(s[0]['points']),ms=10,target=True)])
                   for r,s in sources.items()])
        return data,dict(same_scope_is_one_action=True),sources

    def test_cross_page_scope_is_one_action_and_raw_data_is_preserved(self):
        args=self.fixture();before=deepcopy(args);result=normalize(*args)
        self.assertEqual(len(result['units']),1)
        action=result['units'][0]
        self.assertEqual(action['source_rows'],['r1','r2'])
        self.assertEqual(len(action['fragments']),2)
        self.assertEqual(action['joins'][0]['state'],'unobserved_gap')
        self.assertFalse(action['joins'][0]['draw_connector'])
        self.assertEqual(args,before)

    def test_exact_seam_coalesces_but_original_samples_survive(self):
        data,repair,source=self.fixture()
        source['r2'][0].update(page_id='p1',points=[[10,100],[20,100]],
                              samples6=[[10,100,10,.5,0,0],[20,100,20,.5,0,0]])
        data['units'][1]['fragments'][0]['page_id']='p1'
        result=normalize(data,repair,source)['units'][0]
        self.assertEqual(len(result['fragments']),1)
        self.assertEqual(len(result['fragments'][0]['points']),3)
        self.assertEqual(sum(len(s['samples6']) for s in result['raw_segments']),4)

    def test_single_point_belongs_to_its_scope_not_another_action(self):
        args=self.fixture();args[2]['r2'][0]['points']=[[10,0]]
        args[2]['r2'][0]['samples6']=[[10,0,20,.5,0,0]]
        action=normalize(*args)['units'][0]
        self.assertEqual(len(action['fragments']),2)
        self.assertIn('single_point',action['anomalies'][1]['flags'])

    def test_ambiguous_association_needs_an_evidenced_repair(self):
        data,repair,source=self.fixture();data['units'][0]['associations']=[]
        with self.assertRaisesRegex(ValueError,'requires review'):normalize(data,repair,source)
        repair['assignments']={'r1':dict(scope_id='circle',reason='Full context and source clock review')}
        self.assertEqual(len(normalize(data,repair,source)['units']),1)

    def test_existing_rope_scope_stays_present_until_semantic_review(self):
        data, repair, source = self.fixture()
        data['scopes'][0]['review_required'] = True
        before = deepcopy(data)
        with self.assertRaisesRegex(ValueError, 'rope scope requires semantic review'):
            normalize(data, repair, source)
        self.assertEqual(data, before)

    def test_duplicate_ink_and_overlap_are_not_silently_accepted(self):
        data,repair,source=self.fixture();source['r2'][0]['samples6'][0][2]=5
        with self.assertRaisesRegex(ValueError,'clocks overlap'):normalize(data,repair,source)
        data,repair,source=self.fixture();source['r2'][0]=deepcopy(source['r1'][0])
        with self.assertRaisesRegex(ValueError,'ink assigned twice'):normalize(data,repair,source)

    def test_missing_circle_is_diagnostic_not_corrupt(self):
        data,repair,source=self.fixture();repair['exclude']={'r2':dict(reason='No target annotation',corrupt=False)}
        out=normalize(data,repair,source)
        self.assertEqual(len(out['normalization']['diagnostic_only_units']),1)
        self.assertEqual(out['normalization']['raw_source_objects'],2)

    def test_irrecoverable_damage_requires_explicit_discard_reason(self):
        data,repair,source=self.fixture();source['r2'][0]['points'][0][0]=float('nan')
        with self.assertRaisesRegex(ValueError,'Corrupt'):normalize(data,repair,source)
        repair['exclude']={'r2':dict(reason='Original coordinates are not finite; no recoverable source',
            classification='unrecoverable_corruption',corrupt=True)}
        out=normalize(data,repair,source)
        self.assertEqual(out['normalization']['statuses']['discarded_corrupt'],1)
        self.assertEqual(len(out['units']),1)

    def test_source_inventory_cannot_omit_rows_or_accept_empty_membership(self):
        data, repair, source = self.fixture()
        source['r3'] = deepcopy(source['r2'])
        with self.assertRaisesRegex(ValueError, 'exactly cover'):
            normalize(data, repair, source)
        del source['r3']
        source['r1'] = []
        with self.assertRaisesRegex(ValueError, 'Empty source'):
            normalize(data, repair, source)

    def test_source_extraction_preserves_damaged_identity_for_explicit_discard(self):
        data, repair, _ = self.fixture()
        artifacts = {k: {'path': k} for k in ['legacy_b1_source_proof',
            'legacy_provenance', 'additional_provenance', 'managed_supplementary_parent',
            'managed_p1_b2_canonical_r3', 'managed_p1_b3_annotation']}
        proof = dict(sources={'managed_parent': {'member_id': 'book'}},
            positive_rows_to_active=[dict(row_id=r, page_index=i, active_ids=['ink-'+r])
                                     for i, r in enumerate(['r1', 'r2'])])
        note = dict(id='book', pages=[dict(id='p'+str(i+1), objects=[
            dict(id='ink-'+r, points=[[float('nan') if i else 10, 10, i*20, .5, 0, 0]])])
            for i, r in enumerate(['r1', 'r2'])])
        with patch('ml_workspace.research.normalize_actions.read',
                   side_effect=[{'artifacts': artifacts}, proof, {'positive': {}}, {}]), \
             patch('ml_workspace.research.normalize_actions.load_notebook', return_value=note):
            source = source_segments(Path('labels/manifest.json'))
        self.assertIsNone(source['r2'][0]['points'])
        with self.assertRaisesRegex(ValueError, 'Corrupt'):
            normalize(data, repair, source)
        repair['exclude'] = {'r2': dict(reason='Nonfinite source XY',
            classification='unrecoverable_corruption', corrupt=True)}
        out = normalize(data, repair, source)
        self.assertEqual(out['normalization']['statuses']['discarded_corrupt'], 1)


if __name__=='__main__':
    unittest.main()
