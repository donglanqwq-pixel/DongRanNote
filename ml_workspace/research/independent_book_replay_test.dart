// Offline frozen inference and actual edits; no model fitting or tuning.
import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/geometry.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/scribble.dart';
import 'package:lightweight_notes/core/scribble_eraser.dart';
import 'package:lightweight_notes/core/scribble_repeat.dart';

Map read(String path) => jsonDecode(
  path.endsWith('.gz')
      ? utf8.decode(gzip.decode(File(path).readAsBytesSync()))
      : File(path).readAsStringSync(),
) as Map;

Map<String, dynamic> geometry(NoteObject object) {
  final points = [
    for (final sample in inkDisplaySamples(object))
      objectToPage(object, sample.point.offset),
  ];
  var length = 0.0;
  for (var i = 1; i < points.length; i++) {
    length += (points[i] - points[i - 1]).distance;
  }
  final bounds = objectBounds(object);
  return {
    'length': length,
    'bounds': [bounds.left, bounds.top, bounds.right, bounds.bottom],
    'points': [
      for (final p in points) [p.dx, p.dy],
    ],
  };
}

Map<String, List<NoteObject>> survivors(
  List<NoteObject> original,
  List<NoteObject> remaining,
) {
  final ids = {for (final object in original) object.id};
  final result = <String, List<NoteObject>>{};
  String? parent;
  for (final object in remaining) {
    if (ids.contains(object.id)) parent = object.id;
    expect(
      parent,
      isNotNull,
      reason: 'A split must retain its source identity',
    );
    result.putIfAbsent(parent!, () => []).add(object);
  }
  return result;
}

