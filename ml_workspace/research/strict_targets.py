"""Derive enclosed targets from a declared strict reference, without fitting.

Whole enclosure follows the author's contract. Partial intersections, incomplete
scopes and red-only evidence remain unresolved; outside ink is not a protection
label. This artifact is separate from reviewed canonical decisions.
"""
import argparse
from collections import Counter
import gzip
import json
from pathlib import Path

import numpy as np

from ml_workspace.datasets.study import load_study
from ml_workspace.research.annotation_inventory import inventory_note
from ml_workspace.research.body_context import load_notebook, page_strokes
from ml_workspace.research.scope_assembly import assemble_note
from ml_workspace.research.scope_geometry import PolygonRegion
from ml_workspace.research.scope_review import _body_paths, _overlaps


def derive_targets(note, cache, *, research_policy):
    """Keep every source body object, including those with no purple relation."""
    if research_policy.get('roles', {}).get(note['annotation_author_id']) != 'strict_standard':
        raise ValueError('Only a declared strict-standard source can derive enclosed targets')
    assembly = assemble_note(note)
    bodies = _body_paths(note, cache)
    alphas = {page['page_id'] + ':' + stroke['object_id']: stroke.get('alpha', 255)
              for page in note['pages']
              for stroke in cache[page['body_context_key']]['strokes']}
    if len({b['body_key'] for b in bodies}) != len(bodies):
        raise ValueError('Body identities must be unique')
    scopes = []
    relations = {b['body_key']: [] for b in bodies}
    for original in assembly['scopes']:
        scope = {**original, 'scope_truth': 'strict_reference_geometry'}
        scope['usable_for_enclosure'] = False
        try:
            region = PolygonRegion(scope['points_doc'])
        except ValueError:
            scope['flags'] = sorted(set(scope['flags'] + ['invalid_scope_geometry']))
            scopes.append(scope)
            continue
        scope['usable_for_enclosure'] = (
            scope['geometry_state'] == 'closed'
            and 'ambiguous_link_component_not_joined' not in scope['flags'])
        points = np.asarray(scope['points_doc'], float)
        bounds = np.r_[points.min(axis=0), points.max(axis=0)]
        for body in bodies:
            if not _overlaps(body['bbox'], bounds):
                continue
            relation = region.relation(body['points'])
            if relation['inside_ratio'] == 0 and not relation['boundary_touched']:
                continue
            # Fraction alone can round to one when an extremely short tail lies
            # outside. Check vertices too; polygon clipping checks the segments.
            enclosed = (scope['usable_for_enclosure']
                        and relation['inside_ratio'] >= 1 - 1e-12
                        and all(region.contains(p) for p in body['points']))
            relations[body['body_key']].append({
                'scope_id': scope['scope_id'], 'source_keys': scope['source_keys'],
                **relation, 'fully_enclosed': bool(enclosed),
                'usable_for_enclosure': scope['usable_for_enclosure']})
        scopes.append(scope)
    result = []
    for body in bodies:
        links = relations[body['body_key']]
        whole = [r['scope_id'] for r in links if r['fully_enclosed']]
        eligible = not body['locked'] and body['opacity'] > 0 and alphas[body['body_key']] > 0
        classification = ('not_erasable' if not eligible else
                          'delete_whole' if whole else
                          'boundary_unresolved' if links else 'unassigned')
        result.append({
            'body_key': body['body_key'], 'object_id': body['object_id'],
            'page_id': body['page_id'], 'page_index': body['page_index'],
            'source_index': body['source_index'], 'locked': body['locked'],
            'opacity': body['opacity'], 'alpha': alphas[body['body_key']], 'classification': classification,
            'target': 'delete_whole' if classification == 'delete_whole' else None,
            'basis': 'author_strict_enclosure_contract' if classification == 'delete_whole' else None,
            'enclosing_scope_ids': whole, 'relations': links})
    return {'annotation_set_id': note['annotation_set_id'],
            'annotation_author_id': note['annotation_author_id'],
            'body_group': note['body_group'], 'scopes': scopes, 'bodies': result,
            'summary': {
                'source_purple_objects': assembly['purple_source_count'],
                'derived_scopes': len(scopes), 'body_objects': len(result),
                'usable_scopes': sum(s['usable_for_enclosure'] for s in scopes),
                'classifications': dict(Counter(b['classification'] for b in result))}}


def run(manifest, set_id, output):
    output = Path(output)
    if output.exists():
        raise FileExistsError('Strict derived targets require a new output file')
    study = load_study(manifest)
    annotation = study.manifest['annotation_sets'][set_id]
    author = annotation['annotation_author_id']
    if study.manifest.get('research_policy', {}).get('roles', {}).get(author) != 'strict_standard':
        raise ValueError('Only a declared strict-standard source can derive enclosed targets')
    source = annotation['original_annotation']
    if source['status'] == 'original_annotation_unavailable':
        raise ValueError('A verified source notebook is required for target derivation')
    notebook = load_notebook(source['path'], source.get('notebook_id'))
    if source.get('notebook_id') is not None and notebook['id'] != source['notebook_id']:
        raise ValueError('Source notebook identity conflicts with the registered annotation')
    note = inventory_note(notebook, set_id, annotation)
    cache = {}
    for page, ref in zip(notebook['pages'], note['pages']):
        colors = {o['id']: o['color'] if o.get('color') is not None else 0xff243346
                  for o in page['objects']}
        cache[ref['body_context_key']] = {'strokes': [
            {'object_id': s.object_id, 'source_index': s.source_index,
             'points': s.points.tolist(), 'locked': s.locked, 'opacity': s.opacity,
             'alpha': (colors[s.object_id] >> 24) & 255}
            for s in page_strokes(page, exclude_annotations=True)]}
    result = {'schema_version': 1, 'role': 'strict_reference_derived_enclosure',
              'source': {'annotation_set_id': set_id, 'notebook_id': notebook['id'],
                         'catalog_record_id': source.get('catalog_record_id'),
                         'catalog_payload': source.get('catalog_payload')},
              'semantics': {
                  'enclosed': 'whole body inside a usable reconstructed lasso scope, boundary included',
                  'closure': 'existing shared scope assembly closes the whole lasso with one straight segment; closed quality requires endpoint gap/bbox diagonal <=0.35, not exact endpoint equality',
                  'partial': 'unresolved, never automatically expand to whole deletion',
                  'outside': 'unassigned, not a negative/protection label',
                  'red_support': 'not required for full enclosure under the strict author contract',
                  'unfinished_scope': 'relationships recorded but no target granted',
                  'union': 'whole enclosure requires one scope; partial unions remain unresolved'},
              'canonical_modified': False, 'model_fitted': False,
              'runtime_promoted': False,
              **derive_targets(note, cache, research_policy=study.manifest['research_policy'])}
    output.parent.mkdir(parents=True, exist_ok=True)
    with gzip.open(output, 'xt', encoding='utf-8') as stream:
        json.dump(result, stream, ensure_ascii=False, allow_nan=False, separators=(',', ':'))
    return result['summary']


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--manifest', type=Path, required=True)
    parser.add_argument('--annotation-set', required=True)
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    print(json.dumps(run(args.manifest, args.annotation_set, args.output), indent=2))


if __name__ == '__main__':
    main()
