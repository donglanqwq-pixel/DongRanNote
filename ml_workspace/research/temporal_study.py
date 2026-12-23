"""Grouped temporal-progression extension of the fixed body-contact candidate."""
import argparse
import json
from pathlib import Path
import time
import numpy as np

from ml_workspace.datasets.study import load_study
from ml_workspace.research.evaluate import CONTROL, _write, evaluate_variant, summarize, comparison_changes
from ml_workspace.research.temporal_geometry import FEATURE_NAMES, extract_temporal


def _matrix(path, rows, names):
    entries = [json.loads(line) for line in Path(path).read_text(encoding='utf-8').splitlines()]
    if [e['row_id'] for e in entries] != [r['row_id'] for r in rows]:
        raise ValueError('Feature rows differ from fixed study order')
    if any(set(e['features']) != set(names) for e in entries):
        raise ValueError('Feature schema differs from declared columns')
    return np.array([[np.nan if e['features'][n] is None else e['features'][n] for n in names] for e in entries], float)


def run(manifest, intrinsic, context, output, primary='p1'):
    intrinsic, context, output = Path(intrinsic), Path(context), Path(output)
    if output.exists() and (not output.is_dir() or any(output.iterdir())):
        raise FileExistsError('Use a new empty temporal output directory')
    study = load_study(manifest)
    rows = study.rows
    base_report = json.loads((context/'evaluation.json').read_text(encoding='utf-8'))
    if base_report['primary_annotator'] != primary:
        raise ValueError('Base training policy differs')
    original_names = json.loads((intrinsic/'evaluation.json').read_text(encoding='utf-8'))['feature_names']
    context_names = json.loads((context/'context-extraction.json').read_text(encoding='utf-8'))['feature_names']
    names = original_names+context_names
    if len(set(names+FEATURE_NAMES)) != len(names)+len(FEATURE_NAMES):
        raise ValueError('Temporal descriptors must be distinct')
    base = np.column_stack([_matrix(intrinsic/'features.jsonl',rows,original_names),
                            _matrix(context/'context-features.jsonl',rows,context_names)])
    output.mkdir(parents=True,exist_ok=True)
    values, costs = [], []
    with (output/'temporal-features.jsonl').open('x',encoding='utf-8') as stream:
        for row in rows:
            start = time.perf_counter()
            feature = extract_temporal(row['points'])
            costs.append((time.perf_counter()-start)*1000)
            feature = feature or dict.fromkeys(FEATURE_NAMES)
            values.append(feature)
            stream.write(json.dumps({'row_id':row['row_id'],'features':feature},allow_nan=False)+'\n')
            if len(values)%1000==0:
                stream.flush()
                print(f'temporal features {len(values)}/{len(rows)}',flush=True)
    extra = np.array([[np.nan if f[n] is None else f[n] for n in FEATURE_NAMES] for f in values])
    variants = {
        'body45_plus_duplicates6': (names+['duplicate_temporal_control_'+n for n in CONTROL[:6]],np.column_stack([base,base[:,:6]])),
        'body45_plus_temporal6': (names+FEATURE_NAMES,np.column_stack([base,extra])),
    }
    entries = json.loads((context/'predictions.json').read_text(encoding='utf-8'))
    if [e['row_id'] for e in entries] != [r['row_id'] for r in rows]:
        raise ValueError('Prediction rows differ from fixed study order')
    predictions = {e['row_id']:e for e in entries}
    result = {'study':study.summary(),'primary_annotator':primary,'runtime_promoted':False,'variants':{},
              'feature_extraction':{'rows':len(rows),'missing':sum(all(v is None for v in f.values()) for f in values),
                                    'total_ms':float(sum(costs)),'median_ms':float(np.median(costs)),
                                    'p95_ms':float(np.quantile(costs,.95))}}
    for name,(columns,matrix) in variants.items():
        margins,predicted,folds = evaluate_variant(rows,matrix,columns,sorted(study.manifest['body_groups']),primary)
        report = summarize(rows,predicted,primary)
        report['folds'] = folds
        result['variants'][name] = report
        for i,row in enumerate(rows):
            predictions[row['row_id']][name] = {'predicted':bool(predicted[i]),'margin':float(margins[i])}
    _write(output/'evaluation.json',result)
    _write(output/'predictions.json',list(predictions.values()))
    base_name = 'frozen21_plus_geometry15_plus_body9'
    duplicate,candidate = variants
    _write(output/'changes.json',{a+'__to__'+b:comparison_changes(rows,predictions,a,b)
                                    for a,b in [(base_name,duplicate),(base_name,candidate),(duplicate,candidate)]})
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ('manifest','intrinsic','context','output'):
        parser.add_argument('--'+name,type=Path,required=True)
    args = parser.parse_args()
    result = run(args.manifest,args.intrinsic,args.context,args.output)
    print(json.dumps({n:{'annotators':v['annotators'],'normal_ink':v['normal_ink']} for n,v in result['variants'].items()},indent=2))


if __name__ == '__main__':
    main()
