// Offline effect labels, with the original source prefix and fixed executor.
// These are calibration diagnostics, never application inputs or scope truth.
import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/geometry.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/scribble.dart';
import 'package:lightweight_notes/core/scribble_eraser.dart';

void main() {
  test('measure executor effect for every normal source prefix', () {
    final source = const String.fromEnvironment('NORMAL_INPUT');
    final output = File(const String.fromEnvironment('NORMAL_OUTPUT'));
    expect(output.existsSync(), false);
    final fixture = jsonDecode(utf8.decode(gzip.decode(File(source).readAsBytesSync()))) as Map;
    final rows = <Map<String, dynamic>>[];
    final seen = <String>{};
    for (final entry in fixture.entries) {
      final page = entry.value;
      final objects = [for (final o in page['objects']) NoteObject.fromJson(o)];
      for (final sample in page['samples']) {
        final id = sample['id'] as String;
        expect(seen.add(id), true);
        final points = [for (final p in sample['pts']) Offset(p[0] * 1.0, p[1] * 1.0)];
        final prefix = objects.take(sample['prefix'] as int).toList();
        final bounds = points.isEmpty ? Rect.zero : boundsOfPoints(points).inflate(10);
        final targets = points.isNotEmpty && prefix.any((o) => o.type == ObjectType.ink &&
            !o.locked && objectBounds(o).overlaps(bounds));
        expect(targets, sample['stored_targets']);
        final eligible = targets && extractScribbleFeatures(points) != null;
        final result = eligible ? eraseScribbleInk(prefix, points) : null;
        rows.add({'id': id, 'page_key': entry.key, 'prefix_count': prefix.length,
          'eligible': eligible, 'would_edit': result?.changed ?? false,
          'aborted': result?.aborted ?? false,
          'affected_strokes': result?.affectedStrokes ?? 0});
        if (rows.length % 500 == 0) print('Normal prefix effect ${rows.length}/9823');
      }
    }
    expect(rows.length, 9823);
    output.writeAsStringSync(jsonEncode({'schema_version': 1,
      'role': 'fixed_executor_normal_prefix_effect_not_model_predictions',
      'source': source, 'population': 'all_original_9823_normal_strokes',
      'prefix_policy': 'before current stroke only', 'rows': rows,
      'would_edit': rows.where((r) => r['would_edit'] == true).length,
      'aborted': rows.where((r) => r['aborted'] == true).length}));
  }, timeout: const Timeout(Duration(minutes: 15)));
}
