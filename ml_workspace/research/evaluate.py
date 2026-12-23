"""Grouped erase-intent study: primary annotator training, supplementary evaluation."""
from __future__ import annotations

import argparse
from collections import Counter
import json
from pathlib import Path
import time
import numpy as np

from ml_workspace.datasets.study import load_study
from ml_workspace.research import frozen_geometry as frozen
from ml_workspace.research.linear_study import Standardizer, choose_threshold, confusion, fit_logistic, training_indices, validate_training_author

CONTROL = frozen.CORE + frozen.MORPHOLOGY + frozen.INTERACTIONS
DUPLICATES = frozen.MORPHOLOGY + ['path_ratio']


def _write(path, value):
    path.write_text(json.dumps(value, ensure_ascii=False, indent=2, allow_nan=False)+'\n', encoding='utf-8')


def feature_matrix(rows, geometry_extractor, geometry_names, checkpoint=None):
    if not rows or len(set(geometry_names)) != len(geometry_names) or set(CONTROL) & set(geometry_names):
        raise ValueError('Expected nonempty rows and distinct additional feature names')
    values = []
    costs = []
    for row in rows:
        start = time.perf_counter()
        control = frozen.row_feature_values(row)
        geometry = geometry_extractor(row['points'])
        costs.append((time.perf_counter()-start)*1000)
        item = {name: control.get(name) for name in CONTROL}
        if geometry is not None and set(geometry) != set(geometry_names):
            raise ValueError('Geometry feature schema differs from predeclared definitions')
        if geometry is not None and not all(np.isfinite(float(v)) for v in geometry.values()):
            raise ValueError('Geometry extractor returned nonfinite values')
        item.update({name: None if geometry is None else geometry[name] for name in geometry_names})
        values.append(item)
        if checkpoint is not None:
            checkpoint.write(json.dumps({'row_id': row['row_id'], 'features': item}, allow_nan=False)+'\n')
            if len(values) % 250 == 0:
                checkpoint.flush()
                print(f'features {len(values)}/{len(rows)}', flush=True)
    names = CONTROL + list(geometry_names)
    x = np.array([[np.nan if item[name] is None else float(item[name]) for name in names] for item in values])
    if np.isinf(x).any():
        raise ValueError('Feature extraction returned nonfinite values')
    return names, x, values, {'total_ms': float(sum(costs)), 'median_ms': float(np.median(costs)),
                             'p95_ms': float(np.quantile(costs,.95)), 'max_ms': float(max(costs))}


def evaluate_variant(rows, matrix, names, groups, primary):
    if len(set(groups)) != len(groups) or set(groups) != {r['book_group'] for r in rows}:
        raise ValueError('Each body group must be held out exactly once')
    labels = np.array([row['label'] for row in rows])
    hard = np.array([row['features_dart'] is not None and bool(row['has_ink_targets']) for row in rows])
    margins = np.full(len(rows), np.nan)
    folds = {}
    for group in groups:
        train = training_indices(rows, group, primary)
        test = np.array([i for i,r in enumerate(rows) if r['book_group'] == group], dtype=int)
        prep = Standardizer.fit(matrix[train])
        tx, vx = prep.transform(matrix[train]), prep.transform(matrix[test])
        coefficients, bias, fit = fit_logistic(tx, labels[train])
        train_scores = tx @ coefficients + bias
        threshold = choose_threshold(train_scores[labels[train] == 0])
        scores = vx @ coefficients + bias
        margins[test] = scores - threshold
        folds[group] = {
            'train_row_ids': [rows[i]['row_id'] for i in train],
            'test_row_ids': [rows[i]['row_id'] for i in test],
            'train_counts': dict(Counter('negative' if rows[i]['label']==0 else rows[i]['annotation_author_id'] for i in train)),
            'threshold': threshold, 'training_negative_fpr': float((train_scores[labels[train]==0] > threshold).mean()),
            'fit': fit, 'preprocessing': prep.to_json(names),
            'coefficients': dict(zip(names, map(float,coefficients))), 'bias': bias,
        }
    if not np.isfinite(margins).all():
        raise ValueError('Every row must receive exactly one held-out score')
    return margins, (margins > 0) & hard, folds


