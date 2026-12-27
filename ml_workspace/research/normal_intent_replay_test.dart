// Explicit offline entry point; normal context is the source prefix only.
import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/geometry.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/scribble.dart';
import 'package:lightweight_notes/core/scribble_contact.dart';
import 'package:lightweight_notes/core/scribble_eraser.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('fixed intent decisions are replayed on normal-writing source prefixes', () {
    final fixture = jsonDecode(utf8.decode(gzip.decode(
      File(const String.fromEnvironment('NORMAL_INPUT')).readAsBytesSync(),
    ))) as Map;
    final decisions = jsonDecode(
      File(const String.fromEnvironment('NORMAL_DECISIONS')).readAsStringSync(),
    ) as Map;
    expect(decisions['role'], 'saved_source_excluded_predictions_no_refitting');
    final output = File(const String.fromEnvironment('NORMAL_OUTPUT'));
    expect(output.existsSync(), isFalse);
    final recognizer = ScribbleEraseRecognizer.load(
      File('assets/models/model_config.json').readAsStringSync(),
    );
    final modelHits = {
      for (final entry in (decisions['models'] as Map).entries)
        entry.key as String: Set<String>.from(entry.value as List),
    };
    final totals = <String, int>{};
    void count(String key) => totals.update(key, (value) => value + 1, ifAbsent: () => 1);
    final cases = <Map<String, dynamic>>[];
    final seen = <String>{};
    for (final entry in fixture.entries) {
      final page = entry.value;
      final objects = [for (final object in page['objects']) NoteObject.fromJson(object)];
      final clip = Rect.fromLTWH(0, 0, page['width'] * 1.0, page['height'] * 1.0);
      for (final sample in page['samples']) {
        final id = sample['id'] as String;
        expect(seen.add(id), isTrue);
        count('samples');
        final points = [for (final point in sample['pts']) Offset(point[0] * 1.0, point[1] * 1.0)];
        final prefix = objects.take(sample['prefix'] as int).toList();
        final bounds = points.isEmpty ? Rect.zero : boundsOfPoints(points).inflate(10);
        final target = points.isNotEmpty && prefix.any(
          (object) => object.type == ObjectType.ink && !object.locked && objectBounds(object).overlaps(bounds),
        );
        if (target != sample['stored_targets']) count('target_flag_differences');
        final contact = ScribbleContactPage(clip: clip, fragments: [points], objects: prefix);
        final stock = recognizer.classify(points, hasInkTargets: target,
          durationMs: sample['ms'] * 1.0, sensitivity: ScribbleSensitivity.standard,
          hasOpposingInkContact: (axis) => hasOpposingScribbleInkContact([contact], axis)).isErase;
        final routes = <String, bool>{'stock': stock};
        for (final model in modelHits.entries) {
          final hit = model.value.contains(id);
          if (hit) expect(target, isTrue, reason: 'Cached model gate must match the live source prefix');
          routes[model.key] = hit;
          routes['stock_or_${model.key}'] = stock || hit;
        }
        for (final route in routes.entries) {
          if (route.value) count('${route.key}:triggers');
          if (route.value && !stock) count('${route.key}:new_triggers');
          if (!route.value && stock) count('${route.key}:lost_stock_triggers');
        }
        if (!routes.values.any((hit) => hit)) continue;
        final before = jsonEncode([for (final object in prefix) object.toJson()]);
        final result = eraseScribbleInk(prefix, points);
        expect(jsonEncode([for (final object in prefix) object.toJson()]), before);
        final routesChanged = <String, bool>{};
        for (final route in routes.entries) {
          routesChanged[route.key] = route.value && result.changed;
          if (routesChanged[route.key]!) count('${route.key}:actual_edits');
          if (route.value && result.aborted) count('${route.key}:aborted');
        }
        cases.add({'id': id, 'page_key': entry.key, 'prefix_count': prefix.length,
          'routes': routes, 'forced_executor_changed': result.changed,
          'affected_strokes': result.affectedStrokes, 'aborted': result.aborted,
          'actual_edits': routesChanged});
      }
    }
    expect(seen.length, decisions['normal_count']);
    for (final hits in modelHits.values) {
      expect(hits.difference(seen), isEmpty);
    }
    output.writeAsStringSync(jsonEncode({'schema_version': 1,
      'role': decisions['role'], 'context': 'objects before the current stroke only',
      'totals': totals, 'triggered': cases}));
    print(totals);
  }, timeout: const Timeout(Duration(minutes: 5)));
}
