"""Stage a bounded local-support block experiment without changing runtime."""
import argparse
import json
from pathlib import Path
import re

from ml_workspace.research.trace_selection_generator import replace_once


def stage(source, output, allow_center_contact=False, use_sweep_scale=False,
          multi_body_only=False, defer_vote=False):
    if use_sweep_scale and not allow_center_contact:
        raise ValueError('Sweep scale applies only to the center-contact proof')
    if output.exists():
        raise FileExistsError('Use a fresh candidate directory')
    main=(source/'scribble_eraser.dart').read_text(encoding='utf-8')
    if "part 'scribble_range/pass_envelope.dart';" in main:
        raise ValueError('Use the retained pre-local-pass baseline, not an already integrated runtime')
    main=re.sub(r"import 'scribble_range/([^']+)';",
                r"import 'package:lightweight_notes/core/scribble_range/\1';",main)
    main=replace_once(main,"part 'scribble_range/block_sweep.dart';",
        "part 'scribble_range/block_sweep.dart';\npart 'scribble_range/local_pass_support.dart';")
    main += '''
// Read-only native probes of this research copy, not application APIs.
List<List<Offset>>? researchPassEnvelopes(List<Offset> path,double scale,
  GeometryWorkBudget work)=>_researchLocalEnvelopes(path,scale,work);
bool researchPassSupport(List<Offset> path,List<List<Offset>> regions,
  GeometryWorkBudget work)=>_researchHasLocalSupport(['probe'],{'probe':path},regions,work);
'''
    files={'candidate_eraser.dart':main}
    for name in ('block_structure.dart','block_sweep.dart'):
        text=(source/'scribble_range'/name).read_text(encoding='utf-8')
        text=replace_once(text,"part of '../scribble_eraser.dart';","part of '../candidate_eraser.dart';")
        if name=='block_sweep.dart':
            text=replace_once(text,'  final selected = <String>{};',
                '  final localEnvelopes = <double,List<List<Offset>>?>{};\n  final selected = <String>{};')
            contact_scale = ('math.max(glyphScale,partition.localScales[id]!)'
                             if use_sweep_scale else 'partition.localScales[id]!')
            guard = (''' && !core.any((id)=>centerFollowsTrace(
      id,.80*'''+contact_scale+'''))''' if allow_center_contact else '')
            group_guard = 'block.bodies.length>1 && ' if multi_body_only else ''
            prepare = ('block.bodies.length>1 ? localEnvelopes.putIfAbsent(scale, '
                       '()=>_researchLocalEnvelopes(trace,scale,budget)) : null'
                       if multi_body_only else 'localEnvelopes.putIfAbsent(scale, '
                       '()=>_researchLocalEnvelopes(trace,scale,budget))')
            if defer_vote:
                if not (multi_body_only and allow_center_contact):
                    raise ValueError('Deferred proposal must keep multi-body and contact contracts')
                text=replace_once(text,'    if (!body) {', '''    if(block.bodies.length>1 && (wholeBlockCovered || bodyVotes.isNotEmpty)
      && !core.any((id)=>centerFollowsTrace(id,.80*'''+contact_scale+'''))) {
      final envelopes=localEnvelopes.putIfAbsent(scale,
        ()=>_researchLocalEnvelopes(trace,scale,budget));
      if(envelopes!=null && !_researchHasLocalSupport(
        block.members,context.geometry,envelopes,budget)) continue;
    }
    if (!body) {''')
            else:
                text=replace_once(text,'    var length = 0.0, covered = 0.0, strongestMember = 0.0;',
                '''    final envelopes='''+prepare+''';
    if('''+group_guard+'''envelopes!=null && !_researchHasLocalSupport(
      block.members,context.geometry,envelopes,budget)'''+guard+''') continue;
    var length = 0.0, covered = 0.0, strongestMember = 0.0;''')
        files['scribble_range/'+name]=text
    files['scribble_range/local_pass_support.dart']=(
        Path(__file__).with_name('local_pass_support.dart.txt').read_text(encoding='utf-8'))
    output.mkdir(parents=True)
    for name,text in files.items():
        p=output/name;p.parent.mkdir(parents=True,exist_ok=True);p.write_text(text,encoding='utf-8')
    (output/'manifest.json').write_text(json.dumps(dict(schema_version=1,
        role='research_only_not_runtime',source=str(source),
        hypothesis='Skip initial block vote only if no member has adjacent-pass arc support',
        allow_existing_center_contact=allow_center_contact,
        center_contact_uses_sweep_scale=use_sweep_scale,
        restrict_to_multi_body_grouping=multi_body_only,
        defer_until_actual_block_vote_and_contact_rejection=defer_vote,
        budget='existing shared bodyOwnershipMaxWork; unresolved geometry retains original path'),indent=2)+'\n',encoding='utf-8')


if __name__=='__main__':
    p=argparse.ArgumentParser();p.add_argument('--source',required=True,type=Path)
    p.add_argument('--output',required=True,type=Path)
    p.add_argument('--allow-center-contact',action='store_true')
    p.add_argument('--use-sweep-scale',action='store_true')
    p.add_argument('--multi-body-only',action='store_true')
    p.add_argument('--defer-vote',action='store_true')
    a=p.parse_args();stage(a.source,a.output,a.allow_center_contact,a.use_sweep_scale,a.multi_body_only,a.defer_vote)
