"""Apply explicit human decisions to a new review artifact, never canonical truth."""
import argparse
from collections import Counter
from copy import deepcopy
import json
from pathlib import Path

BODY_DECISIONS={'delete_whole','delete_inside','protect','uncertain','ignore'}
SCOPE_DECISIONS={'uncertain','ignore'}


def apply_decisions(queue,document):
    if document.get('schema_version')!=1 or not isinstance(document.get('reviewer_id'),str) or not document['reviewer_id'].strip():
        raise ValueError('Human decision document requires schema1 and a reviewer ID')
    decisions=document.get('decisions')
    if not isinstance(decisions,list) or not decisions:
        raise ValueError('At least one explicit human decision is required')
    result=deepcopy(queue)
    by_key={r['review_key']:r for r in result}
    if len(by_key)!=len(result):
        raise ValueError('Review queue identities must be unique')
    seen=set()
    for decision in decisions:
        key=decision.get('review_key')
        if key in seen or key not in by_key:
            raise ValueError('Duplicate or unknown human review identity')
        seen.add(key)
        row=by_key[key]
        if decision.get('source_keys')!=row['source_keys']:
            raise ValueError('Source membership changed; review against the intended fixed queue')
        choice=decision.get('decision')
        allowed=BODY_DECISIONS if row['kind']=='body' else SCOPE_DECISIONS
        if choice not in allowed:
            raise ValueError('A non-body review item cannot authorize deletion targets')
        if row['truth'] is not None or row['review_status']!='pending':
            raise ValueError('Use the immutable pending queue and one current decision document')
        row['human_decision']=choice
        row['reviewer_id']=document['reviewer_id']
        row['review_comment']=decision.get('comment','')
        row['review_status']='uncertain' if choice=='uncertain' else 'ignored' if choice=='ignore' else 'confirmed'
        row['truth']=choice if choice in {'delete_whole','delete_inside','protect'} else None
    return {'schema_version':1,'role':'explicit_human_review','canonical_truth_modified':False,
            'reviewer_id':document['reviewer_id'],'human_decision_count':len(decisions),
            'status_counts':dict(Counter(r['review_status'] for r in result)),
            'queue':result}


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    for name in ('queue','decisions','output'):
        parser.add_argument('--'+name,type=Path,required=True)
    args=parser.parse_args()
    if args.output.exists():
        raise FileExistsError('Human review output cannot overwrite an existing artifact')
    queue=json.loads(args.queue.read_text(encoding='utf-8'))
    decisions=json.loads(args.decisions.read_text(encoding='utf-8'))
    result=apply_decisions(queue,decisions)
    result['source_queue']=str(args.queue)
    args.output.parent.mkdir(parents=True,exist_ok=True)
    with args.output.open('x',encoding='utf-8') as stream:
        json.dump(result,stream,ensure_ascii=False,indent=2,allow_nan=False)
        stream.write('\n')


if __name__=='__main__':
    main()
