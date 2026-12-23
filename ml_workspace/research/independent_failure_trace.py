"""Trace frozen held-out failures on an output-equivalent isolated source copy."""
import argparse
from collections import defaultdict
from pathlib import Path
import re

from ml_workspace.datasets.action_workflow import load_ready, write_new
from ml_workspace.research.frozen_residual_trace import TEST
from ml_workspace.research.normalize_actions import read
from ml_workspace.research.trace_selection_generator import generate, replace_once


def prepare(dataset_path, execution_path, metrics_path, output):
    data, replay, metrics = load_ready(dataset_path), read(execution_path), read(metrics_path)
    output = Path(output)
    if output.exists():
        raise FileExistsError('Use a fresh failure trace directory')
    source_root = Path(__file__).resolve().parents[2] / 'lib/core'
    units = {u['id']: u for u in data['units']}
    results = {u['id']: u for u in replay['units']}
    if set(units) != set(results) or len(results) != len(replay['units']):
        raise ValueError('Failure trace requires the complete source replay')
    failures = defaultdict(set)
    outcomes = {(u['id'], o['page_id'], o['object_id']): o['candidate']['status']
                for u in replay['units'] for o in u['objects']}
    for row in metrics['objects']:
        status = outcomes[row['unit'], row['page_id'], row['object_id']]
        if row['training_label'] == 'delete_whole' and status != 'full':
            failures[row['unit']].add('remaining_whole_target')
        if row['training_label'] is None and status != 'unchanged':
            failures[row['unit']].add('changed_unresolved_boundary')
        if row['training_label'] == 'protect' and status != 'unchanged':
            failures[row['unit']].add('changed_protected_reference')
    for uid, result in results.items():
        if result['candidate_aborts']:
            failures[uid].add('executor_aborted')
    pages, scenes = {}, []
    for uid in sorted(failures):
        unit, result = units[uid], results[uid]
        if len(unit['fragments']) != 1 or unit['joins']:
            raise ValueError('Failure trace needs an observed single fragment')
        fragment = unit['fragments'][0]
        pid = fragment['page_id']
        pages[pid] = data['pages'][pid]
        scenes.append(dict(unit=uid, page_key=pid, page_id=pid,
            population='marked', failure_flags=sorted(failures[uid]),
            points=fragment['points'], expected_aborted=bool(result['candidate_aborts']),
            expected_changed=result['actual_edit'],
            expected={o['object_id']: o['candidate'] for o in result['objects']}))
    for row in replay['normal_triggered']:
        if not row['actual_edit']:
            continue
        pid, index = row['page_id'], row['prefix']
        page = data['pages'][pid]
        obj = page['objects'][index]
        if obj['id'] != row['object_id']:
            raise ValueError('Normal prefix source identity changed')
        from ml_workspace.research.body_context import object_points_page
        key = pid + ':prefix:' + str(index)
        pages[key] = dict(page, objects=page['objects'][:index])
        scenes.append(dict(unit=row['object_id'], page_key=key, page_id=pid,
            population='normal', failure_flags=['normal_writing_actual_edit'],
            points=object_points_page(obj).tolist(), expected_aborted=row['aborted'],
            expected_changed=True, expected=None))
    output.mkdir(parents=True)
    write_new(output / 'input.json.gz', dict(pages=pages, scenes=scenes))
    generate(source_root, output / 'instrumented')
    target = output / 'instrumented/traced_eraser.dart'
    instrumented = target.read_text(encoding='utf-8')
    original = (source_root / 'scribble_eraser.dart').read_text(encoding='utf-8')
    pattern = re.compile(r'return aborted\(([^)]+)\);')
    sites = [dict(line=original.count('\n', 0, m.start()) + 1,
                  context=original[max(0, original.rfind('\n', 0, m.start()-1)):m.end()].strip())
             for m in pattern.finditer(original)]
    if len(sites) != len(list(pattern.finditer(instrumented))):
        raise ValueError('Abort call sites changed in the instrumentation')
    iterator = iter(sites)
    instrumented = pattern.sub(lambda m:
        f"return researchAbortAt({next(iterator)['line']}, aborted({m.group(1)}));", instrumented)
    instrumented += '''
InkEraseResult researchAbortAt(int sourceLine, InkEraseResult result) {
  researchSelectionTrace.add({'stage':'executor_abort', 'source_line':sourceLine,
    'candidate_count':result.candidateCount});
  return result;
}
'''
    snapshot = """  researchSelectionTrace.add({'stage':'diagnostic_rows_snapshot',
    'rows':diagnosticRows,'reserved':reserved.toList(),
    'recall_anchors':recallAnchors.toList(),'ownership_work':ownershipBudget.used,
    'continuous':continuous,'row_completed':rowCompleted});
"""
    instrumented = replace_once(instrumented, '  final output = <NoteObject>[];',
                                snapshot + '  final output = <NoteObject>[];')
    instrumented = replace_once(instrumented,
        '  if (removed.isEmpty && clipped.isEmpty) return unchanged(entries.length);',
        '  if (removed.isEmpty && clipped.isEmpty) {\n' + snapshot +
        '    return unchanged(entries.length);\n  }')
    target.write_text(instrumented, encoding='utf-8')
    test = replace_once(TEST, "   expect(current.aborted,scene['expected_aborted']);",
        "   expect(current.aborted,scene['expected_aborted']);\n"
        "   expect(current.changed,scene['expected_changed']);")
    test = replace_once(test, "    expect(actual,scene['expected'][object.id],reason:'saved complete geometry ${scene['unit']} ${object.id}');",
        "    if(scene['expected']!=null) expect(actual,scene['expected'][object.id],reason:'saved complete geometry ${scene['unit']} ${object.id}');")
    test = replace_once(test, "'complete_saved_equal':true", "'complete_saved_equal':scene['expected']!=null")
    (output / 'residual_trace_test.dart').write_text(test, encoding='utf-8')
    write_new(output / 'trace-plan.json', dict(scenes=len(scenes),
        marked_scenes=sum(s['population'] == 'marked' for s in scenes),
        normal_scenes=sum(s['population'] == 'normal' for s in scenes),
        abort_sites=sites, source_modified=False, paired_equivalence_required=True))
    return len(scenes)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ['dataset', 'execution', 'metrics', 'output']:
        parser.add_argument('--' + name, type=Path, required=True)
    args = parser.parse_args()
    print('Prepared scenes:', prepare(args.dataset, args.execution, args.metrics, args.output))


if __name__ == '__main__':
    main()