Map<String, dynamic> outcome(NoteObject original, List<NoteObject> left) {
  final unchanged = left.length == 1 && identical(left.single, original);
  return {
    'status': left.isEmpty
        ? 'full'
        : unchanged
        ? 'unchanged'
        : 'partial',
    'remaining_count': left.length,
    'remaining_fragments': unchanged ? [] : [for (final o in left) geometry(o)],
  };
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('held-out book uses frozen production decisions and source prefixes', () {
    const regression = bool.fromEnvironment('INDEPENDENT_REGRESSION');
    const inputPath = String.fromEnvironment('INDEPENDENT_INPUT');
    const outputPath = String.fromEnvironment('INDEPENDENT_OUTPUT');
    final preflight = read(
      const String.fromEnvironment('INDEPENDENT_PREFLIGHT'),
    );
    expect(preflight['independent_evaluation_ready'], true);
    expect(preflight['model_unchanged'], true);
    expect(preflight['core_source_unchanged'], true);
    expect(
      File(preflight['dataset']).resolveSymbolicLinksSync(),
      File(inputPath).resolveSymbolicLinksSync(),
    );
    expect(File(outputPath).existsSync(), false);
    final data = read(inputPath);
    expect(data['workflow']['stage'], 'adjusted');
    final modelSource = File('assets/models/scribble_intent_v2.json')
        .readAsStringSync();
    final model = ScribbleEraseRecognizer.fromJson(modelSource);
    expect(model.available, true);
    expect(model.modelKind, 'unified_forest');
    final pages = {
      for (final entry in (data['pages'] as Map).entries)
        entry.key as String: [
          for (final value in entry.value['objects'])
            NoteObject.fromJson(value),
        ],
    };
    final originals = {
      for (final entry in pages.entries)
        entry.key: jsonEncode([for (final o in entry.value) o.toJson()]),
    };
    final originalGeometry = {
      for (final entry in pages.entries)
        for (final object in entry.value)
          '${entry.key}:${object.id}': geometry(object),
    };
    ScribbleResult classify(
      List<Offset> path,
      double duration,
      List<NoteObject> objects,
      Map page,
    ) {
      final bounds = boundsOfPoints(path).inflate(10);
      return model.classify(
        path,
        durationMs: duration,
        sensitivity: ScribbleSensitivity.standard,
        hasInkTargets: objects.any(
          (o) =>
              o.type == ObjectType.ink &&
              !o.locked &&
              objectBounds(o).overlaps(bounds),
        ),
        repeatedBodyContext: () => [
          ScribbleRepeatPage(
            clip: Rect.fromLTWH(
              0,
              0,
              page['width'] * 1.0,
              page['height'] * 1.0,
            ),
            objects: objects,
          ),
        ],
      );
    }

    final units = <Map<String, dynamic>>[];
    for (final unit in data['units']) {
      expect(unit['fragments'], hasLength(1));
      expect(unit['joins'], isEmpty);
      final fragment = unit['fragments'][0];
      final pid = fragment['page_id'] as String;
      final objects = pages[pid]!;
      final path = [
        for (final p in fragment['points']) Offset(p[0] * 1.0, p[1] * 1.0),
      ];
      final clock = Stopwatch()..start();
      final decision = classify(
        path,
        fragment['ms'] * 1.0,
        objects,
        data['pages'][pid],
      );
      final inferenceMicros = clock.elapsedMicroseconds;
      clock.reset();
      final forced = eraseScribbleInk(objects, path);
      final eraseMicros = clock.elapsedMicroseconds;
      clock.stop();
      final forcedLeft = survivors(objects, forced.objects);
      final actualLeft = decision.isErase
          ? forcedLeft
          : {
              for (final o in objects) o.id: [o],
            };
      expect(jsonEncode([for (final o in objects) o.toJson()]), originals[pid]);
      units.add({
        for (final field in [
          'id',
          'group',
          'identity',
          'source_rows',
          'scope_state',
          'associations',
        ])
          field: unit[field],
        'gate_standard': decision.isErase,
        'decision_reason': decision.reason,
        'runtime_returned_value': decision.confidence,
        'runtime_value_kind':
            'bounded production return, not full forest probability',
        'inference_us_windows_test': inferenceMicros,
        'forced_erase_us_windows_test': eraseMicros,
        'forced_executor': true,
        'candidate_aborts': decision.isErase && forced.aborted ? 1 : 0,
        'baseline_aborts': forced.aborted ? 1 : 0,
        'actual_edit': decision.isErase && forced.changed,
        'objects': [
          for (final object in objects)
            {
              'object_id': object.id,
              'page_id': pid,
              'truth': 'unresolved',
              'reference': {},
              'geometry_key': '$pid:${object.id}',
              'baseline': outcome(object, forcedLeft[object.id] ?? []),
              'candidate': outcome(object, actualLeft[object.id] ?? []),
            },
        ],
      });
    }
    final normal = <Map<String, dynamic>>[];
    var normalCount = 0;
    for (final entry in pages.entries) {
      final page = data['pages'][entry.key];
      final all = entry.value;
      for (var index = 0; index < all.length; index++) {
        final current = all[index];
        if (current.type != ObjectType.ink || current.points.isEmpty) continue;
        normalCount++;
        final prefix = all.take(index).toList();
        final path = [
          for (final p in current.points) objectToPage(current, p.offset),
        ];
        final decision = classify(
          path,
          current.points.last.time - current.points.first.time,
          prefix,
          page,
        );
        if (!decision.isErase) continue;
        final result = eraseScribbleInk(prefix, path);
        normal.add({
          'page_id': entry.key,
          'object_id': current.id,
          'prefix': index,
          'reason': decision.reason,
          'actual_edit': result.changed,
          'aborted': result.aborted,
          'affected_strokes': result.affectedStrokes,
        });
      }
      expect(
        jsonEncode([for (final o in all) o.toJson()]),
        originals[entry.key],
      );
    }
    expect(
      File('assets/models/scribble_intent_v2.json').readAsStringSync(),
      modelSource,
    );
    File(outputPath).writeAsBytesSync(
      gzip.encode(
        utf8.encode(
          jsonEncode({
            'role': regression
                ? 'seen_book_executor_regression_classifier_frozen'
                : 'unseen_frozen_production_replay_no_training_or_tuning',
            'variant_meanings': {
              'baseline': 'forced range diagnostic only',
              'candidate': 'actual unified-model gated edit',
            },
            'original_geometry': originalGeometry,
            'units': units,
            'normal_source_prefixes': normalCount,
            'normal_triggered': normal,
            'source': data['source'],
          }),
        ),
      ),
    );
    print(
      'Held out: ${units.length} marked observations, $normalCount normal prefixes; '
      '${units.where((u) => u['gate_standard'] == true).length} marked triggers, '
      '${normal.length} normal triggers.',
    );
  }, timeout: const Timeout(Duration(minutes: 10)));
}
