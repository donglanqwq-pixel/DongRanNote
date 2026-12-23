"""Measure the notch hypothesis against a fixed production replay scene."""
import argparse
import gzip
import json
from pathlib import Path

from ml_workspace.research.local_pass_envelopes import LocalPassEnvelopes


def read(path):
    with (gzip.open if str(path).endswith('.gz') else open)(path, 'rt', encoding='utf-8') as stream:
        return json.load(stream)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--root', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    if args.output.exists():
        raise FileExistsError('Use a fresh output path')
    fixture = read(args.root/'reserved-range-audit-v1/fixture.json.gz')
    replay = read(args.root/'distance-contact-first-v1/new-replay.json.gz')
    protection = read(args.root/'ownership-trace-v4/remaining-protection.json')
    labels = {(row['unit'], row['object_id']): row for row in
              read(args.root/'ownership-candidate-v1/new-scope-metrics.json.gz')['objects']}
    cases = [row for row in protection['rows'] if row['first_stage']=='large_initial_blocks']
    scene_ids = sorted({row['unit'] for row in cases})
    output = []
    for unit_id in scene_ids:
        unit = next(unit for unit in fixture['units'] if unit['id']==unit_id)
        if len(unit['fragments']) != 1:
            raise ValueError('Only continuous single-page observations are supported')
        rows = [row for row in cases if row['unit']==unit_id]
        scales = {vote['scale'] for row in rows for vote in row['block_votes']}
        if len(scales) != 1:
            raise ValueError('No unique recorded local block scale')
        scale = scales.pop()
        model = LocalPassEnvelopes(unit['fragments'][0]['points'], scale)
        actual = next(row for row in replay['units'] if row['id']==unit_id)
        protected = {row['object_id'] for row in rows}
        for obj in actual['objects']:
            geometry = replay['original_geometry'][obj['geometry_key']]
            reference = labels.get((unit_id, obj['object_id']))
            output.append(dict(unit=unit_id, object_id=obj['object_id'],
                conditional_reference=reference['training_label'] if reference else None,
                review_status=reference['review_status'] if reference else 'unresolved',
                current_result=obj['candidate'],
                initial_block_exterior=obj['object_id'] in protected,
                glyph_scale=scale, **model.measure(geometry['points'])))
    args.output.write_text(json.dumps(dict(schema_version=1,
        role='conditional_notch_descriptor_not_fitted_or_runtime_gate',
        scale_source='recorded_local_block_vote_not_global_large_sweep_gate',
        source_scope_receipt='distance-contact-first-v1/integration-receipt.json',
        scenes=len(scene_ids), rows=output),indent=2,ensure_ascii=False)+'\n',encoding='utf-8')
    print(json.dumps({'scenes':len(scene_ids),'body_objects':len(output),
        'initial_block_exterior':[{k:r[k] for k in ('object_id','local_interior_arc_ratio',
            'global_arc_ratio','local_center','global_center','qualified_passes','adjacent_envelopes')}
            for r in output if r['initial_block_exterior']]}))


if __name__ == '__main__': main()
