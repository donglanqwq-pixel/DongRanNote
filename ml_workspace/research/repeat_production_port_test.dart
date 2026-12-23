// Explicit numerical/cost probe; source fixtures stay in the private dataset.
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/scribble.dart';
import 'package:lightweight_notes/core/scribble_range/member_geometry.dart';

import 'package:lightweight_notes/core/scribble_repeat_geometry.dart';
import 'package:lightweight_notes/core/scribble_repeat_forest.dart';

List<Offset> _points(List values) => [
  for (final p in values)
    Offset((p[0] as num).toDouble(), (p[1] as num).toDouble()),
];
Rect _bounds(List<Offset> p) {
  var left = p.first.dx, right = left, top = p.first.dy, bottom = top;
  for (final q in p.skip(1)) {
    left = math.min(left, q.dx);
    right = math.max(right, q.dx);
    top = math.min(top, q.dy);
    bottom = math.max(bottom, q.dy);
  }
  return Rect.fromLTRB(left, top, right, bottom);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('raw native repeated-body features preserve Python vectors and frozen decisions', () {
    final output = File(const String.fromEnvironment('REPEAT_OUTPUT'));
    expect(output.existsSync(), false);
    final fixture = jsonDecode(
      utf8.decode(
        gzip.decode(
          File(const String.fromEnvironment('REPEAT_INPUT')).readAsBytesSync(),
        ),
      ),
    ) as Map;
    expect(fixture['schema'], 'repeat_native_parity_v1');
    final forest = ScribbleRepeatForest(
      jsonDecode(
        File(const String.fromEnvironment('FOREST_INPUT')).readAsStringSync(),
      ),
    );
    final pages = fixture['pages'] as Map;
    final prepared = <String, PreparedRepeatBody>{};
    final records = <Map<String, dynamic>>[], errors = <Map<String, dynamic>>[];
    final maxFeatureDifference = List<double>.filled(12, 0);
    var probabilityDifference = 0.0, decisionDifferences = 0, maxWork = 0;
    const limit = int.fromEnvironment('REPEAT_LIMIT', defaultValue: 0);
    for (final row in fixture['rows']) {
      if (limit > 0 && records.length >= limit) break;
      final budget = GeometryWorkBudget(limit: 100000000);
      final actual = List<double?>.filled(12, null);
      final watch = Stopwatch()..start();
      String? nativeMissing;
      var neighbors = 0, contextNeeded = false;
      if (row['points'] != null) {
        final points = _points(row['points']);
        final core = extractScribbleFeatures(points);
        if (core != null) {
          for (var i = 0; i < 5; i++) {
            actual[i] = core.values[i];
          }
        }
        actual[5] = core?.covarianceRatio;
        final bound = forest.intrinsicBounds(actual.sublist(0, 6));
        contextNeeded =
            row['runtime_eligible'] && bound.upper > forest.threshold - 1e-12;
        if (row['resolved'] && points.isNotEmpty) {
          final rawBounds = _bounds(points);
          final bounds = rawBounds.width == 0 && rawBounds.height == 0
              ? rawBounds.inflate(1)
              : rawBounds;
          final bodies = <PreparedRepeatBody>[];
          try {
            for (final body in pages[row['page_key']]['strokes']) {
              budget.take(1);
              if (row['prefix_count'] != null &&
                  body['source_index'] >= row['prefix_count']) {
                continue;
              }
              if (body['locked'] || body['opacity'] <= 0) continue;
              final b = body['bounds'];
              if (b[0] > bounds.right ||
                  b[2] < bounds.left ||
                  b[1] > bounds.bottom ||
                  b[3] < bounds.top) {
                continue;
              }
              neighbors++;
              final key = '${row['page_key']}:${body['source_index']}';
              final cached = prepared[key];
              if (cached == null) {
                final value = prepareRepeatBody(
                  _points(body['points']),
                  budget,
                );
                prepared[key] = value;
                bodies.add(value);
              } else {
                bodies.add(cached.reuse(budget));
              }
            }
            final values = extractRepeatFeatures(points, bodies, budget);
            if (values == null) {
              nativeMissing = 'invalid_or_collapsed_gesture';
            } else {
              for (var i = 0; i < 6; i++) {
                actual[6 + i] = values[i];
              }
            }
          } on FormatException catch (error) {
            nativeMissing = error.message;
          }
        } else {
          nativeMissing = 'unresolved_context';
        }
      } else {
        nativeMissing = 'unobserved_discontinuous_motion';
      }
      watch.stop();
      maxWork = math.max(maxWork, budget.used);
      final expected = row['expected_values'] as List;
      final differences = <int>[];
      for (var i = 0; i < 12; i++) {
        final x = actual[i], y = (expected[i] as num?)?.toDouble();
        if (x == null || y == null) {
          if (x != y) differences.add(i);
        } else {
          final difference = (x - y).abs();
          maxFeatureDifference[i] = math.max(
            maxFeatureDifference[i],
            difference,
          );
          if (difference > 1e-7 * math.max(1, y.abs())) differences.add(i);
        }
      }
      final probability = forest.probability(actual);
      final expectedProbability = (row['expected_probability'] as num)
          .toDouble();
      probabilityDifference = math.max(
        probabilityDifference,
        (probability - expectedProbability).abs(),
      );
      final mismatch =
          (probability > forest.threshold) !=
          (expectedProbability > forest.threshold);
      if (mismatch) decisionDifferences++;
      if (differences.isNotEmpty || mismatch) {
        errors.add({
          'id': row['id'],
          'different_columns': differences,
          'expected': expected,
          'actual': actual,
          'native_missing': nativeMissing,
          'python_missing': row['python_missing_reason'],
          'probability': probability,
          'expected_probability': expectedProbability,
        });
      }
      final float32Differences = <int>[];
      for (var i = 0; i < 12; i++) {
        if (actual[i] != null && expected[i] != null) {
          final cast = Float32List.fromList([
            actual[i]!,
            (expected[i] as num).toDouble(),
          ]);
          if (cast[0] != cast[1]) float32Differences.add(i);
        }
      }
      records.add({
        'id': row['id'],
        'population': row['population'],
        'neighbors': neighbors,
        'elapsed_us': watch.elapsedMicroseconds,
        'work': budget.used,
        'context_needed': contextNeeded,
        'probability': probability,
        'values': actual,
        'float32_different_columns': float32Differences,
        'native_missing': nativeMissing,
      });
      if (records.length % 250 == 0) {
        print(
          'Native repeat parity ${records.length}/${fixture['rows'].length}; mismatches ${errors.length}',
        );
      }
    }
    final result = {
      'schema_version': 1,
      'role': 'numerical_parity_not_accuracy',
      'rows': records.length,
      'total_fixture_rows': fixture['rows'].length,
      'complete': records.length == fixture['rows'].length,
      'feature_max_abs_difference': maxFeatureDifference,
      'probability_max_abs_difference': probabilityDifference,
      'decision_differences': decisionDifferences,
      'max_work': maxWork,
      'errors': errors,
      'records': records,
    };
    output.writeAsBytesSync(gzip.encode(utf8.encode(jsonEncode(result))));
    print({
      'rows': records.length,
      'errors': errors.length,
      'decision_differences': decisionDifferences,
      'max_work': maxWork,
      'feature_max_abs_difference': maxFeatureDifference,
      'probability_max_abs_difference': probabilityDifference,
    });
    expect(
      errors,
      isEmpty,
      reason: 'Numerical or feature-source mismatch requires investigation before native integration.',
    );
  }, timeout: const Timeout(Duration(minutes: 30)));
}
