"""Isolate shared row-height support from the union of two swept blocks."""
import argparse
import json
from pathlib import Path
import re

from ml_workspace.research.trace_selection_generator import replace_once


def stage(source, output, nib_contact=False, varying_nib=False, isolated_marks=False):
    if output.exists():
        raise FileExistsError('Use a new candidate directory')
    main = (source / 'scribble_eraser.dart').read_text(encoding='utf-8')
    if "import 'scribble_range/nib_contact.dart';" in main:
        raise ValueError('Use row-band-prebaseline-v1 to reproduce the pre-integration control')
    main = re.sub(r"import 'scribble_range/([^']+)';",
                  r"import 'package:lightweight_notes/core/scribble_range/\1';", main)
    if varying_nib and not nib_contact:
        raise ValueError('Varying nib contact requires --nib-contact')
    if varying_nib:
        main = "import 'row_nib_contact.dart';\n" + main
    files = {'candidate_eraser.dart': main}
    if varying_nib:
        files['row_nib_contact.dart'] = Path(__file__).with_name('row_nib_contact.dart').read_text(encoding='utf-8')
    for name in re.findall(r"^part '([^']+)';", main, re.MULTILINE):
        text = (source / name).read_text(encoding='utf-8')
        text = replace_once(text, "part of '../scribble_eraser.dart';",
                            "part of '../candidate_eraser.dart';")
        if name == 'scribble_range/block_sweep.dart':
            if nib_contact:
                text = replace_once(text, '  final rowBands = <(Rect, double)>[];', '''  Map<String,NoteObject>? rowSourceObjects;
  final nibContacts=<String,bool>{};
  bool nibTouchesTrace(String id) => nibContacts.putIfAbsent(id,() {
    if(rowSourceObjects==null) {
      budget.take(context.source.length);
      rowSourceObjects={for(final o in context.source)o.id:o};
    }
    final object=rowSourceObjects![id]!;
    // Bound raw evaluation before allocation, then tessellation and scanning.
    budget.take(3*object.points.length);
    final remaining=(budget.limit-budget.used)~/2;
    final display=inkDisplaySamplesWithinBudget(object,maxSamples:remaining);
    if(display==null) {
      throw GeometryWorkBudgetExceeded(limit:budget.limit,used:budget.used,requested:2*(remaining+1));
    }
    budget.take(2*display.length);
    var radius=double.infinity;
    final scale=math.min(object.scaleX.abs(),object.scaleY.abs());
    for(final s in display) {
      radius=math.min(radius,s.width*inkNibMinorRatio(s.point,object.brushPreset)*scale/2);
    }
    return radius.isFinite && radius>0 &&
      memberCenterlineGap(context.geometry[id]!,trace,budget)<=radius;
  });
  final rowBands = <(Rect, Rect, double)>[];''')
                if varying_nib:
                    start = text.index('    final object=rowSourceObjects![id]!;')
                    end = text.index('\n  });', start)
                    text = text[:start] + '''    return boundedNibTouchesTrace(rowSourceObjects![id]!,context.geometry[id]!,trace,budget);''' + text[end:]
                text = replace_once(text, '''        (first.scale + second.scale) / 2,
      ));''', '''        Rect.fromLTRB(band.left,math.max(a.top,b.top)-.20*scale,
          band.right,math.min(a.bottom,b.bottom)+.20*scale),
        (first.scale + second.scale) / 2,
      ));''')
                text = replace_once(text, '    for (final (band, scale) in rowBands) {',
                                    '    for (final (band, sharedBand, scale) in rowBands) {')
                text = replace_once(text, '      // The paired row, not raw hull dilation, grants the extension.', '''      if((bounds.top<sharedBand.top || bounds.bottom>sharedBand.bottom) &&
        !block.members.any(nibTouchesTrace)) continue;
      // The paired row, not raw hull dilation, grants the extension.''')
                if isolated_marks:
                    text = replace_once(text,
                        '      if((bounds.top<sharedBand.top || bounds.bottom>sharedBand.bottom) &&',
                        '      if(block.bodies.isEmpty && (bounds.top<sharedBand.top || bounds.bottom>sharedBand.bottom) &&')
            else:
                text = replace_once(text, '          band.top - .20 * scale,',
                                    '          math.max(a.top, b.top) - .20 * scale,')
                text = replace_once(text, '          band.bottom + .20 * scale,',
                                    '          math.min(a.bottom, b.bottom) + .20 * scale,')
        files[name] = text
    output.mkdir(parents=True)
    for name, text in files.items():
        path = output / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding='utf-8')
    (output / 'manifest.json').write_text(json.dumps(dict(
        role='research_not_runtime',
        hypothesis='Two swept blocks supply a shared vertical row strip, not their full union height',
        baseline='accepted partial-graze v4 executor',
        changed='shared row strip; optional physical inscribed nib/trace contact preserves direct targets',
        nib_contact=nib_contact,
        varying_nib=varying_nib,
        isolated_marks=isolated_marks,
    ), indent=2) + '\n', encoding='utf-8')


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--source', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--nib-contact', action='store_true')
    parser.add_argument('--varying-nib', action='store_true')
    parser.add_argument('--isolated-marks', action='store_true')
    args = parser.parse_args()
    stage(args.source, args.output, args.nib_contact, args.varying_nib, args.isolated_marks)
