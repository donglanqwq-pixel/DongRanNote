"""Render privacy-safe review contact sheets from preserved source geometry."""
import argparse
import gzip
import json
from pathlib import Path

import matplotlib
matplotlib.use('Agg')
from matplotlib import pyplot as plt
import numpy as np
from PIL import Image

BACKGROUND = '#fbf8f1'
PURPLE = '#79549b'
RED = '#922f38'
BODY = '#92928c'
TARGET = '#df842d'
SHEET_LIMIT = 12
CAPTION_FONT_SIZE = 8.5
CAPTION_HEIGHT = .75
COLUMN_DATA_WIDTH = 3.5
LEGEND_HEIGHT = .38


def _load(path):
    path = Path(path)
    if path.suffix == '.gz':
        with gzip.open(path, 'rt', encoding='utf-8') as stream:
            return json.load(stream)
    return json.loads(path.read_text(encoding='utf-8'))


def _points(points):
    result = np.asarray(points, dtype=float)
    if not result.size:
        return np.empty((0, 2))
    if result.ndim != 2 or result.shape[1] != 2 or not np.isfinite(result).all():
        raise ValueError('Gallery geometry must contain finite XY pairs')
    return result


def _box(points):
    return np.r_[points.min(axis=0), points.max(axis=0)]


def _overlaps(a, b):
    return bool(np.all(a[:2] <= b[2:]) and np.all(a[2:] >= b[:2]))


def select_cases(queue, scopes):
    """Keep queue order except for descending high-consistency examples."""
    def weak(item):
        scope = scopes[(item['annotation_set_id'], item['scope_id'])]
        radius = scope.get('environment', {}).get('red_radius')
        return (item.get('inside_ratio', 0) >= .95 and
                item.get('red_coverage', 1) < .05 and radius is not None and
                item.get('red_gap') is not None and item['red_gap'] > radius)

    groups = [
        ('unresolved-scopes', [r for r in queue if r['kind'] != 'body' or r.get('consistency') is None or
                                  'partial_or_uncertain_closure' in r.get('reasons', [])]),
        ('boundary-cases', [r for r in queue if r['kind'] == 'body' and 0 < r.get('inside_ratio', 0) < .95]),
        ('enclosed-weak-red-support', [r for r in queue if r['kind'] == 'body' and weak(r)]),
        ('high-consistency-examples', sorted(
            [r for r in queue if r['kind'] == 'body' and r.get('consistency') is not None],
            key=lambda r: -r['consistency'])),
    ]
    selected = {}
    for name, candidates in groups:
        seen, cases = set(), []
        for item in candidates:
            identity = (item['annotation_set_id'], item.get('scope_id') or item['review_key'])
            if identity in seen:
                continue
            seen.add(identity)
            cases.append(item)
            if len(cases) == SHEET_LIMIT:
                break
        if cases:
            selected[name] = cases
    return selected


def build_case(item, note, scope, red_units, cache):
    """Keep source pieces separate; return document-space drawing primitives."""
    annotations = {a['source_key']: a for a in note['annotations']}
    purple, red, connectors = [], [], []
    if scope is not None:
        purple = [_points(annotations[k]['points_doc']) for k in scope['source_keys']]
        for edge in scope.get('connectors', []):
            before = _points(annotations[edge['from']]['points_doc'])
            after = _points(annotations[edge['to']]['points_doc'])
            if len(before) and len(after):
                connectors.append(np.vstack([before[-1], after[0]]))
        combined = _points(scope['points_doc'])
        if len(combined) > 1 and not np.array_equal(combined[-1], combined[0]):
            connectors.append(np.vstack([combined[-1], combined[0]]))
        red_keys = [key for link in scope.get('red_links', [])
                    for key in red_units[link['row_id']]['source_keys']]
    else:
        red_keys = red_units[item['red_row_id']]['source_keys']
    for key in dict.fromkeys(red_keys):
        red.append(_points(annotations[key]['points_doc']))
    bodies = []
    target = None
    for page in note['pages']:
        page_cache = cache[page['body_context_key']]
        for stroke in page_cache['strokes']:
            points = _points(stroke['points']) + page['doc_offset']
            if not len(points):
                continue
            key = page['page_id'] + ':' + stroke['object_id']
            bodies.append((key, points))
            if key == item.get('body_key'):
                target = points
    if item.get('body_key') is not None and target is None:
        raise ValueError('Reviewed body identity is absent from body evidence')
    focus = [p for p in (purple if scope is not None else red) if len(p)]
    if target is not None:
        focus.append(target)
    if not focus:
        raise ValueError('Review item has no source geometry to locate')
    bounds = _box(np.vstack(focus))
    center = (bounds[:2] + bounds[2:]) / 2
    extent = np.maximum(bounds[2:] - bounds[:2], 40) * 1.3
    viewport = np.r_[center - extent / 2, center + extent / 2]
    return {'purple': purple, 'red': red, 'connectors': connectors,
            'bodies': [(key, p) for key, p in bodies if _overlaps(_box(p), viewport)],
            'target': target, 'viewport': viewport}


def _draw_path(axis, points, color, width, linestyle='-'):
    if not len(points):
        return
    axis.plot(points[:, 0], points[:, 1], color=color, linewidth=width,
              linestyle=linestyle, marker='o' if len(points) == 1 else None,
              markersize=3, solid_capstyle='round')


