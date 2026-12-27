// Exact bounds/cost comparison against the retained exhaustive research reader.
import 'dart:convert';
import 'dart:io';

import 'package:lightweight_notes/core/scribble_repeat_forest.dart';
import 'intent_forest.dart';

void main(List<String> args) {
  final output = File(args[2]);
  if (output.existsSync()) throw StateError('Use a fresh result path');
  final source = jsonDecode(File(args[0]).readAsStringSync());
  if (source['schema'] != 'scribble_body_repeat_forest_v1') {
    throw const FormatException('Expected the application forest resource');
  }
  // Only the two readers' envelope tags differ; every tree/value stays exact.
  final previous = ResearchIntentForest({
    ...source as Map<String, dynamic>,
    'schema': 'research_body_repeat_forest_v1',
  });
  final current = ScribbleRepeatForest(source);
  final fixture = jsonDecode(
    utf8.decode(gzip.decode(File(args[1]).readAsBytesSync())),
  );
  var differences = 0;
  final rows = <Map<String, dynamic>>[];
  for (final row in fixture['rows']) {
    final values = [
      for (final v in (row['values'] as List).take(6))
        v == null ? null : (v as num).toDouble(),
    ];
    final old = previous.intrinsicBounds(values);
    final next = current.intrinsicBounds(values);
    if (old.lower != next.lower || old.upper != next.upper) differences++;
    // Reverse ordering between inputs; model loading and feature decoding are
    // not timed. Both compute the same two exact bounds.
    final elapsed = <String, int>{};
    for (final name
        in rows.length.isEven
            ? ['previous', 'current']
            : ['current', 'previous']) {
      final timer = Stopwatch()..start();
      if (name == 'previous') {
        previous.intrinsicBounds(values);
      } else {
        current.intrinsicBounds(values);
      }
      timer.stop();
      elapsed[name] = timer.elapsedMicroseconds;
    }
    rows.add({'id': row['id'], ...elapsed});
  }
  output.writeAsBytesSync(
    gzip.encode(
      utf8.encode(
        jsonEncode({
          'vectors': rows.length,
          'exact_bound_differences': differences,
          'role': 'same_forest_intrinsic_bound_equivalence_not_accuracy',
          'rows': rows,
        }),
      ),
    ),
  );
  if (differences != 0) throw StateError('Bounds changed');
  print('${rows.length} exact intrinsic bounds, $differences differences');
}
