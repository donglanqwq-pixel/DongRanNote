// Direct native boundary checks for the isolated research builder.
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/scribble_range/member_geometry.dart';

import '../datasets/processed/external-continuation-20261120/local-envelope-candidate-v7/candidate_eraser.dart';

const path = [
  Offset(0, 0),
  Offset(100, 0),
  Offset(0, 10),
  Offset(100, 20),
  Offset(0, 30),
  Offset(60, 40),
  Offset(0, 50),
  Offset(60, 60),
];
GeometryWorkBudget work([int limit = 10000000]) =>
    GeometryWorkBudget(limit: limit);
List<Offset> subdivide(List<Offset> p) => [
  for (var i = 1; i < p.length; i++)
    for (final t in [0.0, .1, .4, .7, 1.0, 1.0])
      Offset.lerp(p[i - 1], p[i], t)!,
];

void main() {
  test('notch is excluded and genuine between-pass support remains', () {
    final regions = researchPassEnvelopes(path, 5, work());
    expect(regions, isNotNull);
    expect(
      researchPassSupport(
        const [Offset(80, 33), Offset(82, 34)],
        regions!,
        work(),
      ),
      false,
    );
    expect(
      researchPassSupport(
        const [Offset(25, 42), Offset(35, 42)],
        regions,
        work(),
      ),
      true,
    );
  });
  test('same-polyline subdivision and similarity preserve direct support', () {
    for (final (angle, scale) in [
      (0.0, 1.0),
      (.3, 2.0),
      (1.7, .6),
      (3.1, 100.0),
    ]) {
      Offset transform(Offset p) => Offset(
        (p.dx * math.cos(angle) - p.dy * math.sin(angle)) * scale + 300,
        (p.dx * math.sin(angle) + p.dy * math.cos(angle)) * scale + 300,
      );
      final regions = researchPassEnvelopes(
        subdivide(path).map(transform).toList(),
        5 * scale,
        work(),
      );
      expect(regions, isNotNull);
      expect(
        researchPassSupport(
          [
            for (final p in const [Offset(80, 33), Offset(82, 34)])
              transform(p),
          ],
          regions!,
          work(),
        ),
        false,
      );
      expect(
        researchPassSupport(
          [
            for (final p in const [Offset(25, 42), Offset(35, 42)])
              transform(p),
          ],
          regions,
          work(),
        ),
        true,
      );
    }
  });
  test('exact work boundary fails before making an unsupported decision', () {
    final measured = work();
    expect(researchPassEnvelopes(path, 5, measured), isNotNull);
    expect(researchPassEnvelopes(path, 5, work(measured.used)), isNotNull);
    expect(
      () => researchPassEnvelopes(path, 5, work(measured.used - 1)),
      throwsA(isA<GeometryWorkBudgetExceeded>()),
    );
  });
  test('128-vertex approximation and input sampling cap are unresolved', () {
    for (final samples in [1000, 5000]) {
      final oval = [
        for (var i = 0; i <= samples; i++)
          Offset(
            500 * math.cos(2 * math.pi * i / samples),
            10 * math.sin(2 * math.pi * i / samples),
          ),
      ];
      expect(researchPassEnvelopes(oval, 5, work()), isNull);
    }
  });
  test('unknown axis and invalid scales do not manufacture empty support', () {
    expect(researchPassEnvelopes(const [Offset.zero], 5, work()), isNull);
    expect(researchPassEnvelopes(path, double.infinity, work()), isNull);
    expect(researchPassEnvelopes(path, 0, work()), isNull);
  });
}
