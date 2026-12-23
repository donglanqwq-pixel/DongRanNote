"""Compare complete outcomes with fixed labels; retain unscored changes."""
import argparse
from collections import Counter
from pathlib import Path
from ml_workspace.research.range_scope_metrics import compare_candidates, read
from ml_workspace.datasets.action_workflow import write_new


def compare(root, candidate, output, kind='new', prior_path=None):
    prior_path=prior_path or root/f'distance-contact-first-v1/{kind}-replay.json.gz'
    prior=read(prior_path)
    current=read(candidate/f'{kind}-replay.json.gz')
    paired=compare_candidates(prior,current)
    labels={(x['unit'],x['object_id']):x for x in
            read(root/f'ownership-candidate-v1/{kind}-scope-metrics.json.gz')['objects']}
    changes=[]
    for unit in paired['units']:
        for obj in unit['objects']:
            if obj['baseline']==obj['candidate']:continue
            label=labels.get((unit['id'],obj['object_id']))
            changes.append(dict(unit=unit['id'],object_id=obj['object_id'],
                label=label['training_label'] if label else 'unscored',
                before=obj['baseline']['status'],after=obj['candidate']['status']))
    counts=Counter((x['label'],x['before'],x['after']) for x in changes)
    result=dict(status='paired_complete_geometry_pending_acceptance',kind=kind,
        units=len(current['units']),body_pairs=sum(len(x['objects']) for x in current['units']),
        baseline_aborts=sum(x['baseline_aborts'] for x in current['units']),
        candidate_aborts=sum(x['candidate_aborts'] for x in current['units']),
        changes=changes,summary=[dict(label=k[0],before=k[1],after=k[2],count=v) for k,v in counts.items()],
        original_geometry_and_identity_equal=True,production_modified=False,
        prior_source=str(prior_path))
    write_new(output,result);print(result['summary'])


if __name__=='__main__':
    p=argparse.ArgumentParser();p.add_argument('--root',type=Path,required=True)
    p.add_argument('--candidate',type=Path,required=True);p.add_argument('--output',type=Path,required=True)
    p.add_argument('--kind',choices=['new','old'],default='new')
    p.add_argument('--prior',type=Path);a=p.parse_args()
    compare(a.root,a.candidate,a.output,a.kind,a.prior)
