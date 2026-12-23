import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/geometry.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/scribble_eraser.dart';
import 'package:lightweight_notes/core/ink.dart';

NoteObject stroke(List<Offset> points) {
  final bounds = boundsOfPoints(points);
  return NoteObject(
    id: 'member',
    type: ObjectType.ink,
    position: bounds.topLeft,
    width: math.max(.01, bounds.width),
    height: math.max(.01, bounds.height),
    smoothing: 0,
    strokeWidth: 1,
    points: [
      for (final p in points) InkPoint(p.dx - bounds.left, p.dy - bounds.top),
    ],
  );
}

List<Offset> polygon(int count) => [
  for (var i = 0; i < count; i++)
    Offset(
      100 * math.cos(2 * math.pi * i / count),
      100 * math.sin(2 * math.pi * i / count),
    ),
];

// Frozen original interval arithmetic: keep the endpoint evaluation order.
bool originalVertical(Offset a, Offset b, List<Offset> polygon) {
  var start = 0.0, end = 1.0;
  for (var i = 0; i < polygon.length; i++) {
    final p = polygon[i], edge = polygon[(i + 1) % polygon.length] - p;
    final origin = cross(edge, a - p);
    final delta = cross(edge, b - a);
    if (delta.abs() < 1e-12) {
      if (origin < -1e-8) return false;
      continue;
    }
    final crossing = -origin / delta;
    if (delta > 0) {
      start = math.max(start, crossing);
    } else {
      end = math.min(end, crossing);
    }
    if (end < start) return false;
  }
  return true;
}

Map<String, dynamic> checkProof(NoteObject object, List<Offset> hull) {
  final page = [
    for (final sample in inkDisplaySamples(object))
      objectToPage(object, sample.point.offset),
  ];
  final bounds = boundsOfPoints(page),
      allowance = Offset(0, objectBounds(object).height * .6);
  return {
    'result': rangeVerticalBoundsProof(bounds, hull, allowance),
    'reference': page.every(
      (p) => originalVertical(p - allowance, p + allowance, hull),
    ),
  };
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    '4000 finite transformed rectangle proofs never contradict original points',
    () {
      final random = math.Random(4719);
      var proved = 0, declined = 0;
      for (var i = 0; i < 4000; i++) {
        // The first 400 inputs reproduce the exact rejected-candidate study.
        final scale = [.001, 1.0, 1000.0][i % 3];
        final shift = Offset(
          200 * random.nextDouble(),
          -200 * random.nextDouble(),
        );
        final angle = random.nextDouble() * 2 * math.pi;
        Offset transform(Offset p) =>
            Offset(
                  p.dx * math.cos(angle) - p.dy * math.sin(angle),
                  p.dx * math.sin(angle) + p.dy * math.cos(angle),
                ) *
                scale +
            shift;
        final count = 12 + random.nextInt(60);
        final object = stroke([
          for (var j = 0; j < count; j++)
            transform(
              Offset(
                (i.isEven ? 10 : 95) + 5 * math.cos(j * .37),
                20 * math.sin(j * .41),
              ),
            ),
        ]);
        final hull = polygon(4 + i % 9).map(transform).toList();
        final result = checkProof(object, hull);
        if (result['result'] == true) {
          proved++;
          expect(result['reference'], true, reason: 'case $i');
        } else {
          declined++;
        }
        if (i == 155) {
          expect(
            result['result'],
            false,
            reason: 'shared-vertex tangency must not certify a row',
          );
        }
      }
      expect(proved, greaterThan(0));
      expect(declined, greaterThan(0));
      print('Strict proofs $proved; declined $declined');
    },
  );
  test(
    'saved shared-vertex rounding counterexample declines certification',
    () {
      const bounds = Rect.fromLTRB(
        -99778.0030180674,
        -25374.80818015348,
        -90024.10910579236,
        14897.5571381458,
      );
      const allowance = Offset(0, 24164.439190979563);
      const hull = [
        Offset(-99778.0030180674, -5517.01745553068),
        Offset(-45163.75931996592, -89286.25038316575),
        Offset(54689.64629995269, -83873.54439595326),
        Offset(99928.80822176984, 5308.394518894364),
        Offset(45314.56452366839, 89077.62744652944),
        Offset(-54538.84109625028, 83664.92145931695),
      ];
      final point = hull.first;
      expect(
        originalVertical(point - allowance, point + allowance, hull),
        false,
      );
      expect(rangeVerticalBoundsProof(bounds, hull, allowance), false);
    },
  );
  test(
    'vertical-edge tangency declines while an interior dense member is proved',
    () {
      final hull = const [
        Offset(-10, -10),
        Offset(10, -10),
        Offset(10, 10),
        Offset(-10, 10),
      ];
      final touching = stroke([
        for (var i = 0; i < 100; i++) Offset(-10, -1 + 2 * i / 99),
      ]);
      expect(checkProof(touching, hull)['result'], false);
      final interior = stroke([
        for (var i = 0; i < 100; i++) Offset(0, -1 + 2 * i / 99),
      ]);
      final result = checkProof(interior, hull);
      expect(result['result'], true);
      expect(result['reference'], true);
    },
  );
}
