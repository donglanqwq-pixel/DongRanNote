"""Freeze the current inference contract and preflight an unseen approved corpus.

No training, threshold search, dataset relabeling or application build is run.
"""
import argparse
import json
from pathlib import Path
import re

from ml_workspace.datasets.action_workflow import load_ready, write_new
from ml_workspace.research.range_execution_replay import read

ROOT = Path(__file__).resolve().parents[2]
PRIVATE = ROOT / 'ml_workspace/datasets/processed/external-continuation-20261120'
ASSET = Path('assets/models/scribble_intent_v2.json')


def source_contract(root, entry_points=None):
    """Save exact reachable core source, including part files, without hashes."""
    pending = list(entry_points) if entry_points is not None else [
        Path('lib/core/scribble.dart'), Path('lib/core/scribble_eraser.dart')]
    sources = {}
    while pending:
        relative = pending.pop()
        name = relative.as_posix()
        if name in sources:
            continue
        path = (root / relative).resolve()
        path.relative_to((root / 'lib').resolve())
        text = path.read_text(encoding='utf-8')
        sources[name] = text
        for imported in re.findall(r"(?:import|export|part)\s+['\"]([^'\"]+\.dart)['\"]", text):
            if imported.startswith('dart:'):
                continue
            if imported.startswith('package:lightweight_notes/'):
                target = root / 'lib' / imported.split('/', 1)[1]
            elif imported.startswith('package:'):
                continue
            else:
                target = path.parent / imported
            pending.append(target.resolve().relative_to(root.resolve()))
    return sources


def freeze(root=ROOT):
    model = read(root / ASSET)
    if model.get('recognizer') != 'unified_intent_v1':
        raise ValueError('Expected the approved single final intent model')
    receipt = read(root / PRIVATE.relative_to(ROOT) / 'six-book-effect-forest-v1/integration-receipt-v2.json')
    normal_path = root / 'ml_workspace/datasets/processed/erase-intent-v3/action-normalization-20261118/normal-writing-input.json.gz'
    normal = read(normal_path)
    object_ids = sorted({obj['id'] for page in normal.values() for obj in page['objects']})
    return {
        'schema': 'dongran.frozen-acceptance.v1',
        'model_asset': ASSET.as_posix(), 'model': model,
        'source_contract': source_contract(root),
        'seen_groups': receipt['training_groups'],
        'seen_body_object_ids': object_ids,
        'diagnostic_only_participant': 'p2',
        'policy': {
            'training': False, 'threshold_search': False,
            'incoming_requires_cleaning_and_adjustment': True,
            'independence_requires_review_before_predictions': True,
            'missing_actions_remain_in_inventory': True,
            'intent_range_and_device_results_reported_separately': True,
        },
    }


def verify(checkpoint, root=ROOT):
    if checkpoint.get('schema') != 'dongran.frozen-acceptance.v1':
        raise ValueError('Unknown frozen acceptance checkpoint')
    if read(root / ASSET) != checkpoint['model']:
        raise ValueError('Model or thresholds changed after freeze')
    if source_contract(root) != checkpoint['source_contract']:
        raise ValueError('Inference or executor source changed after freeze')
    return {'model_unchanged': True, 'core_source_unchanged': True}


def verify_classifier(checkpoint, root=ROOT, *, approved_geometry_source=None,
                      approved_partition_source=None, approved_preview_source=None):
    """Keep fixed scoring contracts, with an explicit pinned geometry exception.

    Optional sources must come from the authorized, numerically validated
    candidate snapshot. The geometry part needs its own exact pin; approving
    the library alone does not authorize changing its part. A previously
    validated live-preview dependency also needs its own exact source pin.
    Omitting all pins retains the original exact-source gate.
    """
    if checkpoint.get('schema') != 'dongran.frozen-acceptance.v1':
        raise ValueError('Unknown frozen acceptance checkpoint')
    if read(root / ASSET) != checkpoint['model']:
        raise ValueError('Model or thresholds changed after freeze')
    inference = source_contract(root, [Path('lib/core/scribble.dart')])
    geometry = 'lib/core/scribble_range/member_geometry.dart'
    partition = 'lib/core/scribble_range/content_partition.dart'
    preview = 'lib/core/ink_smoothing.dart'
    inference_changes = sorted(name for name, text in inference.items()
                               if checkpoint['source_contract'].get(name) != text)
    if approved_geometry_source is not None and inference.get(geometry) != approved_geometry_source:
        raise ValueError('Approved geometry source changed after numerical validation')
    allowed = {geometry} if approved_geometry_source is not None else set()
    if approved_partition_source is not None:
        if approved_geometry_source is None:
            raise ValueError('Approved geometry part requires its library source pin')
        if inference.get(partition) != approved_partition_source:
            raise ValueError('Approved geometry part changed after numerical validation')
        allowed.add(partition)
    if approved_preview_source is not None:
        if inference.get(preview) != approved_preview_source:
            raise ValueError('Approved live-preview source changed after validation')
        allowed.add(preview)
    if set(inference_changes) - allowed:
        raise ValueError('Classifier inference changed after freeze')
    current = source_contract(root)
    for name in ('range_model.g.dart', 'range_supplement_model.g.dart', 'range_predictor.dart'):
        path = 'lib/core/scribble_range/' + name
        if path in checkpoint['source_contract'] and current.get(path) != checkpoint['source_contract'][path]:
            raise ValueError('Range scoring contract changed after freeze')
    changed = sorted(name for name in set(current) | set(checkpoint['source_contract'])
                     if current.get(name) != checkpoint['source_contract'].get(name))
    result = dict(model_unchanged=True, classifier_source_unchanged=not inference_changes,
                  executor_source_changes=changed)
    if approved_geometry_source is not None:
        result.update(approved_geometry_source_matches=True,
                      classifier_source_except_approved_geometry_unchanged=approved_preview_source is None,
                      inference_source_changes=inference_changes)
    if approved_partition_source is not None:
        result['approved_partition_source_matches'] = True
    if approved_preview_source is not None:
        result['approved_preview_source_matches'] = True
    if allowed:
        result['classifier_source_except_approved_sources_unchanged'] = True
    return result


