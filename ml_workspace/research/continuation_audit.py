"""Reconcile exported research receipts without fitting or changing runtime models.

The input contains private object observations. Keep the output under the ignored
dataset directory. Conversation code is evidence only and is never executed.
"""
from __future__ import annotations

import argparse
import ast
from collections import Counter, defaultdict
import csv
import json
import math
from pathlib import Path


def read_csv(path):
    with Path(path).open(encoding='utf-8-sig', newline='') as stream:
        return list(csv.DictReader(stream))


def read_json(path):
    return json.loads(Path(path).read_text(encoding='utf-8-sig'))


def message_text(message):
    content = message.get('content', {})
    if isinstance(content.get('text'), str):
        return content['text']
    return '\n'.join(part for part in content.get('parts', [])
                     if isinstance(part, str))


def active_path(conversation):
    mapping = conversation['mapping']
    current = conversation['current_node']
    result, seen = [], set()
    while current is not None:
        if current in seen:
            raise ValueError('Conversation parent cycle')
        seen.add(current)
        node = mapping[current]
        result.append(node)
        current = node.get('parent')
    return list(reversed(result))


def object_key(row):
    return tuple(row[key] for key in
                 ('source', 'page', 'red_index', 'purple_index', 'blue_index'))


def audit_scope(package):
    features = read_csv(package / 'data/object_scope_features.csv')
    predictions = read_csv(package / 'results/object_scope_oof_predictions.csv')
    feature_map = {object_key(row): row for row in features}
    prediction_map = {object_key(row): row for row in predictions}
    if (len(feature_map) != len(features) or len(prediction_map) != len(predictions)
            or feature_map.keys() != prediction_map.keys()):
        raise ValueError('Object features and predictions must match exactly once')
    actions = defaultdict(list)
    folds = defaultdict(Counter)
    for row in predictions:
        feature = feature_map[object_key(row)]
        if row['label'] != feature['label'] or row['label'] not in ('whole', 'protect'):
            raise ValueError('Prediction labels differ from exported input')
        probability = float(row['probability'])
        prediction = int(probability >= .5)
        expected = int(row['label'] == 'whole')
        error = int(prediction != expected)
        if (not math.isfinite(probability) or not 0 <= probability <= 1
                or prediction != int(row['prediction']) or error != int(row['error'])):
            raise ValueError('Invalid probability or inconsistent stored decision')
        action = f"{row['source']}:{row['page']}:{row['red_index']}"
        if row['action_key'] != action or feature['action_key'] != action:
            raise ValueError('Action identity differs from source/page/red index')
        kind = ('tp' if prediction else 'fn') if expected else ('fp' if prediction else 'tn')
        folds[row['source']][kind] += 1
        actions[action].append(row)

    failures, confidence = [], []
    for action, rows in sorted(actions.items()):
        source = rows[0]['source']
        missed = sum(row['label'] == 'whole' and int(row['prediction']) == 0 for row in rows)
        harmed = sum(row['label'] == 'protect' and int(row['prediction']) == 1 for row in rows)
        exact = int(missed == harmed == 0)
        folds[source]['actions'] += 1
        folds[source]['exact_actions'] += exact
        folds[source]['missed_actions'] += int(missed > 0)
        folds[source]['harmed_actions'] += int(harmed > 0)
        confidence.append(dict(action_key=action, exact=exact, n_objects=len(rows),
            min_object_confidence=min(max(float(r['probability']), 1-float(r['probability']))
                                      for r in rows)))
        failures.append(dict(action_key=action, failed=1-exact,
                             false_delete=harmed, missed=missed))

    discrepancies = []
    for name, actual, keys in (
        ('action_failure_audit.csv', failures, ('failed', 'false_delete', 'missed')),
        ('action_selective_confidence.csv', confidence,
         ('exact', 'n_objects', 'min_object_confidence')),
    ):
        supplied_rows = read_csv(package / 'results' / name)
        supplied = {r['action_key']: r for r in supplied_rows}
        if len(supplied_rows) != len(actions) or supplied.keys() != actions.keys():
            raise ValueError(f'{name}: incomplete action coverage')
        for row in actual:
            for key in keys:
                if not math.isclose(float(supplied[row['action_key']][key]), row[key],
                                    rel_tol=1e-10, abs_tol=1e-10):
                    discrepancies.append(dict(file=name, action=row['action_key'], field=key))
    risk = []
    for supplied in read_csv(package / 'results/action_selective_risk_coverage.csv'):
        threshold = float(supplied['min_confidence'])
        covered = [r for r in confidence if r['min_object_confidence'] >= threshold]
        exact = sum(r['exact'] for r in covered)
        values = dict(covered_actions=len(covered), exact_actions=exact,
            total_actions=len(actions), abstained_actions=len(actions)-len(covered),
            coverage=len(covered)/len(actions), conditional_exact_rate=exact/len(covered))
        for key, value in values.items():
            if not math.isclose(float(supplied[key]), value, rel_tol=1e-10, abs_tol=1e-10):
                discrepancies.append(dict(file='action_selective_risk_coverage.csv', field=key,
                                          threshold=threshold))
        risk.append(dict(min_confidence=threshold, **values,
                         all_action_success_rate=exact/len(actions)))

    for row in read_csv(package / 'results/object_scope_cross_source_metrics.csv'):
        actual = folds[row['test']]
        for key in ('tp', 'fn', 'fp', 'tn', 'actions', 'action_exact'):
            actual_key = 'exact_actions' if key == 'action_exact' else key
            if int(row[key]) != actual[actual_key]:
                discrepancies.append(dict(file='object_scope_cross_source_metrics.csv',
                                          source=row['test'], field=key))
    total = sum(folds.values(), Counter())
    dictionary = read_json(package / 'results/feature_dictionary.json')
    gesture_rows = read_csv(package / 'data/stroke_intent_diagnostic_features.csv')
    gesture_features = set(gesture_rows[0]) - {'source', 'page', 'object_index', 'label', 'class'}
    gesture_counts = defaultdict(Counter)
    for row in gesture_rows:
        gesture_counts[row['source']]['positive' if int(row['label']) else 'negative'] += 1
    return dict(object_observations=len(predictions), folds=dict(folds), total=dict(total),
                action_exact_rate=total['exact_actions']/total['actions'],
                risk_coverage=risk, receipt_discrepancies=discrepancies,
                scope_model_feature_count=len(dictionary['object_scope_model_features']),
                gesture_diagnostic=dict(rows=len(gesture_rows), counts=dict(gesture_counts),
                    feature_count=len(gesture_features), declared_but_absent=sorted(
                        set(dictionary['gesture_diagnostic_features'])-gesture_features),
                    present_but_undeclared=sorted(gesture_features-
                        set(dictionary['gesture_diagnostic_features']))))


