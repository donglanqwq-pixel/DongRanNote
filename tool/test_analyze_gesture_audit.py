import copy
import json
import math
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from analyze_gesture_audit import analyze, stats, target_view


def log(*events, dropped=0):
    return {'schema':'dongran.gesture-audit.v1','dropped':dropped,'events':[
        {'seq':i+dropped,'t_us':i*1000,'canvas':1,**e} for i,e in enumerate(events)]}

START={'type':'start'}
TARGET={'type':'target','focal':[20,30],'start_focal':[10,10],
        'start_view':[0,0,1,0],'scale_factor':2,'rotation_delta':0}

class AuditTests(unittest.TestCase):
    def test_input_boundary_export_style_and_independent_sessions(self):
        def boundary(phase, **fields):
            return {'type':'input-boundary', 'phase':phase, 'device':'stylus',
                    'pointer':7, **fields}
        data=log(
            boundary('down', event_us=900000000),
            boundary('action-begin', event_us=900000001, tool='pen', samples=1,
                     objects_before=2, objects_after=2, handler_completed=True),
            boundary('down-result', handler_completed=True, blocked=False, owns_input=True),
            boundary('up', event_us=900000010),
            boundary('action-commit', event_us=900000010, tool='pen', samples=12,
                     objects_before=2, objects_after=3, handler_completed=True),
            {'type':'frame','scope':'engine-global-delayed-batch','frame_number':9,
             'build_us':10,'raster_us':30,'total_us':50})
        data.update(platform='android', web=False, enabled=True, capacity=12000,
                    units={'event_us':'Flutter pointer timestamp, separate clock domain'})
        result=analyze(data)
        boundaries=result['input_boundaries']
        self.assertEqual(result['event_types']['input-boundary'],5)
        self.assertEqual(result['sessions']['orphan_rows'],0)
        self.assertEqual(result['sessions']['starts'],0)
        self.assertEqual(boundaries['missing_fields'],{})
        self.assertEqual(boundaries['sequences'][0]['missing_observations'],[])
        self.assertEqual([r['phase'] for r in boundaries['sequences'][0]['rows']],
                         ['down','action-begin','down-result','up','action-commit'])
        self.assertEqual(result['global_frame_timings']['total_us']['max'],50)
        for text in ('event_us','900000000','latency_us'):
            self.assertNotIn(text,json.dumps(result))
        with tempfile.TemporaryDirectory() as folder:
            source=Path(folder)/'input.json';out=Path(folder)/'summary.json'
            source.write_text(json.dumps(data),encoding='utf-8')
            run=subprocess.run([sys.executable,str(Path(__file__).with_name('analyze_gesture_audit.py')),
                str(source),'--output',str(out)],capture_output=True,text=True)
            self.assertEqual(run.returncode,0,run.stderr)
            self.assertEqual(json.loads(out.read_text(encoding='utf-8')),result)

    def test_input_boundary_missing_rows_pointer_reuse_and_pointerless_actions(self):
        def boundary(phase, **fields):
            return {'type':'input-boundary','phase':phase,'device':'touch',**fields}
        result=analyze(log(
            boundary('cancel',pointer=1,event_us=999999),
            boundary('down',pointer=1,event_us=2),
            boundary('down-result',pointer=1,handler_completed=False,blocked=True,owns_input=False),
            boundary('action-rejected',pointer=1,tool='pen',rejection_reason='unmounted'),
            boundary('action-commit',tool='pen',samples=3,objects_before=1,
                     objects_after=1,handler_completed=True),
            boundary('up',canvas=2,pointer=1,event_us=3),
            boundary('down',pointer=2),dropped=10))['input_boundaries']
        sequences=result['sequences']
        self.assertEqual(len(sequences),5)
        self.assertEqual(sequences[0]['missing_observations'],['down','down-result'])
        self.assertEqual(sequences[1]['missing_observations'],['up-or-cancel'])
        self.assertEqual(sequences[2]['missing_observations'],['pointer-association'])
        self.assertEqual(sequences[3]['canvas'],2)
        self.assertEqual(result['missing_fields'],{'event_us':1})
        self.assertEqual(result['failed_handlers'],1)
        self.assertEqual(result['blocked_down_results'],1)
        self.assertEqual(result['rejected_actions'],1)

    def test_input_boundary_invalid_fields(self):
        base={'type':'input-boundary','phase':'down','device':'stylus','pointer':1,'event_us':5}
        invalid_fields={'phase':'move','device':'trackpad','pointer':True,'event_us':-1,
                        'samples':1.5,'objects_before':-1,'objects_after':False,
                        'handler_completed':1,'blocked':'yes','owns_input':None,
                        'tool':[],'rejection_reason':''}
        for key,value in invalid_fields.items():
            with self.subTest(key=key), self.assertRaises(ValueError):
                analyze(log({**base,key:value}))

    def test_historical_logs_and_new_operation_names(self):
        self.assertEqual(analyze(log())['input_boundaries']['sequences'],[])
        for name in ('partialErase','wholeErase','scribbleErase','scribbleIntent','scribblePipeline'):
            with self.subTest(name=name):
                result=analyze(log({'type':'operation','operation':name,'duration_us':55,
                    'objects_before':2,'objects_after':1,'completed':True,'samples':3,
                    'additional_diagnostic':{'retained':True}}))
                self.assertEqual(result['operations'][name]['elapsed_us']['max'],55)
                self.assertEqual(result['operations'][name]['object_delta']['max'],-1)
                self.assertEqual(result['operations'][name]['failed_calls'],0)

    def test_target_and_applied(self):
        result=analyze(log(START,TARGET,{'type':'applied','view':[0,10,2,0]}))
        self.assertEqual(result['target_applied']['translation_difference_px']['max'],0)
        self.assertEqual(result['target_applied']['absolute_log_scale_ratio']['max'],0)
    def test_rotation_focal(self):
        event={**TARGET,'rotation_delta':math.pi/2}
        self.assertAlmostEqual(target_view(event)[0],40)
        self.assertAlmostEqual(target_view(event)[1],10)
    def test_wrap_angle(self):
        result=analyze(log(START,TARGET,{'type':'applied','view':[0,10,2,math.tau]}))
        self.assertLess(result['target_applied']['rotation_difference_rad']['max'],1e-10)
    def test_session_pairing_and_orphans(self):
        data=log({'type':'applied','view':[0,0,1,0]},START,TARGET,
                 {'type':'start','canvas':2},{'type':'applied','canvas':2,'view':[0,0,1,0]},
                 {'type':'end','cancelled':False},{'type':'applied','view':[0,10,2,0]})
        result=analyze(data)
        self.assertEqual(result['sessions']['orphan_rows'],2)
        self.assertEqual(result['target_applied']['translation_difference_px']['count'],1)
        data['events'][-1]['t_us']=400000
        self.assertEqual(analyze(data)['target_applied']['translation_difference_px']['count'],0)
    def test_new_start_discards_old_target(self):
        result=analyze(log(START,TARGET,START,{'type':'applied','view':[0,0,1,0]}))
        self.assertEqual(result['target_applied']['translation_difference_px']['count'],0)
    def test_frame_global_and_absent(self):
        data=log({'type':'frame','scope':'engine-global-delayed-batch','frame_number':9,
                  'build_us':10,'raster_us':30,'total_us':50})
        result=analyze(data)
        self.assertEqual(result['sessions']['starts'],0)
        self.assertEqual(result['global_frame_timings']['total_us']['max'],50)
        self.assertTrue(any('No frame' in w for w in analyze(log())['warnings']))
    def test_operation_split_is_not_deleted_strokes(self):
        result=analyze(log({'type':'operation','operation':'partialErase','duration_us':55,
            'objects_before':2,'objects_after':4,'completed':False}))
        self.assertEqual(result['operations']['partialErase']['object_delta']['max'],2)
        self.assertEqual(result['operations']['partialErase']['failed_calls'],1)
        self.assertEqual(result['operations']['partialErase']['elapsed_us']['max'],55)
        self.assertNotIn('cpu_us',json.dumps(result))
    def test_clocks_privacy_and_truncation(self):
        data=log(START,{'type':'touch','event_us':999999999,'xy':[12345,67890]},
                 {'type':'touch','event_us':2,'xy':[22222,33333]},dropped=4)
        result=analyze(data)
        self.assertEqual(result['touch_receive_gap_us']['max'],1000)
        self.assertTrue(any('truncated' in w for w in result['warnings']))
        for text in ['12345','67890','999999999','event_us','xy']:
            self.assertNotIn(text,json.dumps(result))
    def test_invalid_schema_sequence_numbers(self):
        base=log(START,TARGET)
        for mutate in [lambda d:d.update(schema='other'),
                       lambda d:d['events'][1].update(seq=0),
                       lambda d:d['events'][1].update(t_us=-1),
                       lambda d:d['events'][1].update(scale_factor=float('nan')),
                       lambda d:d['events'][1].update(scale_factor=0),
                       lambda d:d['events'][1].update(seq=True)]:
            data=copy.deepcopy(base);mutate(data)
            with self.assertRaises(ValueError): analyze(data)
    def test_extreme_scales_fail_or_remain_finite(self):
        tiny = {**TARGET, 'start_view': [0,0,1e-300,0], 'scale_factor': 1e-300}
        with self.assertRaises(ValueError): analyze(log(START,tiny))
        tiny = {**TARGET, 'start_view': [0,0,1e-300,0], 'scale_factor': 1}
        result=analyze(log(START,tiny,{'type':'applied','view':[0,10,1e300,0]}))
        self.assertTrue(math.isfinite(result['target_applied']['absolute_log_scale_ratio']['max']))
        huge = {**TARGET, 'start_view': [0,0,1e300,0], 'scale_factor': 1e300}
        with self.assertRaises(ValueError): analyze(log(START,huge))
    def test_oversized_integer_is_validation_error(self):
        data=log(START)
        data['events'][0]['t_us']=10**400
        with self.assertRaises(ValueError): analyze(data)
        invalid=log(START);invalid['events'][0]['seq']=10**400
        with self.assertRaises(ValueError): analyze(invalid)
        self.assertTrue(math.isfinite(stats([-1e308,1e308])['median']))
        with tempfile.TemporaryDirectory() as folder:
            source=Path(folder)/'bad.json';out=Path(folder)/'summary.json'
            source.write_text(json.dumps(data))
            run=subprocess.run([sys.executable,str(Path(__file__).with_name('analyze_gesture_audit.py')),
                str(source),'--output',str(out)],capture_output=True,text=True)
            self.assertEqual(run.returncode,2)
            self.assertNotIn('Traceback',run.stderr)
            self.assertFalse(out.exists())
    def test_percentiles(self):
        self.assertEqual(stats([])['median'],None)
        self.assertEqual(stats([4,1,3,2])['median'],2.5)
        self.assertEqual(stats([7])['p95'],7)
    def test_cli_does_not_replace_input_or_report(self):
        script=Path(__file__).with_name('analyze_gesture_audit.py')
        with tempfile.TemporaryDirectory() as folder:
            source=Path(folder)/'input.json';out=Path(folder)/'summary.json'
            source.write_text(json.dumps(log()))
            self.assertEqual(subprocess.run([sys.executable,str(script),str(source),'--output',str(out)],capture_output=True).returncode,0)
            expected=out.read_bytes()
            self.assertEqual(subprocess.run([sys.executable,str(script),str(source),'--output',str(out)],capture_output=True).returncode,2)
            self.assertEqual(out.read_bytes(),expected)
            self.assertEqual(subprocess.run([sys.executable,str(script),str(source),'--output',str(source)],capture_output=True).returncode,2)

if __name__=='__main__': unittest.main()