def preflight(checkpoint, dataset, lineage=None):
    """Identity checks reject known reuse; unknown lineage never becomes unseen."""
    groups = sorted({unit['group'] for unit in dataset['units']})
    if not groups:
        raise ValueError('Empty corpus cannot pass independent acceptance')
    overlap = sorted(set(groups) & set(checkpoint['seen_groups']))
    incoming_ids = {obj['id'] for page in dataset['pages'].values() for obj in page['objects']}
    object_overlap = sorted(incoming_ids & set(checkpoint['seen_body_object_ids']))
    missing = [unit['id'] for unit in dataset['units'] if len(unit['fragments']) != 1
               or any(join['state'] == 'unobserved_gap' for join in unit['joins'])]
    reasons = []
    if overlap:
        reasons.append('previously_seen_source_group')
    if object_overlap:
        reasons.append('previously_seen_body_objects')
    participant = lineage.get('participant_id') if isinstance(lineage, dict) else None
    reviewed_groups = lineage.get('groups') if isinstance(lineage, dict) else None
    evidence = lineage.get('evidence') if isinstance(lineage, dict) else None
    approved_lineage = bool(isinstance(lineage, dict)
        and lineage.get('status') == 'approved_independent'
        and lineage.get('reviewed_before_predictions') is True
        and isinstance(reviewed_groups, list)
        and all(isinstance(group, str) for group in reviewed_groups)
        and len(reviewed_groups) == len(set(reviewed_groups))
        and set(reviewed_groups) == set(groups)
        and isinstance(participant, str) and participant.strip() == participant
        and participant.casefold() not in ('', 'p2')
        and isinstance(evidence, str) and evidence.strip())
    if not approved_lineage:
        reasons.append('independent_lineage_review_required')
    return {
        'schema': 'dongran.frozen-acceptance-preflight.v1',
        'independent_evaluation_ready': not reasons,
        'reasons': reasons, 'groups': groups, 'actions_total': len(dataset['units']),
        'known_source_overlap': overlap, 'known_body_overlap_count': len(object_overlap),
        'incomplete_observation_actions': missing,
        'lineage_review': lineage,
        'predictions_run': False, 'training_run': False,
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest='command', required=True)
    command = commands.add_parser('freeze')
    command.add_argument('--output', type=Path, required=True)
    command = commands.add_parser('verify')
    command.add_argument('--checkpoint', type=Path, required=True)
    command = commands.add_parser('preflight')
    command.add_argument('--checkpoint', type=Path, required=True)
    command.add_argument('--dataset', type=Path, required=True)
    command.add_argument('--lineage-review', type=Path)
    command.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    if args.command == 'freeze':
        result = freeze()
        write_new(args.output, result)
        print(json.dumps({'checkpoint': str(args.output), 'source_files': len(result['source_contract']),
                          'trees': len(result['model']['trees']), 'threshold': result['model']['threshold']}))
        return
    checkpoint = read(args.checkpoint)
    verified = verify(checkpoint)
    if args.command == 'verify':
        print(json.dumps(verified))
        return
    dataset = load_ready(args.dataset)
    result = preflight(checkpoint, dataset, read(args.lineage_review) if args.lineage_review else None)
    result.update(verified)
    result['dataset'] = str(args.dataset.resolve())
    result['checkpoint'] = str(args.checkpoint.resolve())
    write_new(args.output, result)
    print(json.dumps({key: value for key, value in result.items() if key != 'lineage_review'}))
    if not result['independent_evaluation_ready']:
        raise SystemExit(2)


if __name__ == '__main__':
    main()
