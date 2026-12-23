"""Add source paper dimensions to native numerical fixtures, without refitting."""
import argparse
from pathlib import Path

from ml_workspace.datasets.action_workflow import write_new
from ml_workspace.research.body_context import load_notebook
from ml_workspace.research.motion_intent_features import read


def export(fixture, manifest, output):
    data = read(fixture)
    study = read(manifest)
    root = manifest.parent.parent
    feature_source = read(Path(data['sources'][0]))
    originals = read(Path(feature_source['source']['normal']))
    reserved = read(Path(data['sources'][2]))
    annotated = {}
    for key in ('managed_p1_b2_canonical_r3', 'managed_p1_b3_annotation'):
        note = load_notebook(root / study['artifacts'][key]['path'])
        for page in note['pages']:
            annotated[page['id']] = page
    dimensions = {}
    for key, page in data['pages'].items():
        if key.startswith('reserved:'):
            source = reserved['pages'][key.removeprefix('reserved:')]
            provenance = 'reserved_original_page'
        elif page.get('page_id') in annotated:
            source = annotated[page['page_id']]
            provenance = 'managed_annotation_page_id'
        elif key.startswith('original:') or key.startswith('verified-missing-original:'):
            group, index = key.split(':')[-2:]
            source = originals[f'original:{group}:{index}']
            provenance = 'verified_body_source_page'
        else:
            continue  # Nonstandard p2 is numerical-only in this adapter probe.
        page.update(width=source['width'], height=source['height'])
        dimensions[key] = provenance
    data['paper_dimension_sources'] = dimensions
    for row in data['rows']:
        if row['runtime_eligible'] and row['population'] != 'diagnostic_p2':
            if row['page_key'] not in dimensions:
                raise ValueError('Missing strict source paper dimensions: ' + row['id'])
    write_new(output, data)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ('fixture', 'manifest', 'output'):
        parser.add_argument('--' + name, type=Path, required=True)
    args = parser.parse_args()
    export(args.fixture, args.manifest, args.output)
