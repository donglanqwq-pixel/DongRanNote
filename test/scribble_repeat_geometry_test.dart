import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/scribble_range/member_geometry.dart';

import 'package:lightweight_notes/core/scribble_repeat_geometry.dart';

void main() {
  const gesture = [
    Offset(0, -2),
    Offset(4, 2),
    Offset(8, -2),
    Offset(12, 2),
    Offset(16, -2),
  ];
  const line = [Offset(-2, 0), Offset(20, 0)];
  List<double?> measure(List<Offset> p, List<List<Offset>> bodies) {
    final budget = GeometryWorkBudget(limit: 8000000);
    return extractRepeatFeatures(p, [
      for (final b in bodies) prepareRepeatBody(b, budget),
    ], budget)!;
  }

  test('four crossings of one body differ from four single contacts', () {
    final one = measure(gesture, [line]);
    expect(one.take(4).toList(), [4, 1, .75, 1]);
    final separate = measure(gesture, [
      for (final x in [2.0, 6.0, 10.0, 14.0])
        [Offset(x - 1, 0), Offset(x + 1, 0)],
    ]);
    expect(separate.take(4).toList(), [1, 0, 0, 0]);
  });
  test('rigid transforms and uniform scales preserve repeated crossings', () {
    final expected = measure(gesture, [line]);
    for (final angle in [.23, 1.37, -2.4]) {
      for (final scale in [.2, 7.0]) {
        List<Offset> transform(List<Offset> p) => [
          for (final v in p)
            Offset(
                      v.dx * math.cos(angle) - v.dy * math.sin(angle),
                      v.dx * math.sin(angle) + v.dy * math.cos(angle),
                    ) *
                    scale +
                const Offset(431, -72),
        ];
        final actual = measure(transform(gesture), [transform(line)]);
        for (var i = 0; i < actual.length; i++) {
          expect(actual[i], closeTo(expected[i]!, 1e-8));
        }
      }
    }
  });
  test('duplicates and collinear subdivision preserve features', () {
    final expected = measure(gesture, [line]);
    final dense = [
      for (var i = 1; i < gesture.length; i++)
        for (var j = 0; j < 32; j++)
          gesture[i - 1] + (gesture[i] - gesture[i - 1]) * (j / 32),
      gesture.last,
    ];
    for (final path in [
      dense,
      [
        for (final p in gesture)
          for (var i = 0; i < 4; i++) p,
      ],
    ]) {
      final actual = measure(path, [line]);
      for (var i = 0; i < actual.length; i++) {
        expect(actual[i], closeTo(expected[i]!, 1e-8));
      }
    }
  });
  test('empty and unknown context retain different meanings', () {
    expect(measure(gesture, []), [0, 0, 0, 0, null, null]);
    expect(
      () => extractRepeatFeatures(gesture, null, GeometryWorkBudget()),
      throwsArgumentError,
    );
  });
  test('endpoints, tangency and collinear overlap are not crossings', () {
    expect(
      measure(
        const [Offset(0, 0), Offset(1, 0)],
        const [
          [Offset(1, -1), Offset(1, 1)],
        ],
      ).first,
      0,
    );
    expect(
      measure(
        const [Offset(-1, 1), Offset(0, 0), Offset(1, 1)],
        const [
          [Offset(-2, 0), Offset(2, 0)],
        ],
      ).first,
      0,
    );
    expect(
      measure(
        const [Offset(-1, 0), Offset(1, 0)],
        const [
          [Offset(-2, 0), Offset(2, 0)],
        ],
      ).first,
      0,
    );
  });
  test('invalid gestures keep missing state and exhausted budget is not empty context', () {
    for (final p in <List<Offset>>[
      [],
      [Offset.zero],
      [Offset.zero, Offset.zero],
      [Offset.zero, const Offset(double.nan, 1)],
    ]) {
      expect(extractRepeatFeatures(p, [], GeometryWorkBudget()), isNull);
    }
    expect(
      () => extractRepeatFeatures(gesture, [], GeometryWorkBudget(limit: 0)),
      throwsA(isA<GeometryWorkBudgetExceeded>()),
    );
    expect(measure(gesture, [line]).first, 4);
  });
  test('covariance uses the core 96-point clean path', () {
    const p = [Offset(0, 0), Offset(10, 0), Offset(20, 0), Offset(30, 0)];
    expect(repeatCovarianceRatio(p, GeometryWorkBudget()), 0);
    expect(repeatCovarianceRatio([Offset.zero], GeometryWorkBudget()), isNull);
  });
  test(
    'cached segment index preserves exact feature and budget boundaries',
    () {
      final cold = GeometryWorkBudget(limit: 8000000);
      final body = prepareRepeatBody(line, cold);
      final first = extractRepeatFeatures(gesture, [body], cold);
      final warm = GeometryWorkBudget(limit: cold.used);
      final second = extractRepeatFeatures(gesture, [body.reuse(warm)], warm);
      expect(second, first);
      expect(warm.used, cold.used);
      final short = GeometryWorkBudget(limit: cold.used - 1);
      expect(
        () => extractRepeatFeatures(gesture, [body.reuse(short)], short),
        throwsA(isA<GeometryWorkBudgetExceeded>()),
      );
      final recovered = GeometryWorkBudget(limit: cold.used);
      expect(
        extractRepeatFeatures(gesture, [body.reuse(recovered)], recovered),
        first,
      );
      expect(() => body.points.add(Offset.zero), throwsUnsupportedError);
    },
  );
}
