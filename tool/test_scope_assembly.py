from pathlib import Path
import sys
import unittest

sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
from ml_workspace.research.scope_assembly import assemble_note


def record(key,page,points,times,pressure=.5):
    offset=124*page
    return {'source_key':key,'page_id':str(page),'page_index':page,'kind':'purple',
            'points_page':points,'points_doc':[[x,y+offset] for x,y in points],
            'raw_object':{'id':key,'color':0xff8833aa,'strokeWidth':2.6,
                          'points':[[x,y,t,pressure,0,0] for (x,y),t in zip(points,times)]}}


def note(records):
    return {'annotation_set_id':'test','annotation_author_id':'p1','body_group':'B1',
            'pages':[{'page_id':'0','width':100,'height':100},{'page_id':'1','width':100,'height':100}],
            'annotations':records}


class ScopeAssemblyTest(unittest.TestCase):
    def test_same_page_parts_join_without_closing_each_fragment(self):
        a=record('a',0,[[0,0],[10,0],[10,10]],[10,20,30])
        b=record('b',0,[[10,10],[0,10],[0,0]],[30,40,50])
        result=assemble_note(note([a,b]))
        self.assertEqual(result['scope_count'],1)
        self.assertEqual(result['scopes'][0]['points_doc'],a['points_doc']+b['points_doc'])
        self.assertEqual(result['scopes'][0]['geometry_state'],'closed')
        self.assertFalse(result['scopes'][0]['physical_input_count_confirmed'])

    def test_cross_page_uses_facing_edges_and_preserves_gap_connector(self):
        a=record('a',0,[[40,90],[40,100]],[10,20])
        b=record('b',1,[[40,0],[60,10]],[21,40])
        result=assemble_note(note([a,b]))
        self.assertEqual(result['scope_count'],1)
        self.assertEqual(result['accepted_links'][0]['kind'],'cross_page_gap')
        self.assertEqual(result['accepted_links'][0]['endpoint_distance'],24)
        b['points_page'][0][1]=10
        self.assertEqual(assemble_note(note([a,b]))['scope_count'],2)

    def test_branch_candidates_remain_separate_and_flagged(self):
        a=record('a',0,[[40,90],[40,100]],[10,20])
        b=record('b',1,[[40,0],[60,10]],[21,40])
        c=record('c',1,[[41,0],[60,10]],[22,41])
        result=assemble_note(note([a,b,c]))
        self.assertEqual(result['scope_count'],3)
        self.assertFalse(result['accepted_links'])
        self.assertTrue(all('ambiguous_link_component_not_joined' in s['flags'] for s in result['scopes']))

    def test_invalid_interval_dot_is_retained_and_prevents_same_page_skip(self):
        a=record('a',0,[[0,0],[10,0]],[10,20])
        dot=record('dot',0,[[10,0]],[21])
        b=record('b',0,[[10,0],[10,10]],[22,30])
        result=assemble_note(note([a,dot,b]))
        self.assertEqual(result['scope_count'],3)
        self.assertIsNone(next(s for s in result['scopes'] if s['source_keys']==['dot'])['closure_ratio'])

    def test_separated_strokes_or_style_mismatch_never_join(self):
        a=record('a',0,[[0,0],[10,0]],[10,20])
        b=record('b',0,[[10,0],[10,10]],[100,120])
        self.assertEqual(assemble_note(note([a,b]))['scope_count'],2)
        b['raw_object']['points'][0][2]=20
        b['raw_object']['strokeWidth']=4
        self.assertEqual(assemble_note(note([a,b]))['scope_count'],2)

    def test_page_edges_are_distance_bounded_and_pressure_boundary_is_inclusive(self):
        a=record('a',0,[[40,90],[40,100]],[10,20],pressure=.6)
        b=record('b',1,[[40,0],[60,10]],[21,40],pressure=.8)
        self.assertEqual(assemble_note(note([a,b]))['scope_count'],1)
        a['points_page'][-1][1]=120
        b['points_page'][0][1]=-20
        self.assertEqual(assemble_note(note([a,b]))['scope_count'],2)

    def test_style_equality_does_not_round_away_distinct_widths(self):
        a=record('a',0,[[0,0],[10,0]],[10,20])
        b=record('b',0,[[10,0],[10,10]],[21,30])
        b['raw_object']['strokeWidth']=2.6000001
        self.assertEqual(assemble_note(note([a,b]))['scope_count'],2)


if __name__=='__main__':
    unittest.main()
