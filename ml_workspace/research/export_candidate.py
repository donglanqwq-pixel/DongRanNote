"""Fit the fixed body45 research candidate on primary rows, without promotion."""
import argparse
import json
from pathlib import Path
import numpy as np

from ml_workspace.datasets.study import load_study
from ml_workspace.research.evaluate import _write
from ml_workspace.research.hard_negative_study import hard_weights
from ml_workspace.research.linear_study import Standardizer, fit_logistic, choose_threshold, validate_training_author
from ml_workspace.research.temporal_study import _matrix


def primary_fit_indices(rows):
    validate_training_author(rows,'p1')
    return np.array([i for i,r in enumerate(rows) if r['label']==0 or r.get('annotation_author_id')=='p1'],dtype=int)


def run(manifest,intrinsic,context,output):
    intrinsic,context,output = Path(intrinsic),Path(context),Path(output)
    if output.exists():
        raise FileExistsError('Candidate export cannot overwrite an existing artifact')
    study = load_study(manifest)
    original_names = json.loads((intrinsic/'evaluation.json').read_text(encoding='utf-8'))['feature_names']
    body_names = json.loads((context/'context-extraction.json').read_text(encoding='utf-8'))['feature_names']
    names = original_names+body_names
    if len(names) != 45 or len(set(names)) != 45:
        raise ValueError('The chosen candidate requires exactly the fixed body45 schema')
    matrix = np.column_stack([_matrix(intrinsic/'features.jsonl',study.rows,original_names),
                              _matrix(context/'context-features.jsonl',study.rows,body_names)])
    indices = primary_fit_indices(study.rows)
    rows = [study.rows[i] for i in indices]
    labels = np.array([r['label'] for r in rows])
    eligible = np.array([r['features_dart'] is not None and bool(r['has_ink_targets']) for r in rows])
    prep = Standardizer.fit(matrix[indices])
    x = prep.transform(matrix[indices])
    seed,bias,_ = fit_logistic(x,labels)
    weights = hard_weights(x@seed+bias,labels,eligible)
    repeated = np.repeat(np.arange(len(rows)),weights)
    coefficients,bias,fit = fit_logistic(x[repeated],labels[repeated])
    scores = x@coefficients+bias
    threshold = choose_threshold(scores[labels==0])
    result = {
        'format':'dongran-erase-research-linear','version':1,'runtime_promoted':False,
        'feature_names':names,'preprocessing':prep.to_json(names),
        'coefficients':dict(zip(names,map(float,coefficients))),'bias':bias,
        'decision':{'threshold':threshold,'comparison':'strictly_greater','score':'standardized feature dot coefficient plus bias',
                    'eligibility':'original features_dart non-null and has_ink_targets'},
        'training':{'primary_annotator_id':'p1','primary_positive_count':int(labels.sum()),
                    'negative_count':int((labels==0).sum()),'supplementary_fit_count':0,
                    'row_ids':[r['row_id'] for r in rows],
                    'hard_negative_weights':{rows[i]['row_id']:int(weights[i]) for i in np.flatnonzero(weights>1)},
                    'expanded_optimizer_rows':len(repeated),'fit':fit,
                    'training_negative_fpr':float((scores[labels==0]>threshold).mean())},
        'evaluation':'Use separate six-body held-out reports; training counts do not estimate deployment performance',
        'deployment_conditions':['equivalent bounded platform feature extraction','cross-page gesture contract',
                                 'independent new data','actual deletion-range and device performance acceptance'],
    }
    output.parent.mkdir(parents=True,exist_ok=True)
    _write(output,result)
    return result


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    for name in ('manifest','intrinsic','context','output'):
        parser.add_argument('--'+name,type=Path,required=True)
    args=parser.parse_args()
    result=run(args.manifest,args.intrinsic,args.context,args.output)
    print(json.dumps({k:result['training'][k] for k in ['primary_positive_count','negative_count','supplementary_fit_count','training_negative_fpr']},indent=2))


if __name__=='__main__':
    main()
