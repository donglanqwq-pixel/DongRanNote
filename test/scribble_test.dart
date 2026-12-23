import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/scribble.dart';
import 'package:lightweight_notes/core/viewport.dart';

List<Offset> zigzag() =>
    List.generate(15, (i) => Offset(i.isEven ? 0 : 100, i * 2.0));

void main() {
  late String model;
  late ScribbleEraseRecognizer recognizer;
  setUp(() {
    model = File('assets/models/model_config.json').readAsStringSync();
    recognizer = ScribbleEraseRecognizer.fromJson(model);
  });
  test('dense repeated crossings recognized independent of orientation', () {
    expect(recognizer.available, true);
    final base = recognizer.classify(zigzag());
    expect(base.isErase, true, reason: '${base.features?.toJson()}');
    for (var degrees = 0; degrees < 360; degrees += 11) {
      final path = zigzag()
          .map(
            (p) =>
                rotateOffset(p, degrees * math.pi / 180) +
                const Offset(412, 531),
          )
          .toList();
      final result = recognizer.classify(path);
      expect(
        result.isErase,
        true,
        reason: 'rotation=$degrees ${result.features?.toJson()}',
      );
      expect(result.confidence, closeTo(base.confidence, 1e-10));
    }
  });
  test('short and long identical paths agree in every sensitivity mode', () {
    final paths = [
      zigzag(),
      List.generate(100, (i) => Offset(i * 1.0, i * 1.0)),
      zigzag().map((p) => p / 50).toList(),
    ];
    for (final sensitivity in ScribbleSensitivity.values) {
      for (var i = 0; i < paths.length; i++) {
        final short = recognizer.classify(
          paths[i],
          durationMs: 500,
          sensitivity: sensitivity,
        );
        expect(short.isErase, i == 0);
        for (final duration in [0.0, 7000.0, 7001.0, 60000.0, 3600000.0]) {
          final long = recognizer.classify(
            paths[i],
            durationMs: duration,
            sensitivity: sensitivity,
          );
          expect(long.isErase, short.isErase);
          expect(long.confidence, short.confidence);
          expect(long.reason, short.reason);
          expect(long.features!.durationMs, duration);
        }
      }
    }
    expect(jsonDecode(model)['limits'], isNot(contains('max_duration_ms')));
  });
  test('invalid durations still retain ink', () {
    for (final duration in [-1.0, double.nan, double.infinity]) {
      for (final sensitivity in ScribbleSensitivity.values) {
        final result = recognizer.classify(
          zigzag(),
          durationMs: duration,
          sensitivity: sensitivity,
        );
        expect(result.isErase, isFalse);
        expect(result.reason, 'insufficient_path');
      }
    }
  });
  test('single diagonal, rectangle, circle, handwriting waves remain ink', () {
    final cases = [
      List.generate(100, (i) => Offset(i * 1.0, i * 1.0)),
      const [
        Offset(0, 0),
        Offset(100, 0),
        Offset(100, 100),
        Offset(0, 100),
        Offset(0, 0),
      ],
      List.generate(
        100,
        (i) => Offset(
          100 * math.cos(i * math.pi * 2 / 99),
          100 * math.sin(i * math.pi * 2 / 99),
        ),
      ),
      List.generate(200, (i) => Offset(i * 2.0, 20 * math.sin(i / 7))),
      const [Offset(0, 0), Offset(0, 100), Offset(100, 100), Offset(100, 0)],
    ];
    for (final path in cases) {
      expect(recognizer.classify(path).isErase, false);
    }
  });
  test(
    'no target, tiny jitter, insufficient data and invalid values never erase',
    () {
      expect(
        recognizer.classify(zigzag(), hasInkTargets: false).isErase,
        false,
      );
      expect(
        recognizer.classify(zigzag().map((p) => p / 50).toList()).isErase,
        false,
      );
      expect(recognizer.classify([Offset.zero]).isErase, false);
      expect(
        recognizer.classify([
          Offset.zero,
          const Offset(double.nan, 1),
          const Offset(2, 3),
          const Offset(4, 5),
        ]).isErase,
        false,
      );
    },
  );
  test('missing, corrupt, wrong-version and malformed models fail closed', () {
    final unsafe = jsonDecode(model) as Map<String, dynamic>;
    (unsafe['limits'] as Map<String, dynamic>)['min_reversals'] = 0;
    for (final bad in [
      '',
      '{}',
      'not json',
      model.replaceFirst('"version": 1', '"version": 2'),
      jsonEncode(unsafe),
    ]) {
      final r = ScribbleEraseRecognizer.fromJson(bad);
      expect(r.available, false);
      expect(r.classify(zigzag()).isErase, false);
    }
    expect(
      ScribbleEraseRecognizer.disabled().classify(zigzag()).isErase,
      false,
    );
  });
  test(
    'classifier result cannot mutate input and feature order is explicit',
    () {
      final path = zigzag();
      final original = List<Offset>.of(path);
      final r = recognizer.classify(path);
      expect(path, original);
      expect(r.features!.toJson().keys, scribbleFeatureNames);
      expect(
        jsonDecode(model)['validation']['human_handwriting_evaluated'],
        false,
      );
    },
  );
  test('resampling keeps a dense path equivalent at multiple sample rates', () {
    final sparse = zigzag();
    final dense = <Offset>[];
    for (var i = 1; i < sparse.length; i++) {
      for (var j = 0; j < 10; j++) {
        dense.add(Offset.lerp(sparse[i - 1], sparse[i], j / 10)!);
      }
    }
    dense.add(sparse.last);
    final a = extractScribbleFeatures(sparse)!;
    final b = extractScribbleFeatures(dense)!;
    for (var i = 0; i < a.values.length; i++) {
      expect(a.values[i], closeTo(b.values[i], 1e-8));
    }
  });
  test(
    'derived covariance preserves legacy construction and serialized schema',
    () {
      const legacy = ScribbleFeatures([1, 4, .5, .2, 2, 100, 300]);
      expect(legacy.covarianceRatio, isNull);
      expect(legacy.values.length, 7);
      expect(legacy.toJson().keys, scribbleFeatureNames);
      final source = zigzag();
      final original = extractScribbleFeatures(source)!;
      expect(original.covarianceRatio, inInclusiveRange(0, 1));
      final moved = extractScribbleFeatures([
        for (final p in source)
          rotateOffset(p * 7, .73) + const Offset(431, -72),
      ])!;
      expect(moved.covarianceRatio, closeTo(original.covarianceRatio!, 1e-10));
      expect(original.toJson().keys, scribbleFeatureNames);
      expect(original.toJson().length, 7);
    },
  );
  test(
    'Python training preprocessing and Dart inference have feature parity',
    () {
      final fixtures = jsonDecode(
        File('test/scribble_feature_parity.json').readAsStringSync(),
      ) as List;
      for (final fixture in fixtures) {
        final points = (fixture['points'] as List)
            .map(
              (p) => Offset((p[0] as num).toDouble(), (p[1] as num).toDouble()),
            )
            .toList();
        final actual = extractScribbleFeatures(points)!.values;
        final expected = fixture['features'] as List;
        for (var i = 0; i < actual.length; i++) {
          expect(
            actual[i],
            closeTo((expected[i] as num).toDouble(), 1e-7),
            reason: '${fixture['name']} / ${scribbleFeatureNames[i]}',
          );
        }
      }
    },
  );
}
