"""Profile real replay scenes on an output-equivalent isolated executor copy."""
import argparse
import json
from pathlib import Path
import re

from ml_workspace.datasets.action_workflow import load_ready, write_new
from ml_workspace.research.normalize_actions import read
from ml_workspace.research.frozen_acceptance import source_contract
from ml_workspace.research.trace_selection_generator import closing_parenthesis


HELPER = '''
final researchStageCosts = <String, List<int>>{};
T researchTimed<T>(String name, T Function() operation) {
  final watch = Stopwatch()..start();
  try { return operation(); }
  finally {
    final row = researchStageCosts.putIfAbsent(name, () => [0, 0]);
    row[0] += watch.elapsedMicroseconds;
    row[1]++;
  }
}
'''

TEST = r'''
import 'dart:convert';
import 'dart:io';
import 'dart:ui';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/scribble_eraser.dart' as production;
import 'instrumented/traced_eraser.dart' as probe;

List<dynamic> complete(List<NoteObject> objects) => [
  for (final o in objects) o.toJson()..remove('id')
];
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('paired stage timings retain complete executor output', () {
    final input = jsonDecode(utf8.decode(gzip.decode(File(
      const String.fromEnvironment('COST_INPUT')).readAsBytesSync())));
    final output = File(const String.fromEnvironment('COST_OUTPUT'));
    expect(output.existsSync(), false);
    final rows = <Map<String, dynamic>>[];
    for (final scene in input['scenes']) {
      final path = [for (final p in scene['points']) Offset(p[0]*1.0, p[1]*1.0)];
      final encoded = input['pages'][scene['page_key']]['objects'];
      // Separate immutable objects and separate member libraries give both
      // executors cold context caches. Allocation is outside timed sections.
      for (var round = 0; round < 4; round++) {
        final objects = [for (final o in encoded) NoteObject.fromJson(o)];
        final probeObjects = [for (final o in encoded) NoteObject.fromJson(o)];
        final original = jsonEncode([for (final o in objects) o.toJson()]);
        final watch = Stopwatch();
        late InkEraseResult current, traced;
        late int productionUs, probeUs;
        probe.researchStageCosts.clear();
        void runProduction() {
          watch..reset()..start();
          current = production.eraseScribbleInk(objects, path);
          productionUs = watch.elapsedMicroseconds;
        }
        void runProbe() {
          watch..reset()..start();
          traced = probe.eraseScribbleInk(probeObjects, path);
          probeUs = watch.elapsedMicroseconds;
        }
        if (round.isEven) { runProduction(); runProbe(); }
        else { runProbe(); runProduction(); }
        expect(complete(traced.objects), complete(current.objects), reason: scene['unit']);
        expect(traced.aborted, current.aborted);
        expect(jsonEncode([for (final o in objects) o.toJson()]), original);
        expect(jsonEncode([for (final o in probeObjects) o.toJson()]), original);
        if (round > 0) rows.add({
          'unit': scene['unit'], 'round': round,
          'production_us': productionUs, 'instrumented_us': probeUs,
          'stages_inclusive_us_and_calls': {
            for (final e in probe.researchStageCosts.entries) e.key: List.of(e.value)
          },
          'complete_native_equal': true, 'source_unchanged': true,
        });
      }
      print('Cost scene ${scene['rank']} checked');
    }
    output.writeAsBytesSync(gzip.encode(utf8.encode(jsonEncode({'rows': rows}))));
  }, timeout: const Timeout(Duration(minutes: 10)));
}
'''


def prepare(dataset_path, replay_path, output):
    root = Path(__file__).resolve().parents[2]
    data, replay = load_ready(dataset_path), read(replay_path)
    output = Path(output)
    if output.exists():
        raise FileExistsError('Use a fresh cost-probe directory')
    ranked = sorted(replay['units'], key=lambda u: u['forced_erase_us_windows_test'], reverse=True)
    ranks = sorted({0, 1, 2, 3, 4, 5, len(ranked)//2, len(ranked)-2, len(ranked)-1})
    units = {u['id']: u for u in data['units']}
    pages, scenes = {}, []
    for rank in ranks:
        row = ranked[rank]
        unit = units[row['id']]
        if len(unit['fragments']) != 1 or unit['joins']:
            raise ValueError('Cost probe requires one observed fragment')
        fragment = unit['fragments'][0]
        pid = fragment['page_id']
        pages[pid] = data['pages'][pid]
        scenes.append(dict(unit=unit['id'], page_key=pid, points=fragment['points'], rank=rank))
    source_root = root/'lib/core'
    main = (source_root/'scribble_eraser.dart').read_text(encoding='utf-8')
    parts = re.findall(r"^part '([^']+)';", main, re.MULTILINE)
    sources = {'traced_eraser.dart': main + HELPER}
    for path, text in source_contract(root).items():
        if not path.startswith('lib/core/scribble_range/'):
            continue
        part = path.removeprefix('lib/core/')
        sources[part] = text.replace(
            "'package:lightweight_notes/core/scribble_range/member_geometry.dart'",
            "'member_geometry.dart'").replace(
            "part of '../scribble_eraser.dart';", "part of '../traced_eraser.dart';")
    names = ('prepareMemberContext', 'partitionContent', '_selectLargeSweepBlocks',
             '_selectMatrixEquation', '_completeRowBoundaryStrokes', '_intersects',
             '_outsideFragments', '_InkRegion')
    hooks = {}
    for name, source in sources.items():
        if name != 'traced_eraser.dart' and name not in parts:
            continue
        records = []
        for match in re.finditer(r'\b(' + '|'.join(names) + r')\(', source):
            end = closing_parenthesis(source, match.end()-1)
            tail = source[end+1:].lstrip()
            if tail.startswith(('{', '=>', ':')):
                continue
            records.append((match.start(), end, match.group(1)))
        for start, end, stage in reversed(records):
            source = source[:start] + f"researchTimed('{stage}', () => " + source[start:end+1] + ')' + source[end+1:]
        sources[name] = source
        hooks[name] = [stage for _, _, stage in records]
    for name, source in sources.items():
        target = output/'instrumented'/name
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(source, encoding='utf-8')
    write_new(output/'input.json.gz', dict(pages=pages, scenes=scenes))
    write_new(output/'manifest.json', dict(hooks=hooks, scenes=len(scenes),
        production_modified=False, timing='inclusive nested stages; Windows debug test, not device latency'))
    (output/'stage_cost_test.dart').write_text(TEST, encoding='utf-8')
    print(json.dumps(hooks))


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ('dataset', 'replay', 'output'):
        parser.add_argument('--'+name, type=Path, required=True)
    args = parser.parse_args()
    prepare(args.dataset, args.replay, args.output)
