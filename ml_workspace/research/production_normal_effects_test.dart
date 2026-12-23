// Frozen-classifier regression over every supplied source-order normal prefix.
import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/scribble.dart';
import 'package:lightweight_notes/core/scribble_eraser.dart';
import 'package:lightweight_notes/core/scribble_repeat.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('all normal source prefixes preserve their actual existing ink', () {
    final input = jsonDecode(
      utf8.decode(
        gzip.decode(
          File(const String.fromEnvironment('NORMAL_INPUT')).readAsBytesSync(),
        ),
      ),
    ) as Map;
    final output = File(const String.fromEnvironment('NORMAL_OUTPUT'));
    expect(output.existsSync(), false);
    final model = ScribbleEraseRecognizer.fromJson(
      File('assets/models/scribble_intent_v2.json').readAsStringSync(),
    );
    final triggered = <Map<String, dynamic>>[];
    var count = 0;
    for (final entry in input.entries) {
      final page = entry.value;
      final all = [for (final o in page['objects']) NoteObject.fromJson(o)];
      final before = jsonEncode([for (final o in all) o.toJson()]);
      for (final sample in page['samples']) {
        count++;
        final objects = all.take(sample['prefix'] as int).toList();
        final path = [
          for (final p in sample['pts']) Offset(p[0] * 1.0, p[1] * 1.0),
        ];
        final decision = model.classify(
          path,
          durationMs: sample['ms'] * 1.0,
          hasInkTargets: sample['stored_targets'],
          sensitivity: ScribbleSensitivity.standard,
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
        if (!decision.isErase) continue;
        final result = eraseScribbleInk(objects, path);
        triggered.add({
          'id': sample['id'],
          'page_key': entry.key,
          'prefix': objects.length,
          'actual_edit': result.changed,
          'aborted': result.aborted,
          'affected_strokes': result.affectedStrokes,
        });
      }
      expect(jsonEncode([for (final o in all) o.toJson()]), before);
    }
    output.writeAsStringSync(
      jsonEncode({
        'role': 'seen_source_executor_regression_not_independent_accuracy',
        'samples': count,
        'triggered': triggered,
      }),
    );
    print(
      'Normal prefixes: $count; triggers: ${triggered.length}; '
      'actual edits: ${triggered.where((o) => o['actual_edit'] == true).length}.',
    );
  }, timeout: const Timeout(Duration(minutes: 10)));
}
