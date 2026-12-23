"""Inventory a held-out annotated book before inspecting model predictions."""
from __future__ import annotations

import argparse
from collections import Counter
from copy import deepcopy
import json
from pathlib import Path

import numpy as np

from ml_workspace.research.annotation_inventory import annotation_kind, inventory_note
from ml_workspace.research.body_context import load_notebook
from ml_workspace.research.reserved_range_audit import write_new
from ml_workspace.research.scope_assembly import assemble_note


def build_fixture(manifest):
    """Rebuild a reviewed held-out book through the shared action normalizer."""
    from ml_workspace.datasets.study import _private_file
    from ml_workspace.research.normalize_actions import normalize, read

    manifest = Path(manifest).resolve()
    root = manifest.parent.parent
    index = read(manifest)
    recipe = read(_private_file(root, index['artifacts']['independent_book_recipe']['path']))
    if recipe.get('schema') != 'dongran.independent-book-recipe.v1':
        raise ValueError('Unknown independent book recipe')
    data = prepare(_private_file(root, recipe['body_source']),
                   _private_file(root, recipe['annotation_source']),
                   recipe['group'], recipe['participant_id'])
    if data != read(_private_file(root, recipe['intake'])):
        raise ValueError('Independent source inventory changed after review')
    decisions = read(_private_file(root, recipe['associations']))
    if decisions.get('status') != 'approved' or decisions.get('predictions_run') is not False:
        raise ValueError('Pre-prediction source association review is required')
    if decisions.get('purple_links') != data['purple_assembly']['accepted_links']:
        raise ValueError('Reviewed purple scope assembly changed')
    note = load_notebook(data['annotation_source'])
    pages = {p['id']: dict(group=data['group'], page_index=pi, width=p['width'],
        height=p['height'], objects=[deepcopy(o) for o in p['objects']
            if annotation_kind(o['color']) == 'body'], truths={})
        for pi, p in enumerate(note['pages'])}
    scopes = []
    for scope in data['purple_assembly']['scopes']:
        for pi in scope['page_indexes']:
            page = data['inventory']['pages'][pi]
            offset = np.asarray(page['doc_offset'])
            scopes.append(dict(page_id=page['page_id'], id=scope['scope_id'],
                sources=[key.rsplit(':', 1)[-1] for key in scope['source_keys']],
                source_keys=scope['source_keys'],
                points=(np.asarray(scope['points_doc'])-offset).tolist(),
                source_geometry_state=scope['geometry_state'],
                connectors=deepcopy(scope['connectors']),
                physical_input_count_confirmed=scope['physical_input_count_confirmed']))
    reds = [a for a in data['inventory']['annotations'] if a['kind'] == 'red']
    rows = decisions['rows']
    assignments = {r['red_key']: r for r in rows}
    if len(assignments) != len(rows) or set(assignments) != {a['source_key'] for a in reds}:
        raise ValueError('Association review must cover every red source exactly once')
    units, sources = [], {}
    scope_keys = {(s['page_id'], s['id']) for s in scopes}
    for a in reds:
        key, pid = a['source_key'], a['page_id']
        sid = assignments[key]['scope_id']
        if (pid, sid) not in scope_keys or not assignments[key].get('evidence'):
            raise ValueError('Source association needs a matching scope and review evidence')
        raw = a['raw_object']
        samples = deepcopy(raw['points'])
        units.append(dict(id=key, group=data['group'], source_rows=[key],
            fragments=[dict(page_id=pid, target=True)],
            associations=[dict(page_id=pid, scope_id=sid, explicit=True)]))
        sources[key] = [dict(source_row=key, source_object=raw['id'], page_id=pid,
            source_index=a['source_index'], samples6=samples, points=deepcopy(a['points_page']))]
    fixture = dict(schema=1, pages=pages, scopes=scopes, units=units,
        source=dict(manifest=str(manifest), intake=recipe['intake'],
            participant_id=data['participant_id'],
            range_truth='complete enclosure / disjoint exterior derived; boundaries unresolved'))
    return normalize(fixture, dict(same_scope_is_one_action=True, assignments={}, exclude={}), sources)


def match_body(original, annotated):
    """Allow identity remapping and exact ordered point compaction, not edits."""
    if len(original['pages']) != len(annotated['pages']):
        raise ValueError('Original and annotation page counts differ')
    ignored = {'id', 'groupId', 'points', 'inkCompacted'}
    mappings = []
    for pi, (before, after) in enumerate(zip(original['pages'], annotated['pages'])):
        if any(before[k] != after[k] for k in ('width', 'height')):
            raise ValueError('Page geometry changed')
        body = [o for o in after['objects'] if annotation_kind(o['color']) == 'body']
        if len(before['objects']) != len(body):
            raise ValueError('Original body membership changed')
        for old, new in zip(before['objects'], body):
            if ({k: v for k, v in old.items() if k not in ignored}
                    != {k: v for k, v in new.items() if k not in ignored}):
                raise ValueError('Body style or transform changed')
            points = iter(old['points'])
            if not new['points'] or not all(any(p == q for q in points) for p in new['points']):
                raise ValueError('Body samples are not an exact ordered original subsequence')
            if old['points'][0] != new['points'][0] or old['points'][-1] != new['points'][-1]:
                raise ValueError('Body stroke endpoints changed')
            mappings.append(dict(page_index=pi, original_object_id=old['id'],
                annotation_object_id=new['id'], original_samples=len(old['points']),
                annotation_samples=len(new['points'])))
    return mappings


