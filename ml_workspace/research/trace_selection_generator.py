"""Stage an instrumented research copy; never edit the runtime executor.

The generated copy records proposal IDs and selection stages. A paired native
test must prove its output equals the production executor before using traces.
"""
import argparse
import json
from pathlib import Path
import re


def replace_once(source, needle, replacement):
    if source.count(needle) != 1:
        raise ValueError(f'Expected one source hook: {needle[:80]}')
    return source.replace(needle, replacement, 1)


def closing_parenthesis(source, start):
    depth, index = 1, start + 1
    quote = None
    while index < len(source):
        char = source[index]
        if quote:
            if char == '\\':
                index += 2
                continue
            if char == quote:
                quote = None
        elif char in ('"', "'"):
            quote = char
        elif source.startswith('//', index):
            newline = source.find('\n', index)
            index = len(source) if newline < 0 else newline
            continue
        elif source.startswith('/*', index):
            end = source.find('*/', index + 2)
            if end < 0:
                raise ValueError('Unterminated source comment')
            index = end + 2
            continue
        elif char == '(':
            depth += 1
        elif char == ')':
            depth -= 1
            if depth == 0:
                return index
        index += 1
    raise ValueError('Unterminated proposal expression')


def wrap_proposals(source, names):
    records = []
    # Only sets being unioned into the selection, not helper definitions.
    pattern = re.compile(r'(?:(?P<destination>removed|selected|pendingClippedCompletion)'
                         r'\.addAll\(\s*|\.\.\.\s*|=\s*)('
                         + '|'.join(re.escape(name) for name in names) + r')\(')
    for match in pattern.finditer(source):
        start = match.start(2)
        end = closing_parenthesis(source, match.end()-1)
        records.append((start, end, match.group(2), match.group('destination')))
    for start, end, name, destination in reversed(records):
        extra = f", destination: '{destination}'" if destination else ''
        source = source[:start] + f"researchProposal('{name}', " + source[start:end+1] + extra + ')' + source[end+1:]
    return source, [name for _, _, name, _ in records]


HELPERS = '''
final researchSelectionTrace = <Map<String, dynamic>>[];
Set<String> researchProposal(String stage, Set<String> ids, {String? destination}) {
  researchSelectionTrace.add({'stage': stage, 'proposed': ids.toList(),
    if (destination != null) 'destination': destination});
  return ids;
}
void researchSnapshot(String stage, Set<String> whole, Set<String> partial) {
  researchSelectionTrace.add({'stage': stage, 'whole': whole.toList(), 'partial': partial.toList()});
}

'''


