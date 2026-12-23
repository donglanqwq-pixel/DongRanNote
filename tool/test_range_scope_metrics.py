import sys
from pathlib import Path
import unittest
from copy import deepcopy
sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
from ml_workspace.research.range_scope_metrics import (
    CIRCLE_ERROR_POLICY, compare_candidates, equal_weight_error_score,
    evaluate, measure, score_object_errors,
)
from ml_workspace.research.scope_geometry import PolygonRegion

class ScopeInteriorTest(unittest.TestCase):
 def test_crossing_segment_and_boundary_graze(self):
  r=PolygonRegion([[0,0],[10,0],[10,10],[0,10]])
  self.assertEqual(measure([[-5,5],[15,5]],[r]),{'inside':10.,'outside':10.,'dot_inside':False,'fully_interior':False})
  self.assertEqual(measure([[0,0],[10,0]],[r])['inside'],0)
  self.assertTrue(measure([[5,5]],[r])['dot_inside'])
  self.assertFalse(measure([[0,5]],[r])['dot_inside'])
 def test_overlap_counts_union_once_and_keeps_disjoint_gaps(self):
  a=PolygonRegion([[0,0],[10,0],[10,10],[0,10]])
  b=PolygonRegion([[5,0],[15,0],[15,10],[5,10]])
  c=PolygonRegion([[20,0],[25,0],[25,10],[20,10]])
  r=measure([[-5,5],[30,5]],[a,b,c])
  self.assertAlmostEqual(r['inside'],20)
  self.assertAlmostEqual(r['outside'],15)
 def test_sampling_does_not_change_targets(self):
  r=PolygonRegion([[0,0],[10,0],[10,10],[0,10]])
  self.assertEqual(measure([[-5,5],[15,5]],[r]),measure([[-5,5],[0,5],[5,5],[10,5],[15,5]],[r]))

