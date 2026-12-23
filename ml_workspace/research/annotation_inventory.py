"""Preserve source annotation geometry for weak-scope review, without labels."""
import argparse
from collections import Counter
import gzip
import json
from pathlib import Path

from ml_workspace.datasets.study import load_study
from ml_workspace.research.body_context import load_notebook, object_points_page, page_strokes, _default


def annotation_kind(color):
    r,g,b = (color>>16)&255,(color>>8)&255,color&255
    if r>g*1.3 and r>b*1.3:
        return 'red'
    if b>g*1.15 and r>g*1.1:
        return 'purple'
    return 'body'


def needs_raw_inventory(annotation):
    return annotation.get('scope_label_status') in {
        'weak_pending_review', 'trusted_standard_pending_target_derivation',
        'trusted_standard_derived_enclosure'}


def inventory_note(note,set_id,annotation):
    pages = note['pages']
    max_width = max(p['width'] for p in pages)
    top = 0.0
    result = {'annotation_set_id':set_id,'notebook_id':note['id'],
              'annotation_author_id':annotation['annotation_author_id'],'body_group':annotation['body_group'],
              'scope_truth':annotation.get('scope_label_status','weak_pending_review'),
              'pages':[],'annotations':[]}
    for pi,page in enumerate(pages):
        offset = [(max_width-page['width'])/2,top]
        result['pages'].append({'page_index':pi,'page_id':page['id'],'width':page['width'],'height':page['height'],
                                'doc_offset':offset,'body_context_key':f'annotation:{note["id"]}:{page["id"]}'})
        for index,obj in enumerate(page['objects']):
            if _default(obj,'type','ink')!='ink':
                continue
            kind = annotation_kind(_default(obj,'color',0xff243346))
            if kind=='body':
                continue
            points = object_points_page(obj)
            result['annotations'].append({'source_key':f'{set_id}:{page["id"]}:{obj["id"]}',
                                          'page_id':page['id'],'page_index':pi,'source_index':index,'kind':kind,
                                          'raw_object':obj,'points_page':points.tolist(),
                                          'points_doc':(points+offset).tolist()})
        top += page['height']+24
    result['counts'] = dict(Counter(a['kind'] for a in result['annotations']))
    for kind in ['red','purple']:
        if result['counts'].get(kind,0)!=annotation[kind+'_objects']:
            raise ValueError('Current source annotations differ from the registered set')
    return result


def run(manifest,output):
    manifest,output = Path(manifest),Path(output)
    if output.exists():
        raise FileExistsError('Annotation geometry inventory cannot be overwritten')
    study = load_study(manifest)
    root = manifest.resolve().parent.parent
    provenance = json.loads((root/study.manifest['artifacts']['additional_provenance']['path']).read_text(encoding='utf-8'))
    sets = []
    units = {}
    for set_id,annotation in study.manifest['annotation_sets'].items():
        if not needs_raw_inventory(annotation):
            continue
        source = annotation['original_annotation']
        note = load_notebook(source['path'],source['notebook_id'])
        inventory = inventory_note(note,set_id,annotation)
        by_id = {(a['page_id'],a['raw_object']['id']):a for a in inventory['annotations']}
        for row_id in annotation['row_ids']:
            ref = provenance[row_id]
            if ref['notebook_id']!=note['id']:
                raise ValueError('Red-unit notebook provenance conflicts with annotation set')
            parts = [by_id[(ref['page_id'],i)] for i in ref['raw_object_ids']]
            if any(p['kind']!='red' for p in parts):
                raise ValueError('A red replay unit references a non-red annotation')
            units[row_id] = {'annotation_set_id':set_id,'page_id':ref['page_id'],
                             'source_keys':[p['source_key'] for p in parts],
                             'unit_semantics':ref['unit_semantics']}
        sets.append(inventory)
    result = {'schema_version':1,'coordinates':['object_local_raw_six_columns','page_xy','continuous_doc_xy'],
              'page_gap':24,'scope_truth':'raw_geometry_only','sets':sets,'red_units':units,
              'reassembly_status':'raw_inventory_only','canonical_truth_modified':False}
    output.parent.mkdir(parents=True,exist_ok=True)
    with gzip.open(output,'xt',encoding='utf-8') as stream:
        json.dump(result,stream,ensure_ascii=False,allow_nan=False,separators=(',',':'))
    return result


def complete_body_context(manifest,body_context,output):
    """Explicitly persist source pages absent from the red-row-oriented cache."""
    output=Path(output)
    if output.exists():
        raise FileExistsError('Additional body-page evidence cannot be overwritten')
    study=load_study(manifest)
    with gzip.open(body_context,'rt',encoding='utf-8') as stream:
        existing=json.load(stream)
    pages={}
    for annotation in study.manifest['annotation_sets'].values():
        if not needs_raw_inventory(annotation):
            continue
        source=annotation['original_annotation']
        note=load_notebook(source['path'],source['notebook_id'])
        for page in note['pages']:
            key=f'annotation:{note["id"]}:{page["id"]}'
            if key in existing['pages']:
                continue
            strokes=page_strokes(page,exclude_annotations=True)
            pages[key]={'page_id':page['id'],'strokes':[
                {'object_id':s.object_id,'source_index':s.source_index,'points':s.points.tolist(),
                 'bounds':list(s.bounds),'locked':s.locked,'opacity':s.opacity} for s in strokes]}
    result={'schema_version':1,'coordinates':'page_local','role':'annotation_body_page_supplement','pages':pages}
    output.parent.mkdir(parents=True,exist_ok=True)
    with gzip.open(output,'xt',encoding='utf-8') as stream:
        json.dump(result,stream,allow_nan=False,separators=(',',':'))
    return result


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--manifest',type=Path,required=True)
    parser.add_argument('--output',type=Path,required=True)
    parser.add_argument('--body-context',type=Path,help='Export annotation body pages absent from this cache instead of annotation geometry')
    args=parser.parse_args()
    if args.body_context is not None:
        result=complete_body_context(args.manifest,args.body_context,args.output)
        print(json.dumps({'additional_pages':len(result['pages']),'body_objects':sum(len(p['strokes']) for p in result['pages'].values())},indent=2))
    else:
        result=run(args.manifest,args.output)
        print(json.dumps({'sets':len(result['sets']),'red_units':len(result['red_units']),
                          'purple_objects':sum(s['counts'].get('purple',0) for s in result['sets'])},indent=2))


if __name__=='__main__':
    main()