def conversation_receipts(conversation):
    path = active_path(conversation)
    # The final resumed environment is identifiable from an actual code call,
    # independently of the wording used in the surrounding conversation.
    starts = [i for i, node in enumerate(path) if
              'base="/mnt/data/WinterNote_98pct_20261120"' in
              message_text(node.get('message') or {})]
    if len(starts) != 1:
        raise ValueError('Cannot uniquely identify the final continuation segment')
    resumed = starts[0]
    phase_starts = [i for i, node in enumerate(path[:resumed])
        if (node.get('message') or {}).get('author', {}).get('role') == 'user'
        and '实际通过率≥98%' in message_text(node.get('message') or {})]
    if len(phase_starts) != 1:
        raise ValueError('Cannot uniquely identify the final acceptance request')
    start = phase_starts[0]
    receipts, errors = [], []
    for index, node in enumerate(path[start:], start):
        message = node.get('message') or {}
        text = message_text(message)
        content_type = message.get('content', {}).get('content_type')
        role = message.get('author', {}).get('role')
        receipts.append(dict(index=index, node_id=node['id'], role=role,
            recipient=message.get('recipient'), content_type=content_type,
            create_time=message.get('create_time'), text=text))
        if content_type == 'execution_output' and 'Traceback' in text:
            errors.append(dict(index=index, node_id=node['id'],
                kind='subprocess_stderr_after_success' if text.startswith('return 0') else 'call_failure'))
    active_ids = {n['id'] for n in path}
    branches = []
    for node_id, node in conversation['mapping'].items():
        if node_id not in active_ids and not node.get('children'):
            message = node.get('message') or {}
            branches.append(dict(node_id=node_id, create_time=message.get('create_time'),
                                 role=message.get('author', {}).get('role')))
    intent_comparisons, unfinished = [], []
    for index in range(start, len(path)):
        message = path[index].get('message') or {}
        text = message_text(message)
        if text.startswith('intent_results55={}\n'):
            following = path[index+1].get('message') or {}
            if following.get('content', {}).get('content_type') != 'execution_output':
                raise ValueError('Intent comparison has no adjacent output receipt')
            for (features, model), tp, fn, fp, tn, recall, precision in ast.literal_eval(
                    message_text(following)):
                intent_comparisons.append(dict(features=features, model=model,
                    tp=tp, fn=fn, fp=fp, tn=tn,
                    reported_recall_rounded=recall, reported_precision_rounded=precision,
                    code_node=path[index]['id'], output_node=path[index+1]['id']))
        if text.startswith('nested_threshold_results={}\n'):
            following = path[index+1].get('message') or {}
            unfinished.append(dict(index=index, node_id=path[index]['id'],
                task='nested intent threshold calibration',
                output_observed=following.get('author', {}).get('role') == 'tool'))
    return dict(active_nodes=len(path), exported_nodes=len(conversation['mapping']),
        segment_start=start, resumed_environment_start=resumed,
        segment_end=len(path)-1, receipts=receipts,
        intent_comparison_receipts=intent_comparisons, unfinished_calls=unfinished,
        errors=errors, alternate_leaves=branches,
        replacement_character_count=sum(message_text(n.get('message') or {}).count('\ufffd')
                                        for n in path))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--package', required=True, type=Path)
    parser.add_argument('--conversation', required=True, type=Path)
    parser.add_argument('--output', required=True, type=Path)
    args = parser.parse_args()
    if args.output.exists():
        raise FileExistsError(args.output)
    result = dict(schema_version=1, scope=audit_scope(args.package),
        conversation=conversation_receipts(read_json(args.conversation)),
        unit='weakly labelled object decisions grouped by source/page/red object',
        runtime_replay=False, production_model_modified=False)
    args.output.parent.mkdir(parents=True, exist_ok=True)
    with args.output.open('x', encoding='utf-8') as stream:
        json.dump(result, stream, ensure_ascii=False, indent=2, allow_nan=False)
    print(json.dumps(dict(output=str(args.output),
        exact_actions=result['scope']['total']['exact_actions'],
        actions=result['scope']['total']['actions'],
        discrepancies=len(result['scope']['receipt_discrepancies']),
        recovered_messages=len(result['conversation']['receipts']),
        unfinished_calls=result['conversation']['unfinished_calls']), ensure_ascii=False))


if __name__ == '__main__':
    main()