class ReviewedScopeLabelsTest(unittest.TestCase):
 def evaluate_one(self, points, *, old_truth='unresolved', status='full', scope_state='single_scope_reference', reviewed=None, reference=None):
  xs,ys=zip(*points)
  length=sum(((b[0]-a[0])**2+(b[1]-a[1])**2)**.5 for a,b in zip(points,points[1:]))
  geometry={'points':points,'bounds':[min(xs),min(ys),max(xs),max(ys)],'length':length}
  fixture={'scopes':[{'page_id':'p','id':'scope','points':[[0,0],[10,0],[10,10],[0,10]]}],
           'pages':{'p':{'objects':[{'id':'stroke'}]}}}
  replay={'original_geometry':{'geometry':geometry},'units':[{'id':'u','group':'B','scope_state':scope_state,
          'associations':[{'page_id':'p','scope_id':'scope'}],
          'objects':[{'page_id':'p','object_id':'stroke','geometry_key':'geometry','truth':old_truth,
                      'baseline':{'status':'unchanged','remaining_fragments':[]},
                      'candidate':{'status':status,'remaining_fragments':[]},'reference':reference or {}}]}]}
  return evaluate(fixture,replay,reviewed)
 def test_disjoint_exterior_is_protected(self):
  report=self.evaluate_one([[12,5],[20,5]])
  row=report['objects'][0]
  self.assertEqual(row['training_label'],'protect')
  self.assertEqual(row['previous_truth'],'unresolved')
  self.assertEqual(report['summary']['B']['candidate:protected_changed_pairs'],1)
  self.assertEqual(report['summary']['B']['candidate:protected_length_removed'],8.)
 def test_existing_whole_decision_wins_over_handdrawn_boundary(self):
  report=self.evaluate_one([[5,5],[10.1,5]],old_truth='delete_whole')
  self.assertEqual(report['objects'][0]['training_label'],'delete_whole')
  self.assertEqual(report['summary']['B']['candidate:whole_fully_deleted_pairs'],1)
  self.assertNotIn('candidate:protected_length_removed',report['summary']['B'])
  self.assertAlmostEqual(report['summary']['B']['candidate:geometric_outside_length_removed'],.1)
 def test_existing_inside_only_keeps_real_tail_protected(self):
  report=self.evaluate_one([[-5,5],[15,5]],old_truth='delete_inside_only')
  self.assertEqual(report['summary']['B']['candidate:inside_only_wrong_whole_pairs'],1)
  self.assertEqual(report['summary']['B']['candidate:inside_only_outside_removed'],10.)
 def test_explicit_protect_and_optional_override_enclosure(self):
  report=self.evaluate_one([[3,5],[8,5]],old_truth='protect')
  self.assertEqual(report['objects'][0]['training_label'],'protect')
  self.assertEqual(report['summary']['B']['candidate:protected_changed_pairs'],1)
  optional=self.evaluate_one([[3,5],[8,5]],old_truth='optional')
  self.assertEqual(optional['objects'][0]['training_label'],'ignore')
  self.assertNotIn('candidate:whole_fully_deleted_pairs',optional['summary']['B'])
 def test_unreviewed_crossing_needs_context_not_a_cut_mask(self):
  for points in [[[-5,5],[15,5]], [[9.99,5],[15,5]], [[5,5],[10.01,5]]]:
   report=self.evaluate_one(points)
   self.assertIsNone(report['objects'][0]['training_label'])
   self.assertIsNotNone(report['objects'][0]['boundary_evidence'])
 def test_explicit_review_supersedes_previous_decision(self):
  review={'role':'explicit_human_review','queue':[{'unit':'u','page_id':'p','object_id':'stroke',
          'kind':'body','source_keys':['p:stroke','p:scope'],'review_status':'confirmed',
          'truth':'delete_whole','human_decision':'delete_whole'}]}
  result=self.evaluate_one([[5,5],[10.1,5]],old_truth='delete_inside_only',reviewed=review)
  self.assertEqual(result['objects'][0]['training_label'],'delete_whole')
  self.assertEqual(result['consumed_review_count'],1)
  review['queue'][0]['source_keys']=['p:stroke','p:other-scope']
  with self.assertRaises(ValueError):self.evaluate_one([[5,5],[10.1,5]],reviewed=review)
 def test_unknown_review_does_not_silently_disappear(self):
  review={'role':'explicit_human_review','queue':[{'unit':'other','page_id':'p','object_id':'stroke',
          'kind':'body','source_keys':['p:stroke','p:scope'],'review_status':'confirmed',
          'truth':'delete_whole','human_decision':'delete_whole'}]}
  with self.assertRaises(ValueError):self.evaluate_one([[5,5]],reviewed=review)
 def test_object_decisions_do_not_spread_to_another_scope(self):
  for truth in ('delete_whole','delete_inside_only','optional'):
   report=self.evaluate_one([[12,5],[20,5]],old_truth=truth,reference={'scope_ids':['other']})
   self.assertEqual(report['objects'][0]['training_label'],'protect')
   self.assertEqual(report['summary']['B']['candidate:protected_changed_pairs'],1)
  optional=self.evaluate_one([[5,5]],old_truth='optional',reference={'scope_ids':['scope']})
  self.assertEqual(optional['objects'][0]['training_label'],'ignore')
 def test_interior_exterior_dots_and_exact_boundary(self):
  for points,label in [([[5,5]],'delete_whole'),([[15,5]],'protect'),([[0,5]],None),([[0,0],[10,0]],None)]:
   self.assertEqual(self.evaluate_one(points)['objects'][0]['training_label'],label)
 def test_interior_stroke_touching_boundary_is_not_whole(self):
  for points in [[[5,5],[10,5]],[[5,5],[10,5],[5,6]]]:
   result=self.evaluate_one(points)
   self.assertIsNone(result['objects'][0]['training_label'])
 def test_overlapping_region_covers_other_boundary(self):
  a=PolygonRegion([[0,0],[10,0],[10,10],[0,10]])
  b=PolygonRegion([[5,0],[15,0],[15,10],[5,10]])
  self.assertTrue(measure([[7,5],[12,5]],[a,b])['fully_interior'])
 def test_segment_touching_concave_boundary_between_samples(self):
  r=PolygonRegion([[0,0],[10,0],[10,10],[5,5],[0,10]])
  self.assertFalse(measure([[2,5],[8,5]],[r])['fully_interior'])
 def test_unresolved_association_grants_no_labels(self):
  result=self.evaluate_one([[5,5]],scope_state='multiple_scope_unresolved')
  self.assertEqual(result['objects'],[])
  self.assertEqual(result['skipped_units'],{'multiple_scope_unresolved':1})

