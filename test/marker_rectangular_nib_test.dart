import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/geometry.dart';
import 'package:lightweight_notes/core/models.dart';

const marker = BrushPreset(
  kind: BrushKind.highlighter,
  width: 30,
  inkVersion: 4,
  smoothing: 0,
  color: 0xffeecc00,
);

Future<Uint8List> raster(List<InkPoint> points, {required bool live}) async {
  final recorder = PictureRecorder();
  final canvas = Canvas(recorder);
  if (live) {
    final builder = InkOutlineBuilder(marker);
    for (final point in points) {
      builder.add(point);
    }
    paintInkOutline(canvas, builder, marker);
  } else {
    final object = createInkStroke(points, marker);
    canvas.translate(object.position.dx, object.position.dy);
    paintInk(canvas, object);
  }
  final picture = recorder.endRecording();
  final image = await picture.toImage(180, 180);
  final result = Uint8List.fromList(
    (await image.toByteData(format: ImageByteFormat.rawRgba))!.buffer
        .asUint8List(),
  );
  image.dispose();
  picture.dispose();
  return result;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'v4 marker single nib is a 1:3 upright rectangle and follows barrel',
    () {
      for (final orientation in [0.0, .43, math.pi / 2]) {
        for (final tilt in [0.0, math.pi / 2]) {
          final point = InkPoint(60, 60, orientation: orientation, tilt: tilt);
          final angle = inkNibAngle(point, marker);
          expect(
            math.sin(angle),
            closeTo(tilt == 0 ? 1 : math.cos(orientation), 1e-8),
          );
          final width = inkPointWidth(point, null, marker);
          final sample = InkDisplaySample(point, width);
          final corners = inkRectangularNib(sample, marker);
          expect((corners[1] - corners[0]).distance, closeTo(width, 1e-8));
          expect((corners[2] - corners[1]).distance, closeTo(width / 3, 1e-8));
          expect(width, closeTo(tilt == 0 ? 30 : 96, 1e-8));
          final object = createInkStroke([point], marker);
          for (final corner in corners) {
            final inside = point.offset + (corner - point.offset) * .99;
            expect(hitTestObject(object, inside, tolerance: 0), isTrue);
            expect(objectBounds(object).contains(inside), isTrue);
            expect(
              eraseInkObjects([object], [inside], radius: .02).changed,
              isTrue,
            );
          }
          final outside =
              point.offset +
              rotateOffset(
                Offset(0, width / 6 + 1),
                inkNibAngle(point, marker),
              );
          expect(hitTestObject(object, outside, tolerance: 0), isFalse);
          expect(
            eraseInkObjects([object], [outside], radius: .02).changed,
            isFalse,
          );
        }
      }
    },
  );

  test('v4 turning and stationary rotation sweep every rectangular corner', () {
    final points = [
      const InkPoint(50, 70, tilt: math.pi / 2),
      const InkPoint(110, 70, time: 10, tilt: math.pi / 2, orientation: .7),
      const InkPoint(110, 70, time: 20, tilt: math.pi / 2, orientation: 1.2),
      const InkPoint(110, 120, time: 30, tilt: math.pi / 2, orientation: 1.2),
    ];
    final object = createInkStroke(points, marker);
    final path = buildInkOutline(object);
    final display = inkDisplaySamples(object);
    for (var i = 1; i < display.length; i++) {
      for (var step = 0; step <= 100; step++) {
        final sample = InkDisplaySample.lerp(
          display[i - 1],
          display[i],
          step / 100,
        );
        for (final corner in inkRectangularNib(sample, marker)) {
          final inside =
              sample.point.offset + (corner - sample.point.offset) * .98;
          expect(
            path.contains(inside),
            isTrue,
            reason: 'edge $i step $step corner $corner',
          );
          expect(
            hitTestObject(object, objectToPage(object, inside), tolerance: 0),
            isTrue,
          );
        }
      }
    }
    final corner = const Offset(54.8, 84.8);
    expect(
      objectIntersectsLasso(object, [
        corner,
        corner + const Offset(.1, 0),
        corner + const Offset(.1, .1),
        corner + const Offset(0, .1),
      ]),
      isTrue,
    );
  });

  test(
    'v4 marker preview equals committed and retracing does not darken',
    () async {
      final points = [
        const InkPoint(40, 60),
        const InkPoint(130, 60, time: 10),
        const InkPoint(40, 60, time: 20),
        const InkPoint(130, 60, time: 30),
      ];
      final live = await raster(points, live: true);
      final completed = await raster(points, live: false);
      expect(live, completed);
      final once = await raster(points.take(2).toList(), live: true);
      expect(live, once);
      expect(live[(60 * 180 + 80) * 4 + 3], closeTo(255 * .38, 1));
    },
  );

  test(
    'v4 upright azimuth stays vertical and pi-periodic turns stay short',
    () {
      for (final orientation in [-math.pi / 2, -1.0, 0.0, 1.0, math.pi]) {
        expect(
          inkNibAngle(InkPoint(0, 0, orientation: orientation), marker),
          math.pi / 2,
        );
      }
      final previous = const InkPoint(
        0,
        0,
        orientation: 1.55,
        tilt: math.pi / 2,
      );
      final next = inkGeometryPoint(
        const InkPoint(1, 0, orientation: -1.55, tilt: math.pi / 2),
        previous,
        marker,
      );
      expect((next.orientation - previous.orientation).abs(), lessThan(.05));
    },
  );

  test('v3 marker keeps elliptical historical nib', () {
    final brush = marker.copyWith(inkVersion: 3, tiltEnabled: false);
    final object = createInkStroke([const InkPoint(60, 60)], brush);
    expect(usesRectangularInkNib(brush), isFalse);
    expect(buildInkOutline(object).contains(const Offset(14.8, 14.8)), isFalse);
    expect(buildInkOutline(object).contains(const Offset(0, 14)), isTrue);
  });
}