def _caption(item, author):
    score = item.get('consistency')
    title = item['review_id'] + ' | score ' + ('n/a' if score is None else f'{score:.3f}')
    details = [author]
    for field in ('body_group', 'review_role'):
        if item.get(field) is not None:
            details.append(str(item[field]).encode('ascii', errors='replace').decode('ascii'))
    metrics = []
    for label, field in [('r', 'inside_ratio'), ('c', 'red_coverage'), ('density', 'density')]:
        if item.get(field) is not None:
            metrics.append(f'{label}={item[field]:.3f}')
    return '\n'.join([title, ' / '.join(details), ' | '.join(metrics)])


def _row_heights(cases):
    heights = []
    for start in range(0, len(cases), 4):
        ratios = [(case['viewport'][3] - case['viewport'][1]) /
                  (case['viewport'][2] - case['viewport'][0])
                  for case in cases[start:start + 4]]
        heights.append(COLUMN_DATA_WIDTH * float(np.clip(max(ratios), .28, 1.0)) + CAPTION_HEIGHT)
    return heights


def _render_sheet(items, cases, author_labels):
    """Reserve caption space separately from equal-aspect source geometry."""
    row_heights = _row_heights(cases)
    height = LEGEND_HEIGHT + sum(row_heights) + .3
    figure = plt.figure(figsize=(16, height), dpi=100, facecolor=BACKGROUND)
    grid = figure.add_gridspec(len(row_heights) + 1, 4,
                              height_ratios=[LEGEND_HEIGHT] + row_heights,
                              left=.025, right=.98, top=1 - .1 / height,
                              bottom=.2 / height, wspace=.13, hspace=0)
    legend = figure.add_subplot(grid[0, :])
    legend.set_axis_off()
    legend.text(0, .7, 'Orange reviewed body; Purple scope; Red deletion mark; Dashed derived connector',
                transform=legend.transAxes, va='center', fontsize=CAPTION_FONT_SIZE, color='#36362f')
    for index, (item, case, author) in enumerate(zip(items, cases, author_labels)):
        row, col = divmod(index, 4)
        cell = grid[row + 1, col].subgridspec(2, 1,
                    height_ratios=[CAPTION_HEIGHT, row_heights[row] - CAPTION_HEIGHT], hspace=0)
        caption = figure.add_subplot(cell[0])
        caption.set_axis_off()
        caption.text(0, .88, _caption(item, author), transform=caption.transAxes,
                     va='top', fontsize=CAPTION_FONT_SIZE, color='#36362f', linespacing=1.35)
        axis = figure.add_subplot(cell[1])
        axis.set_facecolor(BACKGROUND)
        axis.set_axis_off()
        for key, points in case['bodies']:
            _draw_path(axis, points, BODY, .55)
        for points in case['purple']:
            _draw_path(axis, points, PURPLE, 1.1)
        for points in case['connectors']:
            _draw_path(axis, points, PURPLE, .8, '--')
        for points in case['red']:
            _draw_path(axis, points, RED, 1.1)
        if case['target'] is not None:
            _draw_path(axis, case['target'], TARGET, 1.6)
        x0, y0, x1, y1 = case['viewport']
        axis.set_xlim(x0, x1)
        axis.set_ylim(y1, y0)
        axis.set_aspect('equal', adjustable='box')
        axis.set_anchor('N')
    return figure


def run(analysis, queue, inventory, body_context, body_supplement, output):
    output = Path(output)
    if output.exists() and (not output.is_dir() or any(output.iterdir())):
        raise FileExistsError('Use a new empty gallery directory')
    results, queue, inventory = _load(analysis), _load(queue), _load(inventory)
    context, extra = _load(body_context), _load(body_supplement)
    if (context['coordinates'] != 'page_local' or extra['coordinates'] != 'page_local' or
            set(context['pages']) & set(extra['pages'])):
        raise ValueError('Body coordinate frames or page identities conflict')
    cache = {**context['pages'], **extra['pages']}
    notes = {note['annotation_set_id']: note for note in inventory['sets']}
    scopes = {(result['annotation_set_id'], scope['scope_id']): scope
              for result in results for scope in result['scopes']}
    authors = {}
    for note in inventory['sets']:
        author = note.get('annotation_author_id')
        if author not in ('p1', 'p2'):
            raise ValueError('Gallery requires anonymized p1/p2 author identities')
        authors[author] = author
    sheets = select_cases(queue, scopes)
    output.mkdir(parents=True, exist_ok=True)
    manifest = {'sheets': {}}
    for name, items in sheets.items():
        cases, author_labels = [], []
        for item in items:
            note = notes[item['annotation_set_id']]
            scope = scopes.get((item['annotation_set_id'], item.get('scope_id')))
            cases.append(build_case(item, note, scope, inventory['red_units'], cache))
            author_labels.append(authors[note.get('annotation_author_id')])
        figure = _render_sheet(items, cases, author_labels)
        filename = name + '.jpg'
        figure.canvas.draw()
        image = Image.fromarray(np.asarray(figure.canvas.buffer_rgba())[:, :, :3])
        image.thumbnail((1600, 1600))
        image.save(output / filename, 'JPEG', quality=85)
        plt.close(figure)
        manifest['sheets'][filename] = [
            {'review_key': item['review_key'], 'review_order': item['review_order'],
             'review_id': item['review_id']} for item in items]
    (output / 'cases.json').write_text(json.dumps(manifest, indent=2, ensure_ascii=False,
                                                allow_nan=False) + '\n', encoding='utf-8')
    return manifest


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ('analysis', 'queue', 'inventory', 'body-context', 'body-supplement', 'output'):
        parser.add_argument('--' + name, type=Path, required=True)
    args = parser.parse_args()
    print(json.dumps(run(args.analysis, args.queue, args.inventory, args.body_context,
                         args.body_supplement, args.output), indent=2))


if __name__ == '__main__':
    main()
