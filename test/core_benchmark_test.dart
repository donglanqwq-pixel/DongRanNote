import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/geometry.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';

void main() {
  test('record core geometry hotspot benchmark with correctness oracle', () {
    final random = math.Random(1427);
    final objects = List.generate(
      5000,
      (i) => createInkStroke(
        List.generate(
          64,
          (j) => InkPoint(
            j * 0.8 + (i % 100) * 80,
            (i ~/ 100) * 35 + math.sin(j * 0.23) * 4,
            pressure: 0.2 + (j % 10) * 0.07,
            time: j * 4,
          ),
        ),
        const BrushPreset(kind: BrushKind.fountain),
        id: 'bench_$i',
      ),
    );
    final index = SpatialIndex();
    final timer = Stopwatch()..start();
    index.rebuild(objects);
    timer.stop();
    final buildUs = timer.elapsedMicroseconds;
    final indexed = <int>[], exhaustive = <int>[];
    var totalCandidates = 0;
    for (var i = 0; i < 110; i++) {
      final region = Rect.fromLTWH(
        random.nextDouble() * 7900,
        random.nextDouble() * 1700,
        60,
        40,
      );
      timer
        ..reset()
        ..start();
      final actual = index.query(region);
      timer.stop();
      final queryUs = timer.elapsedMicroseconds;
      timer
        ..reset()
        ..start();
      final expected = objects
          .where(
            (o) =>
                objectBounds(o).overlaps(region) ||
                region.contains(objectBounds(o).center),
          )
          .map((o) => o.id)
          .toSet();
      timer.stop();
      expect(actual, expected);
      if (i >= 10) {
        indexed.add(queryUs);
        exhaustive.add(timer.elapsedMicroseconds);
        totalCandidates += actual.length;
      }
    }
    indexed.sort();
    exhaustive.sort();
    timer
      ..reset()
      ..start();
    final erased = eraseInkObjects(
      objects,
      [const Offset(3500, 700), const Offset(3570, 720)],
      radius: 8,
      index: index,
    );
    timer.stop();
    final clippedUs = timer.elapsedMicroseconds;
    timer
      ..reset()
      ..start();
    final transformed = List.generate(
      1000,
      (i) => objects.first.copyWith(position: Offset(i * 1.0, i * 1.0)),
    );
    timer.stop();
    expect(
      transformed.every((o) => identical(o.points, objects.first.points)),
      isTrue,
    );
    // Measurements are emitted rather than gated by machine-dependent timing.
    // ignore: avoid_print
    print(
      'CORE_BENCHMARK ${jsonEncode({'runtime': 'flutter_test debug/JIT; synthetic geometry, not device latency', 'strokes': objects.length, 'samplesPerStroke': 64, 'indexBuildUs': buildUs, 'indexedQueryMedianUs': indexed[50], 'indexedQueryP95Us': indexed[95], 'exhaustiveQueryMedianUs': exhaustive[50], 'exhaustiveQueryP95Us': exhaustive[95], 'averageCandidates': totalCandidates / 100, 'partialEraseUs': clippedUs, 'partialEraseCandidates': erased.candidateCount, 'affectedStrokes': erased.affectedStrokes, 'transform1000Us': timer.elapsedMicroseconds, 'sampleArraysCopiedByTransforms': 0})}',
    );
  });
}