class CandidateComparisonTest(unittest.TestCase):
 def setUp(self):
  self.replay={'original_geometry':{},'units':[{'id':'u','group':'B','scope_state':'single_scope_reference',
    'associations':[{'page_id':'p','scope_id':'scope'}],
    'objects':[{'page_id':'p','object_id':'o','geometry_key':'p:o','truth':'delete_whole',
      'reference':{'scope_ids':['scope']},'candidate':{'status':'unchanged'},'baseline':{'status':'full'}}]}]}
 def test_saved_candidate_is_the_baseline_without_mutation(self):
  candidate=deepcopy(self.replay)
  candidate['units'][0]['objects'][0]['candidate']={'status':'full'}
  compared=compare_candidates(self.replay,candidate)
  self.assertEqual(compared['units'][0]['objects'][0]['baseline']['status'],'unchanged')
  self.assertEqual(candidate['units'][0]['objects'][0]['baseline']['status'],'full')
 def test_duplicate_candidate_units_and_objects_rejected(self):
  candidate=deepcopy(self.replay);candidate['units'].append(deepcopy(candidate['units'][0]))
  with self.assertRaises(ValueError):compare_candidates(self.replay,candidate)
  candidate=deepcopy(self.replay);candidate['units'][0]['objects']*=2
  with self.assertRaises(ValueError):compare_candidates(self.replay,candidate)
 def test_reference_change_rejected(self):
  candidate=deepcopy(self.replay);candidate['units'][0]['objects'][0]['reference']['scope_ids']=['other']
  with self.assertRaises(ValueError):compare_candidates(self.replay,candidate)


class EqualCircleErrorTest(unittest.TestCase):
 def row(self, label, status):
  return dict(training_label=label, outcomes=dict(candidate=status))
 def test_one_exterior_edit_and_one_interior_miss_have_equal_cost(self):
  missed=score_object_errors([self.row('delete_whole','unchanged')])
  erased=score_object_errors([self.row('protect','full')])
  self.assertEqual(missed['total_errors'],1)
  self.assertEqual(erased['total_errors'],1)
  self.assertFalse(CIRCLE_ERROR_POLICY['outside_false_delete_veto'])
 def test_fewer_total_errors_can_win_with_an_exterior_error(self):
  self.assertLess(equal_weight_error_score(3,1)['total_errors'],
                  equal_weight_error_score(5,0)['total_errors'])
 def test_correct_exterior_inventory_does_not_dilute_errors(self):
  errors=[self.row('delete_whole','partial'),self.row('protect','partial')]
  score=score_object_errors(errors+[self.row('protect','unchanged') for _ in range(1000)])
  self.assertEqual(score['total_errors'],2)
  self.assertEqual(score['inside_misses'],1)
  self.assertEqual(score['outside_false_deletions'],1)
 def test_crossing_stroke_can_have_one_error_on_each_side(self):
  row=self.row('delete_inside_only','partial')
  row.update(original=dict(inside=10.,outside=10.,dot_inside=False),
             candidate=dict(inside=5.,outside=5.,dot_inside=False))
  score=score_object_errors([row])
  self.assertEqual((score['inside_misses'],score['outside_false_deletions'],score['total_errors']),(1,1,2))
  unexecuted=score_object_errors([row],executed=False)
  self.assertEqual((unexecuted['inside_misses'],unexecuted['outside_false_deletions']),(1,0))
 def test_point_target_is_not_lost_from_length_statistics(self):
  row=self.row('delete_inside_only','unchanged')
  row['original']=dict(inside=0.,outside=0.,dot_inside=True)
  self.assertEqual(score_object_errors([row])['inside_misses'],1)
  self.assertEqual(score_object_errors([self.row('protect','full')])['outside_false_deletions'],1)
 def test_unknown_and_ignored_references_are_not_zero_error_success(self):
  result=score_object_errors([self.row(None,'full'),self.row('ignore','full')])
  self.assertIsNone(result['total_errors'])
  self.assertEqual(result['scored_object_pairs'],0)
  self.assertEqual(result['unresolved_object_pairs'],1)
  self.assertEqual(result['ignored_object_pairs'],1)
 def test_invalid_count_and_outcome_rejected(self):
  for count in [-1,.5,True]:
   with self.assertRaises(ValueError):equal_weight_error_score(count,0)
  with self.assertRaises(ValueError):score_object_errors([self.row('protect','unknown')])
 def test_scope_evaluation_exposes_the_same_primary_score(self):
  helper=ReviewedScopeLabelsTest()
  inside=helper.evaluate_one([[3,5],[8,5]],status='unchanged')
  outside=helper.evaluate_one([[12,5],[20,5]],status='full')
  self.assertEqual(inside['equal_weight_scores']['B']['candidate']['total_errors'],1)
  self.assertEqual(outside['equal_weight_scores']['B']['candidate']['total_errors'],1)
  self.assertEqual(inside['evaluation_policy'],CIRCLE_ERROR_POLICY)

if __name__=='__main__':unittest.main()
