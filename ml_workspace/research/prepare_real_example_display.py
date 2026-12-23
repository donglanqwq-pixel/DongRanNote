"""Clip only display geometry; the recorded frozen inference uses raw inputs."""
import json
import math
import argparse
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
OUT = ROOT / 'ml_workspace/datasets/processed/external-continuation-20261120/actual-model-examples-v1'


def clip_segment(a, b, box):
    dx, dy = b[0] - a[0], b[1] - a[1]
    low, high = 0.0, 1.0
    for p, q in [(-dx, a[0] - box[0]), (dx, box[2] - a[0]),
                 (-dy, a[1] - box[1]), (dy, box[3] - a[1])]:
        if p == 0:
            if q < 0:
                return None
        elif p < 0:
            low = max(low, q / p)
        else:
            high = min(high, q / p)
        if low > high:
            return None
    return [[a[0] + low * dx, a[1] + low * dy],
            [a[0] + high * dx, a[1] + high * dy]]


def clipped(points, box):
    if len(points) == 1:
        p = points[0]
        return [[p, p]] if box[0] <= p[0] <= box[2] and box[1] <= p[1] <= box[3] else []
    paths, current = [], []
    for a, b in zip(points, points[1:]):
        segment = clip_segment(a, b, box)
        if segment is None:
            if current:
                paths.append(current)
                current = []
        else:
            if current and math.dist(current[-1], segment[0]) < 1e-7:
                current.append(segment[1])
            else:
                if current:
                    paths.append(current)
                current = segment
    if current:
        paths.append(current)
    return paths


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--runtime-input', type=Path, default=OUT / 'runtime-examples.json')
    parser.add_argument('--range-outcomes', type=Path)
    parser.add_argument('--output', type=Path, default=OUT / 'display-data.json')
    parser.add_argument('--fragment-output', type=Path)
    args = parser.parse_args()
    if args.fragment_output and args.fragment_output.exists():
        raise FileExistsError('Use a new fragment output path')
    data = json.loads(args.runtime_input.read_text(encoding='utf-8'))
    model = json.loads((ROOT / 'assets/models/scribble_intent_v2.json').read_text(encoding='utf-8'))
    outcomes = {}
    if args.range_outcomes:
        outcomes = {row['unit']: row for row in json.loads(
            args.range_outcomes.read_text(encoding='utf-8'))['examples']}
    examples = []
    for example in data['examples']:
        trace = example['points']
        left, right = min(p[0] for p in trace), max(p[0] for p in trace)
        top, bottom = min(p[1] for p in trace), max(p[1] for p in trace)
        w = max(120, (right - left) * 1.6, (bottom - top) * 1.6 * 640 / 300)
        h = w * 300 / 640
        cx, cy = (left + right) / 2, (top + bottom) / 2
        box = [cx - w / 2, cy - h / 2, cx + w / 2, cy + h / 2]

        def mapped(points):
            return [[round((x - box[0]) * 640 / w, 3),
                     round((y - box[1]) * 300 / h, 3)] for x, y in points]

        body = [mapped(part) for stroke in example['body'] for part in clipped(stroke, box)]
        row = {key: example[key] for key in ['id', 'group', 'title', 'page', 'label', 'score',
                'features', 'prediction', 'queried_context', 'actual_edit', 'context_object_count']}
        row['diagnostic_partial'] = bool(example.get('diagnostic_partial'))
        row.update({'trace': mapped(trace), 'body': body})
        if example['id'] in outcomes:
            result = outcomes[example['id']]
            assert example['prediction'] is True, 'Forced execution alone cannot authorize a displayed deletion'
            assert result['score'] == example['score']
            assert len(result['pages']) == 1, 'Keep separate-page geometry separate'
            assert len(result['gesture_fragments']) == 1
            assert result['gesture_fragments'][0]['points'] == trace
            stable, changed_before, changed_after = [], [], []
            for object_result in result['objects']:
                before = [mapped(part) for geometry in object_result['before']
                          for part in clipped(geometry['points'], box)]
                after = [mapped(part) for geometry in object_result['after']
                         for part in clipped(geometry['points'], box)]
                if object_result['status'] == 'unchanged':
                    stable.extend(before)
                else:
                    changed_before.extend(before)
                    changed_after.extend(after)
            row.update({'body': stable, 'affected_before': changed_before,
                        'affected_after': changed_after, 'outcome_counts': result['counts']})
        examples.append(row)
    compact = {'threshold': model['threshold'], 'trees': len(model['trees']),
               'feature_names': model['feature_names'], 'examples': examples}
    output = args.output
    output.write_text(json.dumps(compact, ensure_ascii=False, separators=(',', ':')), encoding='utf-8')
    if args.fragment_output:
        template = (ROOT / 'ml_workspace/research/templates/real_intent_examples.html').read_text(encoding='utf-8')
        assert template.count('__REAL_DATA__') == 1
        fragment = template.replace('__REAL_DATA__', output.read_text(encoding='utf-8'))
        if len(fragment.encode('utf-8')) >= 1_000_000:
            raise ValueError('Display exceeds inline size limit; select fewer local examples')
        args.fragment_output.parent.mkdir(parents=True, exist_ok=True)
        with args.fragment_output.open('x', encoding='utf-8') as stream:
            stream.write(fragment)
    print('Display bytes:', output.stat().st_size, 'examples:', len(examples))


if __name__ == '__main__':
    main()
