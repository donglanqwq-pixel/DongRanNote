"""Extract verified page-context features and evaluate a separate body extension."""
from __future__ import annotations

import argparse
import gzip
import json
from pathlib import Path
import time
import numpy as np

from ml_workspace.datasets.study import load_study
from ml_workspace.research.body_context import Stroke, PageContext
from ml_workspace.research.body_contacts import FEATURE_NAMES, prepare_body, extract_contacts
from ml_workspace.research.evaluate import CONTROL, _write, evaluate_variant, summarize, comparison_changes
from ml_workspace.research.linear_study import validate_training_author


def extract_context(rows, context_path, output):
    output = Path(output)
    if output.exists() and (not output.is_dir() or any(output.iterdir())):
        raise FileExistsError('Use a new empty context output directory')
    with gzip.open(context_path, 'rt', encoding='utf-8') as source:
        index = json.load(source)
    if index['schema_version'] != 1 or index['coordinates'] != 'page_local':
        raise ValueError('Unsupported context index')
    if set(index['bindings']) != {r['row_id'] for r in rows}:
        raise ValueError('Context binding IDs differ from fixed study rows')
    output.mkdir(parents=True, exist_ok=True)
    pages, prepared, values, costs = {}, {}, [], []
    with (output/'context-features.jsonl').open('x', encoding='utf-8') as stream:
        for row in rows:
            start = time.perf_counter()
            binding = index['bindings'][row['row_id']]
            key = binding['page_key']
            resolved = binding['context_status'] == 'resolved'
            if resolved and key not in pages:
                p = index['pages'][key]
                pages[key] = PageContext([Stroke(s['object_id'], s['source_index'], np.asarray(s['points'], float),
                                                tuple(s['bounds']), s['locked'], s['opacity']) for s in p['strokes']])
            expected_policy = 'negative_page_prefix' if row['label'] == 0 else 'positive_original_body'
            if binding['context_order_policy'] != expected_policy or (
                row['label'] == 0 and binding['prefix_count'] is None
            ) or (row['label'] == 1 and binding['prefix_count'] is not None):
                raise ValueError('Context temporal policy differs from row class')
            neighbors = pages[key].neighbors(row['points'], binding['prefix_count']) if resolved and row['points'] else []
            features, missing = None, None
            try:
                if not resolved:
                    missing = binding.get('context_missing_reason') or 'context_unresolved'
                else:
                    bodies = []
                    for stroke in neighbors:
                        ident = (key, stroke.source_index)
                        if ident not in prepared:
                            prepared[ident] = prepare_body(stroke.points)
                        bodies.append(prepared[ident])
                    features = extract_contacts(row['points'], bodies)
                    if features is None:
                        missing = 'degenerate_or_collapsed_gesture'
            except ValueError as error:
                # Keep unresolved geometry distinct from observed zero neighbors.
                missing = str(error)
            values.append({'row_id': row['row_id'], 'neighbors': len(neighbors) if resolved else None,
                           'context_status': binding['context_status'], 'feature_missing_reason': missing,
                           'features': {name: None if features is None else features[name] for name in FEATURE_NAMES}})
            costs.append((time.perf_counter()-start)*1000)
            stream.write(json.dumps(values[-1], allow_nan=False)+'\n')
            if len(values) % 100 == 0:
                stream.flush()
                print(f'body features {len(values)}/{len(rows)}', flush=True)
    report = {'rows': len(rows), 'pages': len(pages), 'prepared_body_objects': len(prepared),
              'missing_feature_rows': sum(v['feature_missing_reason'] is not None for v in values),
              'known_empty_neighbor_rows': sum(v['neighbors'] == 0 for v in values),
              'feature_names': FEATURE_NAMES,
              'cost': {'total_ms': float(sum(costs)), 'median_ms': float(np.median(costs)),
                       'p95_ms': float(np.quantile(costs, .95)), 'max_ms': float(max(costs))}}
    _write(output/'context-extraction.json', report)
    return values


def evaluate_context(study, intrinsic_path, context_output, primary='p1'):
    """Reuse the exact intrinsic candidate and its held-out predictions, no refit."""
    validate_training_author(study.rows,primary)
    intrinsic_path, output = Path(intrinsic_path), Path(context_output)
    for name in ('evaluation.json', 'predictions.json', 'changes.json'):
        if (output/name).exists():
            raise FileExistsError('Context evaluation output already exists')
    feature_rows = [json.loads(s) for s in (intrinsic_path/'features.jsonl').read_text(encoding='utf-8').splitlines()]
    context_rows = [json.loads(s) for s in (output/'context-features.jsonl').read_text(encoding='utf-8').splitlines()]
    rows = study.rows
    ids = [r['row_id'] for r in rows]
    if [r['row_id'] for r in feature_rows] != ids or [r['row_id'] for r in context_rows] != ids:
        raise ValueError('Intrinsic/context feature row identities or order differ')
    intrinsic_result = json.loads((intrinsic_path/'evaluation.json').read_text(encoding='utf-8'))
    if intrinsic_result['primary_annotator'] != primary:
        raise ValueError('Intrinsic training policy differs')
    intrinsic_names = intrinsic_result['feature_names']
    x = np.array([[np.nan if f['features'][n] is None else f['features'][n] for n in intrinsic_names] for f in feature_rows])
    c = np.array([[np.nan if f['features'][n] is None else f['features'][n] for n in FEATURE_NAMES] for f in context_rows])
    variants = {
        'frozen21_plus_geometry15_plus_duplicates9':
            (intrinsic_names+['duplicate_body_control_'+n for n in CONTROL[:9]], np.column_stack([x, x[:, :9]])),
        'frozen21_plus_geometry15_plus_body9': (intrinsic_names+FEATURE_NAMES, np.column_stack([x, c])),
    }
    predictions = {r['row_id']: r for r in json.loads((intrinsic_path/'predictions.json').read_text(encoding='utf-8'))}
    results = {'study': study.summary(), 'primary_annotator': primary, 'runtime_promoted': False,
               'intrinsic_source': str(intrinsic_path), 'variants': {}}
    for name, (columns, matrix) in variants.items():
        margins, predicted, folds = evaluate_variant(rows, matrix, columns, sorted(study.manifest['body_groups']), primary)
        report = summarize(rows, predicted, primary)
        report['folds'] = folds
        results['variants'][name] = report
        for i, row in enumerate(rows):
            predictions[row['row_id']][name] = {'predicted': bool(predicted[i]), 'margin': float(margins[i])}
    _write(output/'evaluation.json', results)
    _write(output/'predictions.json', list(predictions.values()))
    base = 'frozen21_plus_geometry15'
    dup, body = variants
    _write(output/'changes.json', {a+'__to__'+b: comparison_changes(rows,predictions,a,b)
                                    for a,b in [(base,dup),(base,body),(dup,body)]})
    return results


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--manifest', type=Path, required=True)
    parser.add_argument('--context', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--intrinsic', type=Path)
    args = parser.parse_args()
    study = load_study(args.manifest)
    extract_context(study.rows, args.context, args.output)
    if args.intrinsic:
        result = evaluate_context(study, args.intrinsic, args.output)
        print(json.dumps({n: {'annotators': v['annotators'], 'normal_ink': v['normal_ink']}
                          for n,v in result['variants'].items()}, indent=2))


if __name__ == '__main__':
    main()