def summarize(rows, predicted, primary):
    y = np.array([r['label'] for r in rows])
    negative = y == 0
    hard = np.array([r['features_dart'] is not None and bool(r['has_ink_targets']) for r in rows])
    participants = sorted({r['annotation_author_id'] for r in rows if r['label']==1})
    roles = {r['annotation_author_id']: r['evaluation_role'] for r in rows if r['label']==1 and 'evaluation_role' in r}
    result = {'normal_ink': confusion(y[negative],predicted[negative]), 'annotators': {}, 'by_body_group': {}}
    for participant in participants:
        mask = np.array([r.get('annotation_author_id') == participant for r in rows])
        result['annotators'][participant] = confusion(y[mask],predicted[mask])
        result['annotators'][participant]['hard_subset'] = confusion(y[mask & hard],predicted[mask & hard])
        if participant in roles:
            result['annotators'][participant]['evaluation_role'] = roles[participant]
            result['annotators'][participant]['metric_interpretation'] = ('agreement_with_nonstandard_marks_not_strict_acceptance'
                if roles[participant]=='nonstandard_test' else 'strict_standard_reference')
    result['normal_ink']['hard_subset'] = confusion(y[negative & hard], predicted[negative & hard])
    for group in sorted({r['book_group'] for r in rows}):
        mask = np.array([r['book_group'] == group for r in rows])
        block = {'normal_ink': confusion(y[mask & negative],predicted[mask & negative]), 'annotators': {}}
        block['normal_ink']['hard_subset'] = confusion(y[mask & negative & hard], predicted[mask & negative & hard])
        for participant in participants:
            pm = mask & np.array([r.get('annotation_author_id')==participant for r in rows])
            block['annotators'][participant] = confusion(y[pm],predicted[pm])
            block['annotators'][participant]['hard_subset'] = confusion(y[pm & hard],predicted[pm & hard])
        result['by_body_group'][group] = block
    result['macro_recall_nonempty_groups'] = {}
    for participant in participants:
        recall = [block['annotators'][participant]['recall'] for block in result['by_body_group'].values()
                  if block['annotators'][participant]['positive_count']]
        result['macro_recall_nonempty_groups'][participant] = float(np.mean(recall)) if recall else None
    result['ineligible_counts'] = {'positive': int(((y==1)&~hard).sum()), 'negative': int((negative&~hard).sum())}
    result['primary_annotator'] = primary
    result['evaluation_roles'] = roles
    return result


def comparison_changes(rows, predictions, before, after):
    return [
        {'row_id': r['row_id'], 'label': r['label'], 'body_group': r['book_group'],
         'annotation_author_id': r.get('annotation_author_id'),
         'change': ('removed_fn' if predictions[r['row_id']][after]['predicted'] else 'new_fn') if r['label'] else
                   ('new_fp' if predictions[r['row_id']][after]['predicted'] else 'removed_fp'),
         'before': predictions[r['row_id']][before], 'after': predictions[r['row_id']][after]}
        for r in rows if predictions[r['row_id']][before]['predicted'] != predictions[r['row_id']][after]['predicted']
    ]


def read_feature_prefix(path, rows, names):
    """Read an explicitly selected same-definition checkpoint; never infer one."""
    entries = []
    with Path(path).open(encoding='utf-8') as stream:
        for i, line in enumerate(stream):
            entry = json.loads(line)
            if i >= len(rows) or entry['row_id'] != rows[i]['row_id'] or set(entry['features']) != set(names):
                raise ValueError('Feature checkpoint identities, order or schema differ')
            if any(v is not None and not np.isfinite(float(v)) for v in entry['features'].values()):
                raise ValueError('Feature checkpoint contains nonfinite values')
            entries.append(entry)
    return entries


