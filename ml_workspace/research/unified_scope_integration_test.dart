// Join the real shipped model and current range on every changed scene.
import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/scribble.dart';
import 'package:lightweight_notes/core/scribble_repeat.dart';
import 'package:lightweight_notes/core/scribble_eraser.dart';

void main() {
  test('shipping unified model and source range preserve the changed real scenes', () {
    final root = const String.fromEnvironment('SCOPE_ROOT');
    const candidate = String.fromEnvironment(
      'SCOPE_CANDIDATE',
      defaultValue: 'local-envelope-candidate-v6',
    );
    const kind = String.fromEnvironment('SCOPE_KIND', defaultValue: 'new');
    final inputPath = kind == 'old'
        ? 'ml_workspace/datasets/processed/erase-intent-v3/action-normalization-20261118/adjusted-actions-v1.json.gz'
        : '$root/reserved-range-audit-v1/fixture.json.gz';
    final input = jsonDecode(
      utf8.decode(gzip.decode(File(inputPath).readAsBytesSync())),
    );
    final delta = jsonDecode(
      File('$root/$candidate/$kind-delta.json').readAsStringSync(),
    );
    final receipt = jsonDecode(
      utf8.decode(
        gzip.decode(
          File('$root/$candidate/$kind-replay.json.gz').readAsBytesSync(),
        ),
      ),
    );
    final output = File(const String.fromEnvironment('SCOPE_OUTPUT'));
    expect(output.existsSync(), false);
    final model = ScribbleEraseRecognizer.fromJson(
      File('assets/models/scribble_intent_v2.json').readAsStringSync(),
    );
    final rows = <Map<String, dynamic>>[];
    for (final id in {for (final r in delta['changes']) r['unit']}) {
      final unit = (input['units'] as List).singleWhere((u) => u['id'] == id);
      expect(unit['fragments'], hasLength(1));
      final fragment = unit['fragments'][0],
          page = input['pages'][unit['fragments'][0]['page_id']];
      final objects = [for (final j in page['objects']) NoteObject.fromJson(j)];
      final before = jsonEncode([for (final o in objects) o.toJson()]);
      final path = [
        for (final p in fragment['points']) Offset(p[0] * 1.0, p[1] * 1.0),
      ];
      final decision = model.classify(
        path,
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
      expect(decision.isErase, true);
      expect(decision.reason, 'unified_intent');
      final result = eraseScribbleInk(objects, path);
      expect(result.aborted, false);
      final expected = (receipt['units'] as List).singleWhere(
        (u) => u['id'] == id,
      );
      final originalIds = {for (final o in objects) o.id};
      final surviving = <String, List<NoteObject>>{};
      String? parent;
      for (final o in result.objects) {
        if (originalIds.contains(o.id)) parent = o.id;
        expect(parent, isNotNull);
        surviving.putIfAbsent(parent!, () => []).add(o);
      }
      for (final row in expected['objects']) {
        final original = objects.singleWhere((o) => o.id == row['object_id']);
        final left = surviving[original.id] ?? [];
        final actual = left.isEmpty
            ? 'full'
            : left.length == 1 && identical(left.single, original)
            ? 'unchanged'
            : 'partial';
        expect(actual, row['candidate']['status']);
      }
      for (final change in delta['changes']) {
        if (change['unit'] != id) continue;
        if (change['after'] == 'full') {
          expect(surviving[change['object_id']] ?? [], isEmpty);
        } else if (change['after'] == 'unchanged') {
          expect(
            surviving[change['object_id']]!.single,
            same(objects.singleWhere((o) => o.id == change['object_id'])),
          );
        } else {
          fail(
            'The changed-scene integration requires an explicit partial geometry assertion',
          );
        }
      }
      expect(jsonEncode([for (final o in objects) o.toJson()]), before);
      rows.add({
        'unit': id,
        'model_reason': decision.reason,
        'affected_strokes': result.affectedStrokes,
        'body_outcomes_checked': objects.length,
        'targets_completed': (delta['changes'] as List)
            .where((c) => c['unit'] == id && c['after'] == 'full')
            .length,
        'protected_restored': (delta['changes'] as List)
            .where((c) => c['unit'] == id && c['after'] == 'unchanged')
            .length,
        'aborted': false,
      });
    }
    output.writeAsStringSync(
      jsonEncode({
        'role':
            'real_model_plus_current_executor_source_integration_not_accuracy',
        'kind': kind,
        'rows': rows,
      }),
    );
  });
}
