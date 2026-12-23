"""Audit recorded partial-completion predicates without changing any proposal.

These are range-completion scores, not the twelve-feature intent score.
"""
import argparse
from collections import Counter
import json
import math
import re
from pathlib import Path

from ml_workspace.datasets.action_workflow import write_new
from ml_workspace.research.frozen_acceptance import ROOT, PRIVATE, verify
from ml_workspace.research.range_execution_replay import read

BASE = PRIVATE / 'frozen-acceptance-20261121'


def model(name):
    source = (ROOT / 'lib/core/scribble_range' / name).read_text(encoding='utf-8')
    payload = source[source.index('{'):source.rindex('}') + 1]
    # The checked-in exporter emits JSON scalars/arrays with Dart trailing commas.
    return json.loads(re.sub(r',(?=\s*[}\]])', '', payload))


def score(forest, values):
    raw = forest['base']
    for tree in forest['trees']:
        index = 0
        while tree[index][4] is not True:
            node = tree[index]
            value = values[node[0]]
            left = node[6] is True if math.isnan(value) else value <= node[1]
            index = node[2] if left else node[3]
        raw += tree[index][5]
    return 1 / (1 + math.exp(-raw))


def nonvertical_call_work(scene, input_scene, snapshot, original_lengths, initial_gate):
    """Reproduce the fixed union-work predicate from recorded native geometry."""
    trace = scene['trace']
    base = next(row for row in trace if row['stage'] == 'base_geometric_ownership')
    entries = next(row for row in snapshot['rows'] if row['stage'] == 'before_rows')['entries']
    removed = set(base['whole'])
    reserved = set(snapshot['reserved'])
    for row in trace:
        if row['stage'] == '_completeRowBoundaryStrokes':
            removed.update(row['proposed'])
    candidates = {entry['id'] for entry in entries if entry['id'] not in removed
                  and entry['id'] not in reserved and entry['vertical_reachable']}
    for row in trace:
        if row['stage'] == 'learnedWholeProposals' and row.get('destination') == 'removed':
            removed.update(row['proposed'])
    additional = {entry['id'] for entry in entries if entry['id'] not in removed
                  and entry['id'] not in reserved and entry['clipped']
                  and not entry['vertical_reachable']}
    segments = len(input_scene['points']) - 1
    initial_work = sum((4 * original_lengths[identity] + 125) * segments for identity in candidates)
    if initial_work != initial_gate['work'] or len(candidates) != initial_gate['candidate_count']:
        raise ValueError('Saved display geometry does not reproduce the actual native candidate-work predicate')
    combined_work = sum((4 * original_lengths[identity] + 125) * segments
                        for identity in candidates | additional)
    return {'initial_work': initial_work, 'combined_work': combined_work,
            'limit': initial_gate['limit'], 'additional_ids': sorted(additional),
            'allowed': combined_work <= initial_gate['limit']}