def run(manifest_path, output, primary='p1', feature_cache=None):
    from ml_workspace.research.trajectory_geometry import FEATURE_NAMES, extract_geometry
    output = Path(output)
    if output.exists() and (not output.is_dir() or any(output.iterdir())):
        raise FileExistsError('Use a new, empty study output directory')
    study = load_study(manifest_path)
    rows = study.rows
    if primary not in study.manifest['participants']:
        raise ValueError('Primary annotator is not registered')
    validate_training_author(rows,primary)
    names = CONTROL + list(FEATURE_NAMES)
    cached = read_feature_prefix(feature_cache, rows, names) if feature_cache is not None else []
    output.mkdir(parents=True,exist_ok=True)
    with (output/'features.jsonl').open('x',encoding='utf-8') as stream:
        for entry in cached:
            stream.write(json.dumps(entry,allow_nan=False)+'\n')
        if len(cached) < len(rows):
            _, _, fresh, timing = feature_matrix(rows[len(cached):], extract_geometry, FEATURE_NAMES, checkpoint=stream)
        else:
            fresh, timing = [], None
    values = [entry['features'] for entry in cached] + fresh
    matrix = np.array([[np.nan if v[n] is None else float(v[n]) for n in names] for v in values])
    extraction = {'feature_names': names, 'rows': len(rows), 'cached_rows': len(cached),
                  'fresh_rows': len(fresh), 'fresh_timing': timing,
                  'checkpoint_source': str(feature_cache) if feature_cache is not None else None,
                  'cached_timing_available': False}
    _write(output/'feature-extraction.json', extraction)
    geometry_names = list(FEATURE_NAMES)
    if len(geometry_names) != 15 or len(set(geometry_names)) != 15 or set(CONTROL) & set(geometry_names):
        raise ValueError('Expected frozen21 plus 15 distinct structural descriptors')
    duplicate_indices = [names.index(name) for name in DUPLICATES]
    variants = {
        'frozen21': (CONTROL,matrix[:,:len(CONTROL)]),
        'frozen21_plus_duplicates15': (CONTROL+['duplicate_'+n for n in DUPLICATES],np.column_stack([matrix[:,:len(CONTROL)],matrix[:,duplicate_indices]])),
        'frozen21_plus_geometry15': (names,matrix),
    }
    predictions = {r['row_id']: {'row_id':r['row_id'],'label':r['label'],'body_group':r['book_group'],
                                'annotation_author_id':r.get('annotation_author_id'),
                                'hard':r['features_dart'] is not None and bool(r['has_ink_targets'])}
                   for r in rows}
    results = {'study':study.summary(),'primary_annotator':primary,'feature_extraction':extraction,
               'feature_names':names,'variants':{},'runtime_promoted':False}
    groups=sorted(study.manifest['body_groups'])
    for variant,(columns,x) in variants.items():
        print('evaluating '+variant, flush=True)
        margins,predicted,folds=evaluate_variant(rows,x,columns,groups,primary)
        result=summarize(rows,predicted,primary)
        result['folds']=folds
        results['variants'][variant]=result
        for i,row in enumerate(rows):predictions[row['row_id']][variant]={'margin':float(margins[i]),'predicted':bool(predicted[i])}
    for mode in ['conservative','standard','sensitive']:
        pred=np.array([bool(r['baseline'][mode]['isErase']) for r in rows])
        results['variants']['dart_'+mode]=summarize(rows,pred,primary)
    _write(output/'evaluation.json',results)
    _write(output/'predictions.json',list(predictions.values()))
    _write(output/'changes.json',{
        before+'__to__'+after: comparison_changes(rows,predictions,before,after)
        for before,after in [('frozen21','frozen21_plus_duplicates15'),
                            ('frozen21','frozen21_plus_geometry15'),
                            ('frozen21_plus_duplicates15','frozen21_plus_geometry15')]
    })
    return results


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--manifest',required=True,type=Path)
    parser.add_argument('--output',required=True,type=Path)
    parser.add_argument('--primary-annotator',default='p1')
    parser.add_argument('--feature-cache',type=Path,help='Explicit same-definition prefix checkpoint; only missing rows are extracted')
    args=parser.parse_args()
    result=run(args.manifest,args.output,args.primary_annotator,args.feature_cache)
    print(json.dumps({name:{'annotators':v['annotators'],'normal_ink':v['normal_ink']} for name,v in result['variants'].items()},ensure_ascii=False,indent=2))


if __name__=='__main__':main()
