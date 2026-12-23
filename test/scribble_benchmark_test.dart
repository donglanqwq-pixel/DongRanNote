import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/scribble.dart';

void main() {
  test('classifier bounded-work benchmark with 1401 input samples', () {
    final recognizer = ScribbleEraseRecognizer.fromJson(
      File('assets/models/model_config.json').readAsStringSync(),
    );
    final path = <Offset>[];
    for (var leg = 0; leg < 14; leg++) {
      for (var j = 0; j < 100; j++) {
        final t = j / 100;
        path.add(Offset(leg.isEven ? t * 100 : (1 - t) * 100, (leg + t) * 2));
      }
    }
    path.add(const Offset(0, 28));
    for (var i = 0; i < 50; i++) {
      recognizer.classify(path);
    }
    final timings = <int>[];
    for (var i = 0; i < 300; i++) {
      final timer = Stopwatch()..start();
      final result = recognizer.classify(path);
      timer.stop();
      expect(result.isErase, true);
      timings.add(timer.elapsedMicroseconds);
    }
    timings.sort();
    // Host measurements are evidence, not a flaky timing assertion or iPad SLA.
    // ignore: avoid_print
    print(
      'SCRIBBLE_BENCHMARK ${jsonEncode({
        'environment': 'Flutter test host VM; not iPad or end-to-display latency',
        'input_points': path.length,
        'resampled_points': 96,
        'iterations': timings.length,
        'microseconds': {'p50': timings[150], 'p95': timings[285], 'p99': timings[297], 'max': timings.last},
      })}',
    );
  });
}
