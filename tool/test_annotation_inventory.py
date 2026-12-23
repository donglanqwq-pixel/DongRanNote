from copy import deepcopy
from pathlib import Path
import sys
import unittest

sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
from ml_workspace.research.annotation_inventory import annotation_kind,inventory_note,needs_raw_inventory


class AnnotationInventoryTest(unittest.TestCase):
    def test_raw_columns_preserved_and_actual_page_offsets_applied(self):
        red={'id':'r','type':'ink','width':2,'height':2,'position':[3,4],
             'color':0xffd02040,'points':[[0,1,1234,.7,.2,.3]]}
        purple={**red,'id':'p','color':0xff8130b0}
        body={**red,'id':'b','color':0xff203040}
        note={'id':'note','pages':[{'id':'a','width':600,'height':300,'objects':[red,body]},
                                  {'id':'b','width':400,'height':200,'objects':[purple]}]}
        before=deepcopy(note)
        annotation={'annotation_author_id':'p1','body_group':'B1','red_objects':1,'purple_objects':1}
        result=inventory_note(note,'set',annotation)
        self.assertEqual(result['counts'],{'red':1,'purple':1})
        self.assertEqual(result['pages'][1]['doc_offset'],[100,324])
        self.assertEqual(result['annotations'][0]['raw_object']['points'],[[0,1,1234,.7,.2,.3]])
        self.assertEqual(result['annotations'][1]['points_doc'],[[103,329]])
        self.assertEqual(note,before)
        self.assertEqual(result['scope_truth'],'weak_pending_review')

    def test_source_counts_are_not_silently_relabelled(self):
        note={'id':'note','pages':[{'id':'p','width':10,'height':10,'objects':[]}]}
        with self.assertRaises(ValueError):
            inventory_note(note,'set',{'annotation_author_id':'p1','body_group':'B1','red_objects':1,'purple_objects':0})
        self.assertEqual(annotation_kind(0xff2376e7),'body')

    def test_strict_reference_is_retained_when_regenerating_raw_inventory(self):
        for status in ('weak_pending_review', 'trusted_standard_pending_target_derivation',
                       'trusted_standard_derived_enclosure'):
            annotation = {'scope_label_status': status, 'annotation_author_id': 'p1',
                          'body_group': 'B3', 'red_objects': 0, 'purple_objects': 0}
            self.assertTrue(needs_raw_inventory(annotation))
            note = {'id': 'n', 'pages': [{'id': 'p', 'width': 100, 'height': 100, 'objects': []}]}
            self.assertEqual(inventory_note(note, 'set', annotation)['scope_truth'], status)
        self.assertFalse(needs_raw_inventory({'scope_label_status': 'canonical_reviewed_regions_and_explicit_exceptions'}))


if __name__=='__main__':
    unittest.main()
