"""Render recorded native residuals without inference, fitting, or relabeling."""
import argparse
from collections import Counter
from pathlib import Path

from ml_workspace.datasets.action_workflow import write_new
from ml_workspace.research.range_execution_replay import read


def build(residuals, replay, trace_input, native_trace, output):
    import matplotlib
    matplotlib.use('Agg')
    import matplotlib.pyplot as plt

    rows = read(residuals)['rows']
    current = read(replay)
    inputs = read(trace_input)
    traces = {s['unit']: s for s in read(native_trace)['scenes']}
    units = {u['id']: u for u in current['units']}
    geometry = current['original_geometry']
    precise = [r for r in rows if r['branch'] == 'geometric_ownership']
    scene_ids = list(dict.fromkeys(r['unit'] for r in precise))
    scenes = {s['unit']: s for s in inputs['scenes']}
    output.mkdir(parents=True, exist_ok=False)
    index = []

    for start in range(0, len(scene_ids), 8):
        fig, axes = plt.subplots(4, 2, figsize=(12, 15), layout='constrained')
        filename = f'precise-scenes-{start // 8 + 1}.jpg'
        for offset, ax in enumerate(axes.flat):
            if start + offset >= len(scene_ids):
                ax.set_visible(False)
                continue
            uid = scene_ids[start + offset]
            scene, unit = scenes[uid], units[uid]
            objects = {o['object_id']: o for o in unit['objects']}
            requested = [r for r in precise if r['unit'] == uid]
            # This atlas reuses old internal traces only when every complete
            # native object outcome still matches this current saved replay.
            for oid, expected in scene['expected'].items():
                if objects[oid]['candidate'] != expected:
                    raise ValueError(f'Outdated trace geometry for {uid} {oid}')
            all_points = list(scene['points'])
            for row in requested:
                all_points += geometry[objects[row['object_id']]['geometry_key']]['points']
            xs, ys = zip(*all_points)
            pad = max(7, .18 * max(max(xs)-min(xs), max(ys)-min(ys)))
            bounds = [min(xs)-pad, min(ys)-pad, max(xs)+pad, max(ys)+pad]
            for obj in objects.values():
                g = geometry[obj['geometry_key']]
                b = g['bounds']
                if b[2] < bounds[0] or b[0] > bounds[2] or b[3] < bounds[1] or b[1] > bounds[3]:
                    continue
                x, y = zip(*g['points'])
                ax.plot(x, y, color='#b9bbc3', linewidth=1, alpha=.65)
            pathx, pathy = zip(*scene['points'])
            ax.plot(pathx, pathy, color='#ce3157', linewidth=1.1, alpha=.65)
            row_index = []
            for number, row in enumerate(requested, 1):
                obj = objects[row['object_id']]
                g = geometry[obj['geometry_key']]
                x, y = zip(*g['points'])
                ax.plot(x, y, color='#ecaa47', linewidth=2, alpha=.55)
                fragments = (obj['candidate']['remaining_fragments'] if row['status'] == 'partial' else [g])
                for fragment in fragments:
                    fx, fy = zip(*fragment['points'])
                    ax.plot(fx, fy, color='#215bba', linewidth=1.7)
                b = g['bounds']
                ax.text(b[2]+.5, b[1], str(number), fontsize=9, color='#174882')
                entry = next((e for t in traces[uid]['trace'] if t['stage'] == 'diagnostic_rows_snapshot'
                              for d in t['rows'] if d['stage'] == 'before_rows'
                              for e in d['entries'] if e['id'] == row['object_id']), None)
                row_index.append(dict(number=number, **row, entry=entry))
            counts = Counter(r['status'] for r in requested)
            ax.set_title(f"Scene {start+offset+1} | partial {counts['partial']} / untouched {counts['unchanged']}", fontsize=11)
            ax.set_xlim(bounds[0], bounds[2])
            ax.set_ylim(bounds[3], bounds[1])
            ax.set_aspect('equal', adjustable='box')
            ax.set_facecolor('#fffefb')
            ax.tick_params(labelsize=7)
            index.append(dict(scene=start+offset+1, image=filename, panel=offset+1,
                              unit=uid, bounds=bounds, rows=row_index))
        fig.suptitle('Native recorded geometry | gray: source, red: gesture, orange: target, blue: residual', fontsize=11)
        fig.savefig(output/filename, dpi=120, format='jpg', pil_kwargs={'quality': 86})
        plt.close(fig)
    result = dict(role='read_only_seen_regression_geometry_audit', precise_pairs=len(precise),
                  scenes=len(scene_ids), source_replay=str(replay), source_trace=str(native_trace),
                  complete_saved_outcomes_equal=True, inference_run=False, training_run=False,
                  rows=index)
    write_new(output/'index.json', result)
    print(f"Rendered {len(scene_ids)} scenes / {len(precise)} residual pairs")


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ('residuals', 'replay', 'trace-input', 'native-trace', 'output'):
        parser.add_argument('--'+name, type=Path, required=True)
    args = parser.parse_args()
    build(args.residuals, args.replay, args.trace_input, args.native_trace, args.output)