def prepare(body, annotation, group, participant):
    original, note = load_notebook(body), load_notebook(annotation)
    mapping = match_body(original, note)
    counts = Counter(annotation_kind(o['color']) for p in note['pages'] for o in p['objects'])
    inventory = inventory_note(note, f'independent:{group}', dict(
        annotation_author_id=participant, body_group=group,
        red_objects=counts['red'], purple_objects=counts['purple']))
    purple = assemble_note(inventory)
    red = assemble_note(dict(inventory, annotations=[
        dict(a, kind='purple') for a in inventory['annotations'] if a['kind'] == 'red']))
    return dict(schema='dongran.independent-book-intake.v1', group=group,
        participant_id=participant, body_source=str(body.resolve()),
        annotation_source=str(annotation.resolve()), body_mapping=mapping,
        inventory=inventory, purple_assembly=purple, red_link_diagnostics=red,
        counts=dict(counts), pages=len(note['pages']),
        nonempty_pages=sum(bool(p['objects']) for p in note['pages']),
        model_predictions_run=False, training_run=False,
        cleaning_status='pending_visual_review',
        source_membership_status='exact_original_body_with_id_remap_and_point_subsequence')


def gallery(data, directory):
    import matplotlib
    matplotlib.use('Agg')
    import matplotlib.pyplot as plt
    from matplotlib.collections import LineCollection
    from ml_workspace.research.body_context import object_points_page

    directory.mkdir(parents=True, exist_ok=True)
    note = load_notebook(data['annotation_source'])
    colors = {'body': '#243346', 'red': '#c2274c', 'purple': '#7c2fa8'}
    images = []
    annotations = data['inventory']['annotations']
    for pi, page in enumerate(note['pages']):
        if not page['objects']:
            continue
        fig, ax = plt.subplots(figsize=(8, 11.3), dpi=120)
        for kind in colors:
            paths = [object_points_page(o) for o in page['objects']
                     if annotation_kind(o['color']) == kind]
            ax.add_collection(LineCollection(paths, colors=colors[kind], linewidths=.7))
        for a in annotations:
            if a['page_index'] != pi or a['kind'] != 'purple':
                continue
            p = np.asarray(a['points_page'])
            ordinal = sum(b['page_index'] == pi and b['kind'] == 'purple'
                          and b['source_index'] <= a['source_index'] for b in annotations)
            ax.text(p[:, 0].max(), p[:, 1].min(), str(ordinal), fontsize=7,
                    color=colors['purple'], bbox=dict(facecolor='white', edgecolor='none', alpha=.8))
        ax.set(xlim=(0, page['width']), ylim=(page['height'], 0), aspect='equal')
        ax.axis('off')
        fig.tight_layout(pad=.2)
        name = f'page-{pi+1}.jpg'
        fig.savefig(directory/name, facecolor='#fffdf8')
        plt.close(fig)
        images.append(name)
    for pi, page in enumerate(note['pages']):
        circles = [a for a in annotations if a['page_index'] == pi and a['kind'] == 'purple']
        for start in range(0, len(circles), 20):
            fig, axes = plt.subplots(5, 4, figsize=(15, 15), dpi=110)
            for ax, a in zip(axes.flat, circles[start:start+20]):
                p = np.asarray(a['points_page'])
                lo, hi = p.min(axis=0)-12, p.max(axis=0)+12
                for kind in colors:
                    paths = []
                    for o in page['objects']:
                        if annotation_kind(o['color']) != kind:
                            continue
                        points = object_points_page(o)
                        if np.all(points.max(axis=0) >= lo) and np.all(points.min(axis=0) <= hi):
                            paths.append(points)
                    ax.add_collection(LineCollection(paths, colors=colors[kind], linewidths=.7))
                ordinal = circles.index(a)+1
                ax.set_title(f'P{pi+1} / scope {ordinal}', fontsize=10)
                ax.set(xlim=(lo[0], hi[0]), ylim=(hi[1], lo[1]), aspect='equal')
                ax.axis('off')
            for ax in list(axes.flat)[len(circles[start:start+20]):]:
                ax.axis('off')
            fig.tight_layout(pad=.6)
            name = f'page-{pi+1}-scopes-{start+1}.jpg'
            fig.savefig(directory/name, facecolor='#fffdf8')
            plt.close(fig)
            images.append(name)
    write_new(directory/'index.json', dict(images=images, predictions_included=False))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--body', type=Path, required=True)
    parser.add_argument('--annotation', type=Path, required=True)
    parser.add_argument('--group', required=True)
    parser.add_argument('--participant', required=True)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--gallery', type=Path)
    args = parser.parse_args()
    if args.output.exists():
        raise FileExistsError(args.output)
    data = prepare(args.body, args.annotation, args.group, args.participant)
    args.output.parent.mkdir(parents=True, exist_ok=True)
    write_new(args.output, data)
    if args.gallery:
        gallery(data, args.gallery)
    print(json.dumps(dict(counts=data['counts'], pages=data['pages'],
        purple_scopes=data['purple_assembly']['scope_count'],
        purple_links=len(data['purple_assembly']['candidate_links']),
        red_link_candidates=len(data['red_link_diagnostics']['candidate_links']),
        body_objects_mapped=len(data['body_mapping'])), ensure_ascii=False))


if __name__ == '__main__':
    main()
