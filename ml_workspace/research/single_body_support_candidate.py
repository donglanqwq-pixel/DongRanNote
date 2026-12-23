"""Test whether owned pass support should depend on intrinsic block cardinality."""
import argparse
import json
from pathlib import Path
import re

from ml_workspace.research.trace_selection_generator import replace_once


def stage(source, output, candidate=True):
    if output.exists():
        raise FileExistsError('Use a fresh experiment directory')
    main = (source / 'scribble_eraser.dart').read_text(encoding='utf-8')
    main = re.sub(r"import 'scribble_range/([^']+)';",
                  r"import 'package:lightweight_notes/core/scribble_range/\1';", main)
    entrypoint = 'candidate_eraser.dart' if candidate else 'scribble_eraser.dart'
    files = {entrypoint: main}
    for name in re.findall(r"^part '([^']+)';", main, re.MULTILINE):
        text = (source / name).read_text(encoding='utf-8')
        text = replace_once(text, "part of '../scribble_eraser.dart';",
                            f"part of '../{entrypoint}';")
        if candidate and name == 'scribble_range/block_sweep.dart':
            text = replace_once(text, 'if (block.bodies.length > 1 &&',
                                'if (block.bodies.isNotEmpty &&')
        files[name] = text
    output.mkdir(parents=True)
    for name, text in files.items():
        target = output / name
        target.parent.mkdir(exist_ok=True, parents=True)
        target.write_text(text, encoding='utf-8')
    (output / 'manifest.json').write_text(json.dumps(dict(
        role='research_candidate' if candidate else 'fixed_source_control',
        baseline='accepted bounded-return v3',
        change='apply existing late pass-envelope proof to singleton bodies too' if candidate else 'none',
        runtime_modified=False,
        limits='marks, near-trace proof, unknown geometry and budgets unchanged'), indent=2) + '\n',
        encoding='utf-8')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--source', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--control', action='store_true')
    args = parser.parse_args()
    stage(args.source, args.output, not args.control)
