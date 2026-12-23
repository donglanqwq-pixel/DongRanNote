"""Isolate nib-depth support for tiny cuts inherited from a touching component."""
import argparse
import json
from pathlib import Path
import re
from ml_workspace.research.trace_selection_generator import replace_once


HELPER = '''
// A sub-nib overlap in a touching component needs interior nib support.
// Null is exhausted geometry, not an absence of support.
bool? _researchInteriorNib(_InkRegion entry,List<Offset> hull,
  _DirectContactBudget budget) {
  if(!budget.take(math.max(1,entry.display.length)*hull.length)) return null;
  final scale=math.min(entry.object.scaleX.abs(),entry.object.scaleY.abs());
  for(var i=entry.display.length==1?0:1;i<entry.display.length;i++) {
    final previous=entry.display[math.max(0,i-1)],current=entry.display[i];
    final startRadius=previous.width*inkNibMinorRatio(previous.point,entry.object.brushPreset)*scale/2;
    final endRadius=current.width*inkNibMinorRatio(current.point,entry.object.brushPreset)*scale/2;
    final a=objectToPage(entry.object,previous.point.offset);
    final b=objectToPage(entry.object,current.point.offset);
    // Closed endpoint support has the same meaning in either stored direction.
    final inside=_inside(a,b,hull,inset:startRadius,endInset:endRadius);
    if(inside!=null) return true;
  }
  return false;
}
'''


def stage(source, output, inherited_only=False):
    if output.exists():raise FileExistsError('Use a fresh candidate directory')
    main=(source/'scribble_eraser.dart').read_text(encoding='utf-8')
    if '_hasInteriorNibSupport(' in main:
        raise ValueError('Use partial-graze-prebaseline-v1, before this correction was integrated')
    main=re.sub(r"import 'scribble_range/([^']+)';",
                r"import 'package:lightweight_notes/core/scribble_range/\1';",main)
    main=replace_once(main,'''  double inset = 0,
}) {
  var start = 0.0, end = 1.0;''','''  double inset = 0,
  double? endInset,
}) {
  var start = 0.0, end = 1.0;''')
    main=replace_once(main,'''    final origin =
            cross(edge, a - p) - (inset == 0 ? 0 : inset * edge.distance),
        delta = cross(edge, b - a);''','''    final origin = cross(edge,a-p) - (inset==0?0:inset*edge.distance);
    var delta = cross(edge,b-a);
    if(endInset!=null && endInset!=inset) {
      delta -= (endInset-inset)*edge.distance;
    }''')
    main=replace_once(main,'  final protrusionBudget = _DirectContactBudget();',
        '  final protrusionBudget = _DirectContactBudget();\n  final clipBoundaryBudget = _DirectContactBudget();')
    if inherited_only:
        main=replace_once(main,'''    final owned =
        covered / total >= .35 &&
        pointInPolygon(center, hull) &&
        spill <= allowance;''','''    final hasInteriorOwnership = covered / total >= .35 && pointInPolygon(center,hull);
    final owned = hasInteriorOwnership && spill <= allowance;''')
        main=replace_once(main,'''    } else if ((covered / total >= .35 && pointInPolygon(center, hull)) ||''',
            '''    } else if (hasInteriorOwnership ||''')
    condition = ('''component.length>1 && hasInteriorOwnership &&
          !(e.covered/e.length>=.35 && pointInPolygon(e.weightedCenter/e.length,hull)) &&
          e.covered<e.nibWidth''' if inherited_only else 'e.covered<e.nibWidth')
    main=replace_once(main,'''      clipped.addAll(
        component.where((e) => e.covered > 1e-7).map((e) => e.object.id),
      );''','''      for(final e in component) {
        if(e.covered<=1e-7) continue;
        if('''+condition+''') {
          final interior=_researchInteriorNib(e,hull,clipBoundaryBudget);
          if(interior==null) return aborted(entries.length);
          if(!interior) continue;
        }
        clipped.add(e.object.id);
      }''')
    probes = '''
bool researchLinearNibProbe(Offset a,Offset b,List<Offset> hull,
  double startRadius,double endRadius) =>
  _inside(a,b,hull,inset:startRadius,endInset:endRadius)!=null;

// Native research-only boundary probe; preparation is outside the new check.
({bool? supported,int work}) researchInteriorNibProbe(NoteObject object,
  List<Offset> polygon,{int maxWork=20000}) {
  if(maxWork<0 || maxWork>_DirectContactBudget.maxComparisons) throw ArgumentError('Invalid probe budget');
  final entry=_InkRegion(object,polygon);
  final budget=_DirectContactBudget()..remaining=maxWork;
  final supported=_researchInteriorNib(entry,polygon,budget);
  return (supported:supported,work:maxWork-budget.remaining);
}
'''
    files={'candidate_eraser.dart':main+HELPER+probes}
    for name in re.findall(r"^part '([^']+)';",main,re.MULTILINE):
        text=(source/name).read_text(encoding='utf-8')
        files[name]=replace_once(text,"part of '../scribble_eraser.dart';","part of '../candidate_eraser.dart';")
    output.mkdir(parents=True)
    for name,text in files.items():
        p=output/name;p.parent.mkdir(parents=True,exist_ok=True);p.write_text(text,encoding='utf-8')
    (output/'manifest.json').write_text(json.dumps(dict(role='research_not_runtime',
        hypothesis='Sub-nib overlap inherited from a mostly covered touching component must have local nib-depth support',
        budget='one existing 20000 DirectContactBudget shared across component clipping; unknown aborts operation',
        baseline='current accepted local-pass support source',
        inherited_component_ownership_only=inherited_only),indent=2)+'\n',encoding='utf-8')


if __name__=='__main__':
    p=argparse.ArgumentParser();p.add_argument('--source',type=Path,required=True)
    p.add_argument('--output',type=Path,required=True)
    p.add_argument('--inherited-only',action='store_true')
    a=p.parse_args();stage(a.source,a.output,a.inherited_only)
