"""Refresh model margins without promoting execution diagnostics to labels."""
import argparse
from copy import deepcopy
from collections import Counter, defaultdict
from pathlib import Path

from ml_workspace.research.range_scope_metrics import read
from ml_workspace.datasets.action_workflow import write_new
from ml_workspace.research.reserved_range_audit import score_triggers


def refresh_saved_scope(queue, replay, metrics, scope_receipt):
    """Update execution risk from saved geometry, without changing any labels."""
    result = deepcopy(queue)
    items = {row['id']: row for row in result['items']
             if row['population'] == 'reserved_red_observation'}
    units = {unit['id']: unit for unit in replay['units']}
    if len(units) != len(replay['units']) or set(items) != set(units):
        raise ValueError('Queue and scope replay must contain identical observations')
    outcomes = {(unit['id'], obj['page_id'], obj['object_id']): obj
                for unit in replay['units'] for obj in unit['objects']}
    labels = defaultdict(list)
    seen = set()
    for label in metrics['objects']:
        key = label['unit'], label['page_id'], label['object_id']
        obj = outcomes.get(key)
        if key in seen or obj is None or (
            label['group'] != units[key[0]]['group']
            or label['previous_truth'] != obj['truth']
            or label.get('reference', {}) != obj.get('reference', {})
        ):
            raise ValueError('Scope label identity no longer matches execution')
        seen.add(key)
        labels[key[0]].append(dict(label, outcomes={'candidate': obj['candidate']['status']}))
    total = Counter()
    flags = ('protected_changed_pairs', 'boundary_changed_pairs',
             'target_residual_pairs', 'unresolved_scope_units')
    for key, unit in units.items():
        row = items[key]
        counts = score_triggers(unit, {'objects': labels[key]},
                                row['current_model']['triggered'], bool(unit['candidate_aborts']))
        total.update(counts)
        row['historical_diagnostic_counts'] = row.get('diagnostic_counts')
        row['diagnostic_counts'] = counts
        row['risk_flags'] = [f for f in row['risk_flags'] if f not in flags]
        row['risk_flags'].extend(f for f in flags if counts.get(f, 0))
        row['geometry_evidence'] = scope_receipt
        if 'exterior_change_geometry' in row:
            previous = row['exterior_change_geometry']
            current = {o['object_id']: o['candidate']['status'] for o in unit['objects']}
            row['historical_exterior_change_geometry'] = previous
            row['exterior_change_geometry'] = [dict(o, stored_outcome=current[o['object_id']])
                for o in previous if current[o['object_id']] != 'unchanged']
    priority = result['priority_order']
    result['items'].sort(key=lambda row: (
        min((priority.index(f) for f in row['risk_flags'] if f in priority), default=len(priority)),
        row['id']))
    result['current_scope'] = scope_receipt
    result['scope_counts'] = dict(total)
    result['scope_label_policy'] = 'reuse fixed conditional labels; refresh outcomes and risk only'
    return result


def refresh(root, output):
    historical = read(root/'review-queue-v5.json')
    numeric = {r['id']: r for r in read(root/'six-book-effect-forest-v1/parity-vectors.json.gz')['rows']}
    oof = {r['id']:r for r in read(root/'six-book-effect-margin12-v1/predictions.json.gz')}
    data = {r['id']:r for r in read(root/'six-book-unified-intent-v1/input.json.gz')['rows']}
    threshold = read(root/'unified-app-export-v2/unified-model.json')['threshold']
    effects = {r['id']:r for r in read(root/'normal-prefix-effect-v1.json')['rows']}
    items = []
    for source in historical['items']:
        if source['population'] != 'reserved_red_observation':
            continue  # Historical normal IDs require their own source identity.
        row = deepcopy(source)
        row['historical_model_fields'] = {k:row.pop(k) for k in (
            'probability','threshold','probability_margin_to_threshold','current_candidate') if k in row}
        row['historical_risk_flags'] = row['risk_flags']
        row['risk_flags'] = [flag for flag in row['risk_flags'] if flag != 'intent_disagrees_with_stock']
        items.append(row)
    present = {r['id'] for r in items}
    for key, row in data.items():
        if row['population']=='diagnostic_p2' or not row['runtime_eligible']:
            continue
        held = oof[key]
        missed = row['label']==1 and held['probability']<=held['thresholds']['editable_max_margin_v1']
        normal_trigger = row['population']=='normal' and numeric[key]['expected_probability']>threshold
        if (missed or normal_trigger) and key not in present:
            items.append(dict(id=key,group=row['group'],population=row['population'],
                review_status='pending',risk_flags=[]))
            present.add(key)
    for row in items:
        key = row['id']; score = numeric[key]['expected_probability']; held = oof[key]
        row['current_model'] = dict(score_scope='final_fit_numerical_replay_not_generalization',
            probability=score,threshold=threshold,triggered=score>threshold,margin=score-threshold)
        cut = held['thresholds']['editable_max_margin_v1']
        row['source_excluded'] = dict(probability=held['probability'],threshold=cut,
            margin=held['probability']-cut,triggered=held['probability']>cut)
        if data[key]['label']==1 and held['probability']<=cut:
            row['risk_flags'].append('source_excluded_intent_miss')
        if key in effects and score>threshold:
            effect=effects[key]
            row['normal_effect']=dict(would_edit=effect['would_edit'],aborted=effect['aborted'])
            row['risk_flags'].append('actual_normal_edit' if effect['would_edit'] or effect['aborted']
                                     else 'normal_trigger_without_edit')
    priority=['actual_normal_edit','protected_changed_pairs','boundary_changed_pairs',
              'source_excluded_intent_miss','target_residual_pairs','unresolved_scope_units',
              'normal_trigger_without_edit']
    items.sort(key=lambda row:(min((priority.index(f) for f in row['risk_flags'] if f in priority),
                                 default=len(priority)),row['id']))
    write_new(output,dict(schema_version=2,role='pending_review_from_saved_execution_receipts',
        not_training_truth=True,current_model='assets/models/scribble_intent_v2.json',
        current_scope='distance-contact-first-v1/integration-receipt.json',priority_order=priority,
        items=items,historical_normal_items=[r for r in historical['items']
              if r['population']=='normal_writing'],
        historical_normal_identity='Kept in historical source namespace; not joined to new N IDs by spelling',
        derived_from='review-queue-v5.json', formal_unseen_acceptance=False))
    print(f'{len(items)} current items; historical normal records retained separately')


if __name__=='__main__':
    p=argparse.ArgumentParser();p.add_argument('--root',required=True,type=Path)
    p.add_argument('--output',required=True,type=Path);a=p.parse_args();refresh(a.root,a.output)
