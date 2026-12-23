import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/scribble_eraser.dart' as previous;

import '../datasets/processed/external-continuation-20261120/partial-graze-candidate-v4/candidate_eraser.dart'
    as candidate;

NoteObject stroke(String id, List<Offset> points, {double width = 2}) =>
    createInkStroke(
      [for (final (i, p) in points.indexed) InkPoint(p.dx, p.dy, time: i * 16)],
      BrushPreset(
        kind: BrushKind.ballpoint,
        width: width,
        smoothing: 0,
        pressureEnabled: false,
        speedEnabled: false,
        tiltEnabled: false,
      ),
      id: id,
    );
const corners = [
  Offset(20, 20),
  Offset(50, 20),
  Offset(50, 60),
  Offset(20, 60),
];
List<Offset> sweep(List<Offset> hull) => [
  ...hull,
  hull.first,
  ...hull,
  hull.first,
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('same endpoint nib has identical support when stored in reverse', () {
    final forward = stroke('forward', const [Offset(49, 50), Offset(95, 50)]);
    final backward = stroke('backward', const [Offset(95, 50), Offset(49, 50)]);
    expect(
      candidate.researchInteriorNibProbe(forward, corners).supported,
      true,
    );
    expect(
      candidate.researchInteriorNibProbe(backward, corners).supported,
      true,
    );
  });
  test('linear nib profile is invariant to direction and subdivision', () {
    for (final supported in [false, true]) {
      const a = Offset(49.5, 30);
      final b = Offset(supported ? 43 : 45, 30);
      const ra = 1.0;
      final rb = supported ? 6.0 : 8.0;
      final midpoint = Offset.lerp(a, b, .5)!;
      final middleRadius = (ra + rb) / 2;
      expect(
        candidate.researchLinearNibProbe(a, b, corners, ra, rb),
        supported,
      );
      expect(
        candidate.researchLinearNibProbe(b, a, corners, rb, ra),
        supported,
      );
      expect(
        candidate.researchLinearNibProbe(
              a,
              midpoint,
              corners,
              ra,
              middleRadius,
            ) ||
            candidate.researchLinearNibProbe(
              midpoint,
              b,
              corners,
              middleRadius,
              rb,
            ),
        supported,
      );
    }
  });
  test(
    'pressure and tilted nib use displayed widths under nonuniform scale',
    () {
      final object = createInkStroke(
        const [
          InkPoint(10, 10, pressure: .2, tilt: .8),
          InkPoint(25, 12, time: 16, pressure: .9, tilt: .6),
          InkPoint(40, 10, time: 32, pressure: .3, tilt: .9),
        ],
        const BrushPreset(
          kind: BrushKind.pencil,
          width: 8,
          smoothing: 0,
          pressureEnabled: true,
          speedEnabled: false,
          tiltEnabled: true,
        ),
      ).copyWith(scaleX: 2, scaleY: .5, rotation: .7);
      final samples = inkDisplaySamples(object);
      final hull = const [
        Offset(-100, -100),
        Offset(200, -100),
        Offset(200, 200),
        Offset(-100, 200),
      ];
      expect(samples.map((s) => s.width).toSet().length, greaterThan(1));
      expect(
        samples.any((s) => inkNibMinorRatio(s.point, object.brushPreset) < 1),
        true,
      );
      expect(candidate.researchInteriorNibProbe(object, hull).supported, true);
      final outside = object.copyWith(position: const Offset(500, 500));
      expect(
        candidate.researchInteriorNibProbe(outside, hull).supported,
        false,
      );
    },
  );
  test(
    'a target-owned component does not amputate its barely touching neighbor',
    () {
      final targetPath = [
        for (var repeat = 0; repeat < 3; repeat++) ...const [
          Offset(25, 25),
          Offset(49, 25),
          Offset(49, 50),
          Offset(25, 50),
          Offset(25, 35),
          Offset(49, 35),
          Offset(49, 50),
        ],
      ];
      const neighborPath = [Offset(49.95, 50), Offset(95, 50), Offset(95, 70)];
      for (final (angle, scale) in [(0.0, 1.0), (.7, .7), (1.8, 1.8)]) {
        Offset transform(Offset p) => Offset(
          (p.dx * math.cos(angle) - p.dy * math.sin(angle)) * scale + 150,
          (p.dx * math.sin(angle) + p.dy * math.cos(angle)) * scale + 150,
        );
        final target = stroke(
          'target',
          targetPath.map(transform).toList(),
          width: 2 * scale,
        );
        final neighbor = stroke(
          'neighbor',
          neighborPath.map(transform).toList(),
          width: 2 * scale,
        );
        final path = sweep(corners.map(transform).toList());
        final original = [target, neighbor];
        final before = jsonEncode([for (final o in original) o.toJson()]);
        final old = previous.eraseScribbleInk(original, path);
        expect(
          old.objects,
          isNot(contains(same(neighbor))),
          reason: 'Fixture must reproduce inherited clipping',
        );
        for (final source in [original, original.reversed.toList()]) {
          final result = candidate.eraseScribbleInk(source, path);
          expect(result.aborted, false);
          expect(result.objects, [same(neighbor)]);
          expect(result.affectedStrokes, 1);
        }
        expect(jsonEncode([for (final o in original) o.toJson()]), before);
      }
    },
  );
  test(
    'single long-word clipping retains its original filled-region contract',
    () {
      final word = stroke('word', const [
        Offset(-30, 50),
        Offset(90, 50),
      ], width: 6);
      final path = sweep(corners);
      final old = previous.eraseScribbleInk([word], path);
      final next = candidate.eraseScribbleInk([word], path);
      List<String> geometry(List<NoteObject> objects) => [
        for (final o in objects) jsonEncode(o.toJson()..remove('id')),
      ];
      expect(old.changed, true);
      expect(next.aborted, false);
      expect(geometry(next.objects), geometry(old.objects));
    },
  );
  test('inscribed nib support and its exact work limit remain distinct from unknown', () {
    final graze = stroke('graze', const [Offset(49.95, 50), Offset(95, 50)]);
    final interior = stroke('interior', const [Offset(47, 50), Offset(95, 50)]);
    final result = candidate.researchInteriorNibProbe(graze, corners);
    expect(result.supported, false);
    expect(
      candidate.researchInteriorNibProbe(interior, corners).supported,
      true,
    );
    expect(
      candidate
          .researchInteriorNibProbe(graze, corners, maxWork: result.work)
          .supported,
      false,
    );
    expect(
      candidate
          .researchInteriorNibProbe(graze, corners, maxWork: result.work - 1)
          .supported,
      isNull,
    );
  });
}
