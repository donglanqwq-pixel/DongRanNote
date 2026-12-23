// Matched whole-classifier cost with original object styles and source prefixes.
// Fixture decoding/model loading are outside the measured classification call.
import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/scribble.dart';
import 'package:lightweight_notes/core/scribble_contact.dart';
import 'package:lightweight_notes/core/scribble_repeat.dart';

Map load(String path) =>
    jsonDecode(utf8.decode(gzip.decode(File(path).readAsBytesSync()))) as Map;

void main() {
  test('compare previous and unified complete classifiers on matched contexts', () {
    final output = File(const String.fromEnvironment('COST_OUTPUT'));
    expect(output.existsSync(), false);
    final normal = load(
      'ml_workspace/datasets/processed/erase-intent-v3/'
      'action-normalization-20261118/normal-writing-input.json.gz',
    );
    final positive = load(
      'ml_workspace/datasets/processed/test-sets/'
      'p1-20261120/intent-observations-v1.json.gz',
    );
    final baseSource = File('assets/models/model_config.json')
        .readAsStringSync();
    final extraSource = File('assets/models/body_repeat_v1.json')
        .readAsStringSync();
    final newSource = File('assets/models/scribble_intent_v2.json')
        .readAsStringSync();
    ScribbleEraseRecognizer baseline() =>
        ScribbleEraseRecognizer.fromJson(baseSource)
          ..loadRepeatedBodyModel(extraSource);
    ScribbleEraseRecognizer candidate() =>
        ScribbleEraseRecognizer.fromJson(newSource);
    final cases = <_Case>[];
    for (final entry in normal.entries) {
      final page = entry.value;
      final objects = [for (final j in page['objects']) NoteObject.fromJson(j)];
      for (final sample in page['samples']) {
        if (!sample['stored_targets']) continue;
        final points = [
          for (final p in sample['pts']) Offset(p[0] * 1.0, p[1] * 1.0),
        ];
        if (extractScribbleFeatures(points) == null) continue;
        cases.add(
          _Case(
            sample['id'],
            'normal',
            points,
            objects.take(sample['prefix']).toList(),
            Rect.fromLTWH(0, 0, page['width'] * 1.0, page['height'] * 1.0),
          ),
        );
      }
    }
    final pages = {
      for (final entry in (positive['pages'] as Map).entries)
        entry.key: [
          for (final j in entry.value['objects']) NoteObject.fromJson(j),
        ],
    };
    for (final row in positive['rows']) {
      final page = positive['pages'][row['page_key']];
      cases.add(
        _Case(
          row['id'],
          'new_red_observation',
          [for (final p in row['points']) Offset(p[0] * 1.0, p[1] * 1.0)],
          pages[row['page_key']]!,
          Rect.fromLTWH(0, 0, page['width'] * 1.0, page['height'] * 1.0),
        ),
      );
    }
    expect(cases.where((c) => c.population == 'normal').length, 6741);
    expect(cases.where((c) => c.population != 'normal').length, 296);
    // Keep every new red observation (including the 17 legacy misses), and
    // a fixed evenly spaced normal sample. Full decision/effect replays are
    // separate; repeating all prefix/model decodes is not a useful cost probe.
    final normals = cases.where((c) => c.population == 'normal').toList();
    final measured = [
      for (var i = 0; i < 100; i++) normals[i * (normals.length - 1) ~/ 99],
      ...cases.where((c) => c.population != 'normal'),
    ];
    final rows = <Map<String, dynamic>>[];
    // Warm the code with both paths before collecting any samples.
    final oldWarm = baseline(), newWarm = candidate();
    for (final c in measured) {
      c.run(oldWarm);
      c.run(newWarm);
    }
    for (final cold in [false, true]) {
      final old = baseline(), next = candidate();
      for (var repeat = 0; repeat < 5; repeat++) {
        final traversal = repeat.isEven ? measured : measured.reversed;
        for (final c in traversal) {
          final paths = repeat.isEven
              ? ['previous', 'unified']
              : ['unified', 'previous'];
          for (final path in paths) {
            // Fresh recognizers isolate only geometry caches in the cold case.
            // Model decoding is deliberately outside the stopwatch for both.
            final recognizer = cold
                ? (path == 'previous' ? baseline() : candidate())
                : (path == 'previous' ? old : next);
            final timer = Stopwatch()..start();
            final result = c.run(recognizer);
            timer.stop();
            rows.add({
              'id': c.id,
              'population': c.population,
              'cold': cold,
              'repeat': repeat,
              'path': path,
              'elapsed_us': timer.elapsedMicroseconds,
              'triggered': result.isErase,
            });
          }
        }
        print(
          'Matched classifier cold=$cold repeat=$repeat ${measured.length} contexts',
        );
      }
    }
    output.writeAsBytesSync(
      gzip.encode(
        utf8.encode(
          jsonEncode({
            'schema': 'matched_whole_classifier_cost_v1',
            'scope': 'Windows Flutter VM; original objects/styles and prefixes; excludes model load, I/O, executor and painting',
            'cases': measured.length,
            'selection': 'all 296 new red observations; 100 evenly spaced eligible normal prefixes',
            'rows': rows,
          }),
        ),
      ),
    );
  }, timeout: const Timeout(Duration(minutes: 20)));
}

class _Case {
  _Case(this.id, this.population, this.points, this.objects, this.clip);
  final String id, population;
  final List<Offset> points;
  final List<NoteObject> objects;
  final Rect clip;
  ScribbleResult run(ScribbleEraseRecognizer recognizer) => recognizer.classify(
    points,
    hasInkTargets: true,
    hasOpposingInkContact: (axis) => hasOpposingScribbleInkContact([
      ScribbleContactPage(clip: clip, fragments: [points], objects: objects),
    ], axis),
    repeatedBodyContext: () => [
      ScribbleRepeatPage(clip: clip, objects: objects),
    ],
  );
}
