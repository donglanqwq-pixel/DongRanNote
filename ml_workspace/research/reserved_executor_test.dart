// Offline instrumentation: run explicitly with OBSERVATIONS and REPLAY_OUTPUT.
// The input contains all original body objects, never purple-selected targets.
import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/geometry.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/scribble.dart';
import 'package:lightweight_notes/core/scribble_contact.dart';
import 'package:lightweight_notes/core/scribble_eraser.dart';

Map<String, dynamic> renderedGeometry(NoteObject object) {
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
    'points': [for (final point in points) [point.dx, point.dy]],
  };
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('reserved observations use the complete body and production executor', () {
    final input = File(const String.fromEnvironment('OBSERVATIONS'));
    final output = File(const String.fromEnvironment('REPLAY_OUTPUT'));
    expect(output.existsSync(), isFalse);
    final data = jsonDecode(
      utf8.decode(gzip.decode(input.readAsBytesSync())),
    ) as Map;
    expect(data['role'], 'reserved_test_only_no_fitting_or_calibration');
    final pages = {
      for (final entry in (data['pages'] as Map).entries)
        entry.key as String: [
          for (final object in entry.value['objects'])
            NoteObject.fromJson(Map<String, dynamic>.from(object as Map)),
        ],
    };
    final recognizer = ScribbleEraseRecognizer.load(
      File('assets/models/model_config.json').readAsStringSync(),
    );
    final originalGeometry = {
      for (final page in pages.entries)
        for (final object in page.value)
          '${page.key}:${object.id}': renderedGeometry(object),
    };
    final observations = <Map<String, dynamic>>[];
    for (final row in data['rows'] as List) {
      final pageKey = row['page_key'] as String;
      final objects = pages[pageKey]!;
      final page = data['pages'][pageKey];
      final points = [
        for (final point in row['points'])
          Offset((point[0] as num).toDouble(), (point[1] as num).toDouble()),
      ];
      final contact = ScribbleContactPage(
        clip: Rect.fromLTWH(0, 0, page['width'] * 1.0, page['height'] * 1.0),
        fragments: [points],
        objects: objects,
      );
      final classified = recognizer.classify(
        points,
        hasInkTargets: row['has_ink_targets'] as bool,
        hasOpposingInkContact: (axis) =>
            hasOpposingScribbleInkContact([contact], axis),
      );
      expect(classified.isErase, row['baseline_standard']['isErase'],
          reason: 'A changed runtime gate requires a fresh observation export');
      final before = jsonEncode([for (final object in objects) object.toJson()]);
      final watch = Stopwatch()..start();
      // Forced once to separate trigger failures from range failures. Consumers
      // apply their saved trigger decisions; this is not an unconditional delete.
      final result = eraseScribbleInk(objects, points);
      watch.stop();
      expect(jsonEncode([for (final object in objects) object.toJson()]), before,
          reason: 'Replay must not mutate the original document');
      final originalIds = {for (final object in objects) object.id};
      final descendants = <String, List<NoteObject>>{};
      String? parent;
      for (final object in result.objects) {
        // The production clipping contract keeps the old ID on its first
        // surviving piece and emits its other pieces immediately after it.
        if (originalIds.contains(object.id)) parent = object.id;
        expect(parent, isNotNull);
        descendants.putIfAbsent(parent!, () => []).add(object);
      }
      final outcomes = <Map<String, dynamic>>[];
      for (final object in objects) {
        final left = descendants[object.id] ?? [];
        final unchanged = left.length == 1 && identical(left.single, object);
        outcomes.add({
          'object_id': object.id,
          'geometry_key': '$pageKey:${object.id}',
          'status': left.isEmpty ? 'full' : unchanged ? 'unchanged' : 'partial',
          'remaining_count': left.length,
          'remaining_fragments': unchanged
              ? <dynamic>[]
              : [for (final piece in left) renderedGeometry(piece)],
        });
      }
      expect(outcomes.length, objects.length);
      observations.add({
        'id': row['id'],
        'group': row['group'],
        'page_key': pageKey,
        'baseline_triggered': classified.isErase,
        'baseline_reason': classified.reason,
        'forced_executor': true,
        'aborted': result.aborted,
        'changed': result.changed,
        'affected_strokes': result.affectedStrokes,
        'candidate_count': result.candidateCount,
        'executor_elapsed_us': watch.elapsedMicroseconds,
        'objects': outcomes,
      });
      if (observations.length % 20 == 0) {
        print('Production executor ${observations.length}/${data['rows'].length}');
      }
    }
    expect(observations.length, (data['rows'] as List).length);
    output.writeAsBytesSync(gzip.encode(utf8.encode(jsonEncode({
      'schema_version': 1,
      'unit': data['rows'][0]['unit'],
      'forced_executor': true,
      'candidate_universe': 'all_original_body_objects_on_the_page',
      'original_geometry': originalGeometry,
      'observations': observations,
    }))));
  }, timeout: const Timeout(Duration(minutes: 20)));
}
