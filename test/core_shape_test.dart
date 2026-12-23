import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/geometry.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/shape_recognition.dart';

List<Offset> polygon(List<Offset> corners) => [
  for (var edge = 0; edge < corners.length; edge++)
    for (var i = 0; i <= 24; i++)
      Offset.lerp(corners[edge], corners[(edge + 1) % corners.length], i / 24)!,
];

void main() {
  test('line angle snaps near configurable 15-degree increments', () {
    expect(snapLineAngle(29 * math.pi / 180), closeTo(math.pi / 6, 1e-8));
    expect(
      snapLineAngle(25 * math.pi / 180),
      closeTo(25 * math.pi / 180, 1e-8),
    );
    final result = recognizeShape(
      List.generate(50, (i) => Offset(i * 2.0, i * 0.02)),
      color: 0xff123456,
      width: 4,
    );
    expect(result?.shape, ShapeKind.line);
    expect(result?.rotation, 0);
    expect(result?.color, 0xff123456);
    expect(result?.strokeWidth, 4);
  });

  test('rotated rectangles retain shape and center', () {
    final points =
        polygon([
              const Offset(0, 0),
              const Offset(120, 0),
              const Offset(120, 60),
              const Offset(0, 60),
            ])
            .map(
              (p) =>
                  rotateOffset(p - const Offset(60, 30), 0.38) +
                  const Offset(220, 180),
            )
            .toList();
    final result = recognizeShape(points);
    expect(result?.shape, ShapeKind.rectangle);
    expect((result!.center - const Offset(220, 180)).distance, lessThan(1));
  });

  test('circles and rotated ellipses are distinguished', () {
    for (final ratio in [1.0, 0.45]) {
      final points = List.generate(121, (i) {
        final angle = math.pi * 2 * i / 120;
        return rotateOffset(
              Offset(math.cos(angle) * 90, math.sin(angle) * 90 * ratio),
              0.6,
            ) +
            const Offset(180, 140);
      });
      final result = recognizeShape(points);
      expect(result?.shape, ratio == 1 ? ShapeKind.circle : ShapeKind.ellipse);
      expect((result!.center - const Offset(180, 140)).distance, lessThan(1.5));
    }
  });

  test(
    'isosceles triangle is recognized without changing a scalene construction',
    () {
      final regular = polygon([
        const Offset(50, 0),
        const Offset(100, 100),
        const Offset(0, 100),
      ]);
      expect(recognizeShape(regular)?.shape, ShapeKind.triangle);
      final scalene = polygon([
        const Offset(5, 0),
        const Offset(130, 90),
        const Offset(0, 90),
      ]);
      expect(recognizeShape(scalene), isNull);
    },
  );

  test(
    'ordinary zigzags, small marks, open arcs and repeated circles stay ink',
    () {
      expect(recognizeShape(const [Offset(0, 0), Offset(2, 2)]), isNull);
      expect(
        recognizeShape(
          List.generate(70, (i) => Offset(i * 2.0, (i % 10) * 4.0)),
        ),
        isNull,
      );
      expect(
        recognizeShape(
          List.generate(
            80,
            (i) => Offset(
              math.cos(i / 80 * math.pi) * 60,
              math.sin(i / 80 * math.pi) * 60,
            ),
          ),
        ),
        isNull,
      );
      expect(
        recognizeShape(
          List.generate(
            241,
            (i) => Offset(
              math.cos(i / 120 * math.pi * 2) * 60,
              math.sin(i / 120 * math.pi * 2) * 60,
            ),
          ),
        ),
        isNull,
      );
    },
  );
}