def generate(source_root, output):
    source_root, output = Path(source_root).resolve(), Path(output)
    if output.exists():
        raise FileExistsError('Use a fresh instrumented-source directory')
    main = (source_root/'scribble_eraser.dart').read_text(encoding='utf-8')
    sweep = (source_root/'scribble_range/block_sweep.dart').read_text(encoding='utf-8')
    structure = (source_root/'scribble_range/block_structure.dart').read_text(encoding='utf-8')
    main = re.sub(r"import 'scribble_range/([^']+)';",
                  r"import 'package:lightweight_notes/core/scribble_range/\1';", main)
    main = replace_once(main, 'const bodyOwnershipMaxWork = 8000000;',
                        HELPERS + 'const bodyOwnershipMaxWork = 8000000;')
    main = replace_once(main, '        if (selected != null) {',
        "        researchSelectionTrace.add({'stage': 'large_sweep_branch', 'kind': largeSweep.kind.name, 'selected': selected?.toList()});\n        if (selected != null) {")
    main = replace_once(main, '  final recallAnchors = Set<String>.of(removed);',
        "  researchSnapshot('base_geometric_ownership', removed, clipped);\n  final recallAnchors = Set<String>.of(removed);")
    main = replace_once(main, '  final output = <NoteObject>[];',
        "  researchSnapshot('final_result', removed, clipped.difference(removed));\n  final output = <NoteObject>[];")
    clip_hook = '      // far ends, and cut only the part actually inside the filled region.\n'
    main = replace_once(main, clip_hook, clip_hook + '''      researchSelectionTrace.add({'stage': 'base_clip_component_reason',
        'members': [for(final e in component) e.object.id],
        'covered': covered, 'total': total,
        'center_inside': pointInPolygon(center, hull),
        'width_spill': bounds.width > region.width * 2.5,
        'height_spill': bounds.height > region.height * 2.5,
        'member_geometry': [for(final e in component) {
          'id': e.object.id, 'covered': e.covered, 'length': e.length,
          'nib_width': e.nibWidth}]});
''')
    sweep = replace_once(sweep, '    final body = block.bodies.isNotEmpty;', '''
    researchSelectionTrace.add({'stage': 'large_block_vote', 'kind': block.kind,
      'members': block.members.toList(), 'core': core.toList(),
      'body_votes': bodyVotes, 'covered': covered, 'length': length,
      'strongest_member': strongestMember, 'scale': scale});
    final body = block.bodies.isNotEmpty;''')
    sweep = replace_once(sweep, '  if (isRow) {',
        "  researchSnapshot('large_initial_blocks', selected, {});\n  if (isRow) {")
    sweep = replace_once(sweep, '  _completeStructuralCaps(\n',
        "  researchSnapshot('large_row_band_and_prefix', selected, {});\n  _completeStructuralCaps(\n")
    sweep = replace_once(sweep, '''          selected.add(id);
        }
      }
      break;
''', '''          researchSelectionTrace.add({'stage': 'large_row_band_member',
            'id': id, 'scale': scale, 'members': block.members.toList(),
            'band': [band.left, band.top, band.right, band.bottom],
            'bounds': [bounds.left, bounds.top, bounds.right, bounds.bottom]});
          selected.add(id);
        }
      }
      break;
''')
    sweep = replace_once(sweep, '  return selected;\n}\n\n({double length, double covered}) _measureBlockCoverage(',
        "  researchSnapshot('large_final_selection', selected, {});\n  return selected;\n}\n\n({double length, double covered}) _measureBlockCoverage(")
    names = ('_completeRowBoundaryStrokes', 'learnedWholeProposals', 'recallOwnedMembers',
             '_completeCoveredBodyTails', '_completeBoundedBodyReturns',
             'recallThreeMarkSymbols', 'recallDetachedStemDots',
             'recallUpperRowMembers', '_completeColumnMembers', '_completeLongRowSymbols',
             '_completeLargePrefixSymbols', '_completeStackedSummationLimits',
             '_completeGrazedCrossbars', '_completeEnclosedMarks', '_completeDashedBoundaries',
             '_completeOwnedMatrixFences')
    sources = [('traced_eraser.dart', main), ('scribble_range/block_sweep.dart', sweep),
               ('scribble_range/block_structure.dart', structure)]
    included = {name for name, _ in sources}
    # Keep new production helper parts in the same instrumented library.
    # Their geometry is copied unchanged, not reconstructed by the tracer.
    for name in re.findall(r"^part '([^']+)';", main, re.MULTILINE):
        if name not in included:
            sources.append((name, (source_root/name).read_text(encoding='utf-8')))
            included.add(name)
    files, hooks = {}, {}
    for name, content in sources:
        if name.startswith('scribble_range/'):
            content = replace_once(content, "part of '../scribble_eraser.dart';",
                                    "part of '../traced_eraser.dart';")
        content, wrapped = wrap_proposals(content, names)
        files[name], hooks[name] = content, wrapped
    output.mkdir(parents=True)
    for name, content in files.items():
        target = output/name
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(content, encoding='utf-8')
    (output/'manifest.json').write_text(json.dumps(dict(schema_version=2, source_root=str(source_root),
        final_selection_after_supplemental_publication=True,
        runtime_modified=False, requires_paired_native_equivalence=True, hooks=hooks), indent=2), encoding='utf-8')
    return hooks


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--source', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    print(json.dumps(generate(args.source, args.output), indent=2))
