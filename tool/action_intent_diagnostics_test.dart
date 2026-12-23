// Private source paths are supplied at invocation; no dataset is embedded.
import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/geometry.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/scribble.dart';
import 'package:lightweight_notes/core/scribble_contact.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('capture complete observed action intent evidence', () {
    const input = String.fromEnvironment('ACTION_INPUT');
    const output = String.fromEnvironment('ACTION_OUTPUT');
    expect(File(output).existsSync(), isFalse);
    final data = jsonDecode(
      utf8.decode(gzip.decode(File(input).readAsBytesSync())),
    );
    expect(data['workflow']['stage'], 'adjusted');
    final model = ScribbleEraseRecognizer.load(
      File('assets/models/model_config.json').readAsStringSync(),
    );
    final rows = <Map<String, dynamic>>[];
    for (final unit in data['units']) {
      if (unit['fragments'].length != 1 ||
          (unit['joins'] as List).any((j) => j['state'] == 'unobserved_gap')) {
        rows.add({'action': unit['id'], 'status': 'incomplete_observed_path'});
        continue;
      }
      final f = unit['fragments'].single;
      final page = data['pages'][f['page_id']];
      final points = [
        for (final p in f['points']) Offset(p[0] * 1.0, p[1] * 1.0),
      ];
      final duration = (f['ms'] as num).toDouble();
      final objects = [for (final o in page['objects']) NoteObject.fromJson(o)];
      final bounds = points.isEmpty
          ? Rect.zero
          : boundsOfPoints(points).inflate(10);
      final hasRuntimeTargets =
          points.isNotEmpty &&
          objects.any(
            (o) =>
                o.type == ObjectType.ink &&
                !o.locked &&
                objectBounds(o).overlaps(bounds),
          );
      final features = extractScribbleFeatures(points, durationMs: duration);
      final sweep = features == null
          ? null
          : extractCoherentScribbleSweep(points, features);
      bool contact(Offset axis) => hasOpposingScribbleInkContact([
        ScribbleContactPage(
          clip: Rect.fromLTWH(0, 0, page['width'] * 1.0, page['height'] * 1.0),
          fragments: [points],
          objects: objects,
        ),
      ], axis);
      final result = model.classify(
        points,
        durationMs: duration,
        hasInkTargets: f['target'],
        hasOpposingInkContact: contact,
      );
      final runtimeResult = hasRuntimeTargets == f['target']
          ? result
          : model.classify(
              points,
              durationMs: duration,
              hasInkTargets: hasRuntimeTargets,
              hasOpposingInkContact: contact,
            );
      rows.add({
        'action': unit['id'],
        'source_rows': unit['source_rows'],
        'status': 'complete_observed_path',
        'is_erase': result.isErase,
        'runtime_target': hasRuntimeTargets,
        'runtime_is_erase': runtimeResult.isErase,
        'runtime_reason': runtimeResult.reason,
        'reason': result.reason,
        'features': features?.toJson(),
        'sweep': sweep == null
            ? null
            : {
                'axis': [sweep.axis.dx, sweep.axis.dy],
                'concentration': sweep.concentration,
                'reversals': sweep.reversals,
                'opposing_contact': contact(sweep.axis),
              },
      });
    }
    File(output).writeAsStringSync(jsonEncode({'actions': rows}));
  });
}
