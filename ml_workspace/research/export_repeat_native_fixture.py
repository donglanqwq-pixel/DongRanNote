"""Bind the verified Python feature vectors to raw paths and exact source prefixes."""
import argparse
from pathlib import Path

from ml_workspace.datasets.action_workflow import write_new
from ml_workspace.research.body_context import page_strokes
from ml_workspace.research.body_repeat_geometry import VERSION
from ml_workspace.research.motion_intent_features import read, recover_paths


def export(development, reserved, native, probabilities, output):
    data, tests, source = read(development), read(reserved), read(native)
    expected = {r['id']: r for r in read(probabilities)['rows']}
    if data['body_repeat_version'] != VERSION or tests['body_repeat_version'] != VERSION:
        raise ValueError('Repeated-body feature version changed')
    paths = recover_paths(data)
    manifest_path = Path(data['source']['manifest'])
    manifest = read(manifest_path)
    context = read(manifest_path.parent.parent/manifest['artifacts']['body_context']['path'])
    pages = context['pages']
    rows = []
    for row in data['rows']:
        binding = context['bindings'][row['source_row']]
        if row['values'][:6]+row['values'][55:] != expected[row['id']]['values']:
            raise ValueError('Saved numerical parity vector changed')
        rows.append(dict(id=row['id'], population=row['population'], points=paths[row['id']],
            page_key=binding.get('page_key'), prefix_count=binding['prefix_count'],
            resolved=binding['context_status']=='resolved', runtime_eligible=row['runtime_eligible'],
            expected_values=expected[row['id']]['values'],
            expected_probability=expected[row['id']]['expected_probability'],
            python_missing_reason=row['body_repeat_missing_reason']))
    for key, page in source['pages'].items():
        pages['reserved:'+key] = dict(strokes=[dict(object_id=s.object_id, source_index=s.source_index,
            points=s.points.tolist(), bounds=list(s.bounds), locked=s.locked, opacity=s.opacity)
            for s in page_strokes(page)])
    if [r['id'] for r in tests['rows']] != [r['id'] for r in source['rows']]:
        raise ValueError('Reserved source identity changed')
    for row, original in zip(tests['rows'], source['rows']):
        if row['values'][:6]+row['values'][55:] != expected[row['id']]['values']:
            raise ValueError('Reserved parity vector changed')
        rows.append(dict(id=row['id'], population=row['population'], points=original['points'],
            page_key='reserved:'+original['page_key'], prefix_count=None, resolved=True,
            runtime_eligible=row['runtime_eligible'], expected_values=expected[row['id']]['values'],
            expected_probability=expected[row['id']]['expected_probability'], python_missing_reason=None))
    if len({r['id'] for r in rows}) != len(rows) or {r['id'] for r in rows} != set(expected):
        raise ValueError('The full numerical observation denominator changed')
    write_new(output, dict(schema='repeat_native_parity_v1', role='numerical_parity_not_accuracy',
        points='raw page-local complete paths; no synthetic joins', pages=pages, rows=rows,
        sources=[str(p.resolve()) for p in (development,reserved,native,probabilities)]))
    print(f'Bound {len(rows)} observations and {len(pages)} body pages.',flush=True)


if __name__ == '__main__':
    parser=argparse.ArgumentParser(description=__doc__)
    for name in ('development','reserved','native','probabilities','output'):
        parser.add_argument('--'+name,type=Path,required=True)
    args=parser.parse_args()
    export(args.development,args.reserved,args.native,args.probabilities,args.output)
