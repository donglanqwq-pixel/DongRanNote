import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/geometry.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/shape_recognition.dart';

List<Offset> roughPolygon(List<Offset> corners, double bow) => [
  for (var edge = 0; edge < corners.length; edge++)
    for (var i = 0; i <= 32; i++)
      () {
        final a = corners[edge], b = corners[(edge + 1) % corners.length];
        final delta = b - a;
        final normal = Offset(-delta.dy, delta.dx) / delta.distance;
        final t = i / 32;
        return Offset.lerp(a, b, t)! +
            normal *
                (bow * math.sin(math.pi * t) +
                    bow * .12 * math.sin(10 * math.pi * t));
      }(),
];

List<Offset> roughOval(double ratio, {double turns = 1, int count = 121}) => [
  for (var i = 0; i < count; i++)
    () {
      final t = 2 * math.pi * turns * i / (count - 1);
      final r = 1 + .07 * math.sin(5 * t) + .025 * math.sin(11 * t);
      return rotateOffset(
            Offset(90 * r * math.cos(t), 90 * ratio * r * math.sin(t)),
            .43,
          ) +
          const Offset(160, 150);
    }(),
];

void main() {
  test('slanted, bowed and reversed contours retain editable geometry', () {
    for (final (kind, corners) in [
      (ShapeKind.rectangle, const [Offset(1,1),Offset(165,4),Offset(162,99),Offset(3,97)]),
      (ShapeKind.parallelogram, const [Offset(32,0),Offset(185,0),Offset(153,100),Offset(0,100)]),
      (ShapeKind.parallelogram, const [Offset(0,0),Offset(155,0),Offset(195,100),Offset(40,100)]),
      (ShapeKind.trapezoid, const [Offset(36,0),Offset(145,0),Offset(180,100),Offset(0,100)]),
      (ShapeKind.trapezoid, const [Offset(0,0),Offset(108,0),Offset(180,100),Offset(0,100)]),
    ]) {
      for(final angle in [0.0, .45, 1.4, 2.8]) {
        final points = roughPolygon(corners, 6).map((p)=>rotateOffset(p,angle)).toList();
        for(final stroke in [points,points.reversed.toList()]) {
          final fitted=recognizeShape(stroke);
          expect(fitted?.shape,kind,reason:'$kind $angle');
          final vertices = polygonCorners(fitted!).map((p)=>objectToPage(fitted,p));
          for (final c in corners) {
            expect(vertices.any((v)=>(v-rotateOffset(c,angle)).distance<12), isTrue);
          }
          final edited = fitted.copyWith(rotation:.67,scaleX:-1.4,scaleY:2,fillColor:0xff224488);
          final saved = NoteObject.fromJson(edited.toJson());
          expect(saved.toJson(),edited.toJson());
          expect(hitTestObject(saved,saved.center),isTrue);
          expect(hitTestObject(saved,saved.center + const Offset(450,400)),isFalse);
          expect(hitTestObject(saved.copyWith(fillColor:null),saved.center),isFalse);
          expect(objectIntersectsLasso(saved, [for(final p in [const Offset(-5,0), const Offset(5,0),const Offset(0,6)]) saved.center+p]), isTrue);
          expect(saved.copyWith(shape:ShapeKind.circle).sideOffsets,isNull);
        }
      }
    }
  });

  test('circular contour survives a small initial reversal and one tip excursion', () {
    final points = [for(var i=0; i<=120; i++)
      Offset.fromDirection(2*math.pi*i/120,i==60?108:90)];
    expect(recognizeShape([points[1], ...points])?.shape,ShapeKind.circle);
  });

  test(
    'mildly bowed lines regularize without requiring nearly perfect input',
    () {
      for (final bend in [.03, .06, .09]) {
        for (final angle in [0.0, .6, 1.3]) {
          final points = [
            for (var i = 0; i <= 60; i++)
              rotateOffset(
                    Offset(i * 3.0, 180 * bend * math.sin(math.pi * i / 60)),
                    angle,
                  ) +
                  const Offset(100, 100),
          ];
          expect(
            recognizeShape(points)?.shape,
            ShapeKind.line,
            reason: 'bend=$bend angle=$angle',
          );
        }
      }
    },
  );

  test('hand-drawn rectangles tolerate bowed sides and rotation', () {
    final points = roughPolygon(const [
      Offset(0, 0),
      Offset(150, 0),
      Offset(150, 90),
      Offset(0, 90),
    ], 5);
    for (final angle in [0.0, .4, 1.1]) {
      expect(
        recognizeShape(points.map((p) => rotateOffset(p, angle)).toList())
            ?.shape,
        ShapeKind.rectangle,
        reason: 'angle=$angle',
      );
    }
  });

  test('sparse polygons do not require eight event samples', () {
    expect(
      recognizeShape(const [
        Offset(0, 0),
        Offset(150, 0),
        Offset(150, 90),
        Offset(0, 90),
        Offset(0, 0),
      ])?.shape,
      ShapeKind.rectangle,
    );
    expect(
      recognizeShape(const [
        Offset(80, 0),
        Offset(160, 140),
        Offset(0, 140),
        Offset(80, 0),
      ])?.shape,
      ShapeKind.triangle,
    );
  });

  test('rough circles ellipses and almost-closed loops retain their type', () {
    for (final ratio in [1.0, .45]) {
      for (final turns in [1.0, .97]) {
        expect(
          recognizeShape(roughOval(ratio, turns: turns))?.shape,
          ratio == 1 ? ShapeKind.circle : ShapeKind.ellipse,
          reason: 'ratio=$ratio turns=$turns',
        );
      }
    }
  });

  test('bent triangle edges do not require ruler-straight drawing', () {
    final points = roughPolygon(const [
      Offset(85, 0),
      Offset(170, 140),
      Offset(0, 140),
    ], 8);
    expect(recognizeShape(points)?.shape, ShapeKind.triangle);
  });

  test('deep arcs S curves zigzags repeated loops and scalene triangles remain ink', () {
    final cases = [
      [
        for (var i = 0; i <= 60; i++)
          Offset(i * 3.0, 50 * math.sin(math.pi * i / 60)),
      ],
      [
        for (var i = 0; i <= 60; i++)
          Offset(i * 3.0, 40 * math.sin(2 * math.pi * i / 60)),
      ],
      [for (var i = 0; i <= 60; i++) Offset(i * 3.0, i.isEven ? 0 : 35)],
      roughOval(1, turns: .75),
      roughOval(1, turns: 2, count: 241),
      roughPolygon(const [Offset(5, 0), Offset(130, 90), Offset(0, 90)], 0),
    ];
    for (var i = 0; i < cases.length; i++) {
      expect(recognizeShape(cases[i]), isNull, reason: 'negative=$i');
    }
  });

  test('stable-tip dwell loops are not counted as drawn shape perimeter', () {
    final drawn = [
      for (var i = 0; i <= 40; i++) InkPoint(i * 5.0, 0, time: i * 8.0),
    ];
    final points = [
      ...drawn,
      for (var i = 1; i <= 80; i++)
        InkPoint(
          200 + 7 * math.sin(i * math.pi / 5),
          7 * (1 - math.cos(i * math.pi / 5)),
          time: 320 + i * 8.0,
        ),
    ];
    expect(recognizeShape(points.map((p) => p.offset).toList()), isNull);
    final original = points.map((p) => p.toJson()).toList();
    expect(
      recognizeHeldShape(points, holdStartTime: 320)?.shape,
      ShapeKind.line,
    );
    expect(points.map((p) => p.toJson()).toList(), original);
  });

  test(
    'dwell jitter does not prevent a closed shape and raw samples survive',
    () {
      final polygon = roughPolygon(const [
        Offset(20, 20),
        Offset(170, 20),
        Offset(170, 110),
        Offset(20, 110),
      ], 3);
      final time = (polygon.length - 1) * 8.0;
      final points = [
        for (var i = 0; i < polygon.length; i++)
          InkPoint(polygon[i].dx, polygon[i].dy, time: i * 8.0),
        for (var i = 1; i <= 80; i++)
          InkPoint(
            20 + 5 * math.sin(i * math.pi / 5),
            20 + 5 * (1 - math.cos(i * math.pi / 5)),
            time: time + i * 8,
          ),
      ];
      expect(recognizeShape(points.map((p) => p.offset).toList()), isNull);
      expect(
        recognizeHeldShape(points, holdStartTime: time)?.shape,
        ShapeKind.rectangle,
      );
      expect(points, hasLength(polygon.length + 80));
    },
  );
}
