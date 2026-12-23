import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/geometry.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/scribble_range/member_geometry.dart';

import 'package:lightweight_notes/core/scribble_range/nib_contact.dart';

void main() {
  test(
    'displayed variable nib contact respects the exact shared work boundary',
    () {
      final object = createInkStroke(
        const [
          InkPoint(0, 0, pressure: 1),
          InkPoint(40, 0, time: 16, pressure: 0),
        ],
        const BrushPreset(
          kind: BrushKind.ballpoint,
          width: 12,
          smoothing: 0,
          speedEnabled: false,
          pressureEnabled: true,
          tiltEnabled: false,
        ),
      );
      final points = [
        for (final s in inkDisplaySamples(object))
          objectToPage(object, s.point.offset),
      ];
      const trace = [Offset(0, 4), Offset(0, 10)];
      final budget = GeometryWorkBudget(limit: 100000);
      expect(boundedNibTouchesTrace(object, points, trace, budget), true);
      expect(
        boundedNibTouchesTrace(
          object,
          points,
          trace,
          GeometryWorkBudget(limit: budget.used),
        ),
        true,
      );
      for (final limit in [
        budget.used - 1,
        3 * object.points.length,
        3 * object.points.length - 1,
      ]) {
        expect(
          () => boundedNibTouchesTrace(
            object,
            points,
            trace,
            GeometryWorkBudget(limit: limit),
          ),
          throwsA(isA<GeometryWorkBudgetExceeded>()),
        );
      }
    },
  );
  test(
    'transformed displayed nib keeps its inscribed contact under unequal axes',
    () {
      final object = createInkStroke(
        const [InkPoint(0, 0), InkPoint(30, 0, time: 16)],
        const BrushPreset(
          kind: BrushKind.ballpoint,
          width: 4,
          smoothing: 0,
          speedEnabled: false,
          pressureEnabled: false,
          tiltEnabled: false,
        ),
      ).copyWith(scaleX: 2, scaleY: .5, rotation: .7);
      final points = [
        for (final s in inkDisplaySamples(object))
          objectToPage(object, s.point.offset),
      ];
      final trace = [
        points.first + const Offset(-2, .9),
        points.first + const Offset(2, .9),
      ];
      expect(
        boundedNibTouchesTrace(
          object,
          points,
          trace,
          GeometryWorkBudget(limit: 100000),
        ),
        true,
      );
      final far = [for (final p in trace) p + const Offset(500, 500)];
      expect(
        boundedNibTouchesTrace(
          object,
          points,
          far,
          GeometryWorkBudget(limit: 100000),
        ),
        false,
      );
    },
  );
  test('closed endpoint and interior contacts are direction independent', () {
    for (final (a, b, ra, rb, c, d, expected) in [
      (
        const Offset(0, 0),
        const Offset(40, 0),
        6.0,
        .1,
        const Offset(0, 5),
        const Offset(0, 10),
        true,
      ),
      (
        const Offset(-10, 0),
        const Offset(10, 0),
        .1,
        .1,
        const Offset(0, -2),
        const Offset(0, 2),
        true,
      ),
      (
        const Offset(5, 3),
        const Offset(9, 3),
        3.0,
        3.0,
        Offset.zero,
        const Offset(5, 0),
        true,
      ),
      (
        const Offset(5, 3.01),
        const Offset(9, 3.01),
        3.0,
        3.0,
        Offset.zero,
        const Offset(5, 0),
        false,
      ),
      (
        const Offset(0, 0),
        const Offset(0, 0),
        1.0,
        1.0,
        const Offset(1, -1),
        const Offset(1, 1),
        true,
      ),
      (
        const Offset(0, 0),
        const Offset(0, 0),
        1.0,
        1.0,
        const Offset(1.01, -1),
        const Offset(1.01, 1),
        false,
      ),
      (
        const Offset(-2, 0),
        const Offset(2, 0),
        .1,
        .1,
        Offset.zero,
        Offset.zero,
        true,
      ),
      (
        const Offset(-2, 1),
        const Offset(2, 1),
        .9,
        .9,
        Offset.zero,
        Offset.zero,
        false,
      ),
    ]) {
      for (final (angle, scale) in [(0.0, 1.0), (.7, .6), (1.8, 2.0)]) {
        Offset transform(Offset p) => Offset(
          (p.dx * math.cos(angle) - p.dy * math.sin(angle)) * scale + 100,
          (p.dx * math.sin(angle) + p.dy * math.cos(angle)) * scale + 100,
        );
        final x = transform(a),
            y = transform(b),
            u = transform(c),
            v = transform(d);
        expect(
          linearNibTouchesSegment(x, y, ra * scale, rb * scale, u, v),
          expected,
        );
        expect(
          linearNibTouchesSegment(y, x, rb * scale, ra * scale, u, v),
          expected,
        );
        expect(
          linearNibTouchesSegment(x, y, ra * scale, rb * scale, v, u),
          expected,
        );
        final middle = Offset.lerp(x, y, .37)!;
        final middleRadius = (ra + (rb - ra) * .37) * scale;
        expect(
          linearNibTouchesSegment(x, middle, ra * scale, middleRadius, u, v) ||
              linearNibTouchesSegment(
                middle,
                y,
                middleRadius,
                rb * scale,
                u,
                v,
              ),
          expected,
        );
      }
    }
  });

  test('a thick contact is retained when a remote endpoint is thin', () {
    const a = Offset(0, 0),
        b = Offset(40, 0),
        c = Offset(0, 5),
        d = Offset(0, 10);
    expect(linearNibTouchesSegment(a, b, .1, .1, c, d), false);
    expect(linearNibTouchesSegment(a, b, 6, .1, c, d), true);
  });

  test(
    'piecewise quadratic agrees with an independent dense distance check',
    () {
      final random = math.Random(171);
      Offset point() =>
          Offset(random.nextDouble() * 40 - 20, random.nextDouble() * 40 - 20);
      var checked = 0;
      for (var i = 0; i < 120; i++) {
        final a = point(), b = point(), c = point(), d = point();
        final ra = .2 + 3 * random.nextDouble(),
            rb = .2 + 3 * random.nextDouble();
        final gesture = d - c;
        var minimum = double.infinity;
        for (var step = 0; step <= 2000; step++) {
          final t = step / 2000;
          final p = Offset.lerp(a, b, t)!;
          final projection =
              ((p.dx - c.dx) * gesture.dx + (p.dy - c.dy) * gesture.dy) /
              gesture.distanceSquared;
          final nearest = c + gesture * projection.clamp(0.0, 1.0);
          final radius = ra + (rb - ra) * t;
          minimum = math.min(
            minimum,
            (p - nearest).distanceSquared - radius * radius,
          );
        }
        if (minimum.abs() < .02) {
          continue;
        }
        expect(linearNibTouchesSegment(a, b, ra, rb, c, d), minimum < 0);
        checked++;
      }
      expect(checked, greaterThan(110));
    },
  );
}