def audit(directory):
    findings = read(directory / 'findings-v2.json')
    native = read(directory / 'native-traces.json.gz')
    scenes = {(row['unit'], row['page_id']): row for row in native['scenes']}
    inputs = {(row['unit'], row['page_id']): row for row in read(directory / 'input.json.gz')['scenes']}
    saved_new = read(PRIVATE / 'bounded-return-candidate-v2/new-replay.json.gz')
    new_units = {unit['id']: unit for unit in saved_new['units']}
    primary = model('range_model.g.dart')
    supplement = model('range_supplement_model.g.dart')
    rows = []
    for residual in findings['rows']:
        potential = residual['potential_score']
        if potential is None:
            continue
        if potential['state'] != 'measured':
            raise ValueError('Keep unmeasured geometry separate from numerical scores')
        features = potential['features']
        current_primary, current_supplement = score(primary, features), score(supplement, features)
        if (abs(current_primary - potential['primary']) > 1e-12 or
                abs(current_supplement - potential['supplement']) > 1e-12):
            raise ValueError('Recorded range score differs from the frozen model')
        scene = scenes[(residual['unit'], residual['page_id'])]
        snapshot = next(row for row in scene['trace'] if row['stage'] == 'diagnostic_rows_snapshot')
        diagnostics = snapshot['rows']
        entries = next(row for row in diagnostics if row['stage'] == 'before_rows')['entries']
        entry = next(row for row in entries if row['id'] == residual['object_id'])
        ends = [row for row in diagnostics if row['stage'] == 'row_end']
        valid_end = len(ends) == 1 and not any(ends[0][key] for key in
                    ('row_failed', 'row_budget', 'split_budget', 'glyph_budget'))
        memberships = sum(len(row['members']) for row in diagnostics if row['stage'] == 'row')
        production_motion = entry.get('member_motion')
        has_actual_features = production_motion is not None and production_motion == features[19:]
        accepted_score = (current_primary >= primary['threshold'] or
                          current_supplement >= supplement['threshold'])
        nonvertical_work = None
        if not valid_end:
            finding = 'required_completed_row_evidence_absent'
        elif production_motion is None:
            finding = ('recorded_shared_budget_blocks_potentially_accepted_completion'
                       if residual['cause'] == 'shared_distance_work_budget_exceeded'
                       else 'nonvertical_member_context_not_supplied_cause_unresolved')
            if finding == 'nonvertical_member_context_not_supplied_cause_unresolved':
                if residual['unit'] not in new_units or len(residual['initial_feature_gates']) != 1:
                    raise ValueError('New unresolved context requires its exact saved scene')
                lengths = {obj['object_id']: len(saved_new['original_geometry'][obj['geometry_key']]['points'])
                           for obj in new_units[residual['unit']]['objects']}
                nonvertical_work = nonvertical_call_work(scene, inputs[(residual['unit'], residual['page_id'])],
                    snapshot, lengths, residual['initial_feature_gates'][0])
                if residual['object_id'] not in nonvertical_work['additional_ids'] or nonvertical_work['allowed']:
                    raise ValueError('Do not infer a budget denial without the actual failed predicate')
                finding = 'combined_distance_budget_denies_nonvertical_query_potential_scores_also_reject'
                if accepted_score:
                    raise ValueError('A potentially accepted score needs a separate causal review')
        else:
            if (not has_actual_features or len(entries) > 256 or memberships > 256
                    or residual['mechanism_flags']['reserved'] is not False
                    or not entry['clipped'] or entry['removed']):
                raise ValueError('Do not attribute a score rejection without its actual inputs and guards')
            if accepted_score:
                raise ValueError('An accepted score requires additional call-path investigation')
            finding = 'both_fixed_range_model_predicates_reject_actual_features'
        rows.append({
            'unit': residual['unit'], 'page_id': residual['page_id'],
            'object_id': residual['object_id'], 'cohort': residual['cohort'],
            'runtime_predicate_finding': finding,
            'completed_row_evidence': valid_end,
            'production_member_motion_available': production_motion is not None,
            'diagnostic_motion_matches_production': has_actual_features,
            'range_primary': current_primary, 'range_supplement': current_supplement,
            'potential_score_passes_either_fixed_threshold': accepted_score,
            'original_cause': residual['cause'], 'label_basis': residual['label_basis'],
            'nonvertical_combined_work': nonvertical_work,
        })
    if len(rows) != 23:
        raise ValueError('The frozen partial-residual inventory changed')
    return {'role': 'recorded_runtime_predicates_not_relabeling_or_threshold_search',
            'range_primary_threshold': primary['threshold'],
            'range_supplement_threshold': supplement['threshold'],
            'intent_threshold_unchanged': .4872295544455185,
            'summary': dict(Counter(row['runtime_predicate_finding'] for row in rows)),
            'rows': rows, 'labels_changed': False, 'production_changed': False}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--trace', type=Path, default=BASE / 'residual-native-trace-v1')
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    checkpoint = read(BASE / 'checkpoint.json.gz')
    verify(checkpoint)
    result = audit(args.trace)
    verify(checkpoint)
    write_new(args.output, result)
    print(json.dumps(result['summary']))


if __name__ == '__main__':
    main()
