"""One fixed train-only hard-negative weighting experiment, not data relabeling."""
import argparse
from collections import Counter
import json
import math
from pathlib import Path
import numpy as np

from ml_workspace.datasets.study import load_study
from ml_workspace.research.evaluate import CONTROL, _write, summarize, comparison_changes
from ml_workspace.research.linear_study import Standardizer, training_indices, fit_logistic, choose_threshold
from ml_workspace.research.temporal_study import _matrix


def hard_weights(scores, labels, eligible):
    scores, labels, eligible = np.asarray(scores,float), np.asarray(labels), np.asarray(eligible,bool)
    if scores.ndim != 1 or scores.shape != labels.shape or scores.shape != eligible.shape or not np.isfinite(scores).all():
        raise ValueError('Aligned finite training scores are required')
    candidates = np.flatnonzero((labels == 0) & eligible)
    weights = np.ones(len(scores),dtype=int)
    if len(candidates):
        count = max(1,math.ceil(.01*len(candidates)))
        cutoff = np.partition(scores[candidates],len(candidates)-count)[len(candidates)-count]
        weights[candidates[scores[candidates] >= cutoff]] = 10
    return weights


def weighted_variant(rows,matrix,names,seed_folds,primary='p1'):
    labels = np.array([r['label'] for r in rows])
    eligible = np.array([r['features_dart'] is not None and bool(r['has_ink_targets']) for r in rows])
    margins,folds = np.full(len(rows),np.nan),{}
    for group,seed in seed_folds.items():
        train = training_indices(rows,group,primary)
        test = np.array([i for i,r in enumerate(rows) if r['book_group']==group],dtype=int)
        if seed['train_row_ids'] != [rows[i]['row_id'] for i in train] or seed['test_row_ids'] != [rows[i]['row_id'] for i in test]:
            raise ValueError('Seed fold identities differ from primary study policy')
        if set(seed['preprocessing']) != set(names) or set(seed['coefficients']) != set(names):
            raise ValueError('Seed feature schema differs')
        meta = seed['preprocessing']
        prep = Standardizer(np.array([meta[n]['median'] for n in names]),np.array([meta[n]['mean'] for n in names]),
                            np.array([meta[n]['std'] for n in names]),np.array([meta[n]['active'] for n in names],bool))
        tx,vx = prep.transform(matrix[train]),prep.transform(matrix[test])
        seed_scores = tx@np.array([seed['coefficients'][n] for n in names])+seed['bias']
        weights = hard_weights(seed_scores,labels[train],eligible[train])
        repeated = np.repeat(np.arange(len(train)),weights)
        coefficients,bias,fit = fit_logistic(tx[repeated],labels[train][repeated])
        train_scores = tx@coefficients+bias
        threshold = choose_threshold(train_scores[labels[train]==0])
        margins[test] = vx@coefficients+bias-threshold
        folds[group] = {'train_row_ids':seed['train_row_ids'],'test_row_ids':seed['test_row_ids'],
                        'train_counts':dict(Counter('negative' if rows[i]['label']==0 else rows[i]['annotation_author_id'] for i in train)),
                        'hard_negative_weights':{rows[train[i]]['row_id']:int(weights[i]) for i in np.flatnonzero(weights>1)},
                        'logical_training_rows':len(train),'expanded_fit_rows':len(repeated),
                        'preprocessing':meta,'coefficients':dict(zip(names,map(float,coefficients))),
                        'bias':bias,'threshold':threshold,'fit':fit,
                        'training_negative_fpr':float((train_scores[labels[train]==0]>threshold).mean())}
    if not np.isfinite(margins).all():
        raise ValueError('Every original row needs one held-out score')
    return margins,(margins>0)&eligible,folds


def run(manifest,intrinsic,context,output):
    intrinsic,context,output = Path(intrinsic),Path(context),Path(output)
    if output.exists() and (not output.is_dir() or any(output.iterdir())):
        raise FileExistsError('Use a new empty experiment output directory')
    study = load_study(manifest)
    primary_report = json.loads((intrinsic/'evaluation.json').read_text(encoding='utf-8'))
    body_report = json.loads((context/'evaluation.json').read_text(encoding='utf-8'))
    if primary_report['primary_annotator'] != 'p1' or body_report['primary_annotator'] != 'p1':
        raise ValueError('Both seeds must use the primary-only policy')
    columns = primary_report['feature_names']
    body_columns = json.loads((context/'context-extraction.json').read_text(encoding='utf-8'))['feature_names']
    x = _matrix(intrinsic/'features.jsonl',study.rows,columns)
    body_x = _matrix(context/'context-features.jsonl',study.rows,body_columns)
    predictions = json.loads((context/'predictions.json').read_text(encoding='utf-8'))
    if [r['row_id'] for r in predictions] != [r['row_id'] for r in study.rows]:
        raise ValueError('Seed predictions differ from fixed study row order')
    predictions = {r['row_id']:r for r in predictions}
    variants = {
        'frozen21_hard_negative_weighting': ('frozen21',CONTROL,x[:,:len(CONTROL)],primary_report['variants']['frozen21']['folds']),
        'body45_hard_negative_weighting': ('frozen21_plus_geometry15_plus_body9',columns+body_columns,np.column_stack([x,body_x]),
                                          body_report['variants']['frozen21_plus_geometry15_plus_body9']['folds']),
    }
    result = {'study':study.summary(),'primary_annotator':'p1','runtime_promoted':False,'variants':{}}
    for name,(_,names,matrix,seed) in variants.items():
        margins,predicted,folds = weighted_variant(study.rows,matrix,names,seed)
        report = summarize(study.rows,predicted,'p1');report['folds']=folds
        result['variants'][name] = report
        for i,row in enumerate(study.rows):
            predictions[row['row_id']][name] = {'predicted':bool(predicted[i]),'margin':float(margins[i])}
    output.mkdir(parents=True,exist_ok=True)
    _write(output/'evaluation.json',result)
    _write(output/'predictions.json',list(predictions.values()))
    _write(output/'changes.json',{seed+'__to__'+name:comparison_changes(study.rows,predictions,seed,name)
                                   for name,(seed,_,_,_) in variants.items()})
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ('manifest','intrinsic','context','output'):
        parser.add_argument('--'+name,type=Path,required=True)
    args=parser.parse_args()
    result=run(args.manifest,args.intrinsic,args.context,args.output)
    print(json.dumps({n:{'p1':v['annotators']['p1']['tp'],'p2':v['annotators']['p2']['tp'],'fp':v['normal_ink']['fp']}
                      for n,v in result['variants'].items()},indent=2))


if __name__=='__main__':
    main()
