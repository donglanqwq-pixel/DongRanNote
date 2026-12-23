// Production context adapter replay; private fixtures are never app assets.
import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/scribble.dart';
import 'package:lightweight_notes/core/scribble_repeat.dart';

void main() {
  test('production adapter preserves frozen decisions with page clipping and budget', () {
    final input = jsonDecode(
      utf8.decode(
        gzip.decode(
          File(const String.fromEnvironment('ADAPTER_INPUT')).readAsBytesSync(),
        ),
      ),
    ) as Map;
    final output = File(const String.fromEnvironment('ADAPTER_OUTPUT'));
    expect(output.existsSync(), false);
    final source = File(
      const String.fromEnvironment(
        'ADAPTER_MODEL',
        defaultValue: 'assets/models/body_repeat_v1.json',
      ),
    ).readAsStringSync();
    final intent = ScribbleRepeatIntent.fromJson(source);
    final unified = const bool.fromEnvironment('ADAPTER_UNIFIED')
        ? ScribbleEraseRecognizer.fromJson(source)
        : null;
    const allModes = bool.fromEnvironment('ADAPTER_ALL_MODES');
    expect(!allModes || unified != null, true);
    final sourceModel = jsonDecode(source) as Map;
    if (unified != null) {
      expect(unified.available, true);
      expect(unified.modelKind, 'unified_forest');
    }
    final pages = <String, List<NoteObject>>{};
    final sourceIndices = <String, List<int>>{};
    for (final entry in (input['pages'] as Map).entries) {
      pages[entry.key] = [
        for (final b in entry.value['strokes'])
          NoteObject(
            id: b['object_id'],
            type: ObjectType.ink,
            width: 0,
            height: 0,
            locked: b['locked'],
            opacity: (b['opacity'] as num).toDouble(),
            points: [
              for (final p in b['points'])
                InkPoint((p[0] as num).toDouble(), (p[1] as num).toDouble()),
            ],
          ),
      ];
      sourceIndices[entry.key] = [
        for (final b in entry.value['strokes']) b['source_index'],
      ];
    }
    final rows = <Map<String, dynamic>>[];
    var sourceRows = 0;
    for (final row in input['rows']) {
      if (!row['runtime_eligible'] || row['population'] == 'diagnostic_p2') {
        continue;
      }
      sourceRows++;
      final points = [
        for (final p in row['points'])
          Offset((p[0] as num).toDouble(), (p[1] as num).toDouble()),
      ];
      final core = extractScribbleFeatures(points)!;
      final shape = [...core.values.take(5), core.covarianceRatio!];
      final objects = pages[row['page_key']]!;
      final indices = sourceIndices[row['page_key']]!;
      final p = input['pages'][row['page_key']];
      final prefix = row['prefix_count'] as int?;
      var queries = 0;
      Iterable<ScribbleRepeatPage> context() {
        queries++;
        return [
          ScribbleRepeatPage(
            clip: Rect.fromLTWH(
              0,
              0,
              (p['width'] as num).toDouble(),
              (p['height'] as num).toDouble(),
            ),
            objects: [
              for (var i = 0; i < objects.length; i++)
                if (prefix == null || indices[i] < prefix) objects[i],
            ],
          ),
        ];
      }

      for (final mode
          in allModes
              ? ScribbleSensitivity.values
              : [ScribbleSensitivity.standard]) {
        queries = 0;
        final timer = Stopwatch()..start();
        final result = unified?.classify(
          points,
          hasInkTargets: true,
          sensitivity: mode,
          repeatedBodyContext: context,
          hasOpposingInkContact: (_) =>
              throw StateError('Unified route must not query legacy votes'),
        );
        final score = unified == null
            ? intent.score(points, shape, context)
            : result!.isErase
            ? result.confidence
            : null;
        timer.stop();
        final expected =
            (row['expected_probability'] as num) >
            (unified == null
                ? intent.forest.threshold
                : (sourceModel['sensitivity_thresholds'][mode.name] as num));
        rows.add({
          'id': row['id'],
          'mode': mode.name,
          'population': row['population'],
          'triggered': score != null,
          'expected_triggered': expected,
          'score': score,
          'elapsed_us': timer.elapsedMicroseconds,
          'context_queries': queries,
        });
      }
    }
    final differences = rows
        .where((r) => r['triggered'] != r['expected_triggered'])
        .toList();
    output.writeAsBytesSync(
      gzip.encode(
        utf8.encode(
          jsonEncode({
            'schema': 'production_repeat_adapter_replay_v1',
            'unified': unified != null,
            'source_inputs': sourceRows,
            'max_work': 1000000,
            'rows': rows,
            'differences': differences,
          }),
        ),
      ),
    );
    print(
      'Production adapter ${rows.length} cases over $sourceRows inputs; ${differences.length} differences',
    );
    expect(differences, isEmpty);
  });
}
