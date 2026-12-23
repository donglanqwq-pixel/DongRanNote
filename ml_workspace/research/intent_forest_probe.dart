// Run with the Dart VM; these fixtures never enter application inference.
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'intent_forest.dart';

void main(List<String> args) {
  if (args.length != 3) {
    throw ArgumentError('forest.json vectors.json.gz output.json');
  }
  final output = File(args[2]);
  if (output.existsSync()) throw StateError('Use a fresh result path');
  final forest = ResearchIntentForest(
    jsonDecode(File(args[0]).readAsStringSync()),
  );
  final data = jsonDecode(
    utf8.decode(gzip.decode(File(args[1]).readAsBytesSync())),
  );
  if (data['role'] != 'numerical_parity_not_accuracy') {
    throw StateError('Wrong fixture role');
  }
  var count = 0, decisionDifferences = 0;
  var maxDifference = 0.0;
  final inference = <int>[], bounds = <int>[];
  for (final row in data['rows']) {
    final values = [
      for (final v in row['values']) v == null ? null : (v as num).toDouble(),
    ];
    final watch = Stopwatch()..start();
    final probability = forest.probability(values);
    watch.stop();
    inference.add(watch.elapsedMicroseconds);
    final expected = (row['expected_probability'] as num).toDouble();
    maxDifference = math.max(maxDifference, (expected - probability).abs());
    if ((probability > forest.threshold) != (expected > forest.threshold)) {
      decisionDifferences++;
    }
    watch.reset();
    watch.start();
    final bound = forest.intrinsicBounds(values.sublist(0, 6));
    watch.stop();
    bounds.add(watch.elapsedMicroseconds);
    if (probability < bound.lower - 1e-12 ||
        probability > bound.upper + 1e-12) {
      throw StateError(
        'Full-feature probability escaped intrinsic-only bounds: ${row['id']}',
      );
    }
    count++;
  }
  if (maxDifference > 1e-12 || decisionDifferences != 0) {
    throw StateError('Python/Dart forest parity failed: $maxDifference');
  }
  Map<String, dynamic> timing(List<int> values) {
    final sorted = [...values]..sort();
    return {
      'unit': 'microseconds',
      'p50': sorted[sorted.length ~/ 2],
      'p95': sorted[(.95 * (sorted.length - 1)).ceil()],
      'max': sorted.last,
    };
  }

  final result = {
    'role': data['role'],
    'vectors': count,
    'decision_differences': decisionDifferences,
    'max_probability_difference': maxDifference,
    'all_probabilities_within_intrinsic_bounds': true,
    'host_dart_vm_inference': timing(inference),
    'host_dart_vm_intrinsic_bounds': timing(bounds),
    'feature_extraction_and_device_acceptance': 'not included',
  };
  output.writeAsStringSync(jsonEncode(result));
  print(jsonEncode(result));
}
