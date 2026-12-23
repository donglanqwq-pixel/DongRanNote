import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/scribble.dart';
import 'package:lightweight_notes/core/viewport.dart';

void main() {
  late ScribbleEraseRecognizer recognizer;
  setUp(() {
    recognizer = ScribbleEraseRecognizer.load(
      File('assets/models/model_config.json').readAsStringSync(),
    );
  });

  test(
    'four reversals accept normal repeated erasing but not conservative',
    () {
      final points = List.generate(
        6,
        (i) => Offset(i.isEven ? 0 : 100, i * 2.0),
      );
      final standard = recognizer.classify(points);
      expect(standard.features!.reversals, 4);
      expect(standard.isErase, true);
      expect(
        recognizer
            .classify(points, sensitivity: ScribbleSensitivity.conservative)
            .isErase,
        false,
      );
    },
  );

  test(
    'sensitive allows fewer dense passes without changing normal preference',
    () {
      final points = List.generate(5, (i) => Offset(i.isEven ? 0 : 100, 0));
      final standard = recognizer.classify(points);
      expect(standard.features!.reversals, 3);
      expect(standard.features!.pathRatio, greaterThanOrEqualTo(4));
      expect(standard.isErase, false);
      expect(
        recognizer
            .classify(points, sensitivity: ScribbleSensitivity.sensitive)
            .isErase,
        true,
      );
      expect(defaultScribbleSensitivity, ScribbleSensitivity.standard);
    },
  );

  test('all sensitivities retain the same density floor', () {
    final points = [
      const Offset(0, 0),
      const Offset(100, 0),
      for (var i = 0; i < 9; i++) Offset(i.isEven ? 70 : 100, (i + 1) * .5),
    ];
    final features = extractScribbleFeatures(points)!;
    expect(features.reversals, greaterThanOrEqualTo(5));
    expect(features.pathRatio, inExclusiveRange(3.6, 4));
    for (final mode in ScribbleSensitivity.values) {
      expect(
        recognizer.classify(points, sensitivity: mode).isErase,
        false,
        reason:
            'Sparse repeated writing must not qualify merely by selecting ${mode.name}',
      );
    }
  });

  test('sensitivity ordering survives rotation, scale and sample density', () {
    for (var legs = 3; legs < 11; legs++) {
      final sparse = List.generate(
        legs,
        (i) => Offset(i.isEven ? 0 : 100, i * 2.0),
      );
      for (final scale in [.5, 1.0, 3.0]) {
        for (final angle in [0.0, math.pi / 7, math.pi / 2]) {
          final points = <Offset>[
            for (var i = 1; i < sparse.length; i++)
              for (var j = 0; j < 4; j++)
                rotateOffset(
                      Offset.lerp(sparse[i - 1], sparse[i], j / 4)! * scale,
                      angle,
                    ) +
                    const Offset(400, 500),
            rotateOffset(sparse.last * scale, angle) + const Offset(400, 500),
          ];
          final results = [
            for (final mode in ScribbleSensitivity.values)
              recognizer.classify(points, sensitivity: mode).isErase,
          ];
          expect(!results[0] || results[1], true);
          expect(!results[1] || results[2], true);
        }
      }
    }
  });
}
