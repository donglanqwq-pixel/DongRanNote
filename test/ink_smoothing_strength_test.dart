import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';

const points = [
  InkPoint(20, 20),
  InkPoint(80, 20, time: 10),
  InkPoint(80, 80, time: 20),
  InkPoint(110, 90, time: 30),
];
const brush = BrushPreset(
  kind: BrushKind.ballpoint,
  width: 2,
  pressureEnabled: false,
  speedEnabled: false,
  tiltEnabled: false,
);

Future<Uint8List> pixels(Path path) async {
  final recorder = PictureRecorder();
  Canvas(recorder).drawPath(path, Paint()..color = const Color(0xff333333));
  final picture = recorder.endRecording();
  final image = await picture.toImage(150, 120);
  final bytes = await image.toByteData(format: ImageByteFormat.rawRgba);
  final result = Uint8List.fromList(bytes!.buffer.asUint8List());
  image.dispose();
  picture.dispose();
  return result;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('legacy defaults and invalid imported strengths are safe', () {
    expect(BrushPreset.fromJson({}).smoothing, 1);
    final json = createInkStroke(points, brush).toJson()..remove('smoothing');
    expect(NoteObject.fromJson(json).smoothing, 1);
    for (final (input, expected) in [(-1.0, 0.0), (2.0, 1.0)]) {
      expect(BrushPreset.fromJson({'smoothing': input}).smoothing, expected);
      expect(
        NoteObject.fromJson({...json, 'smoothing': input}).smoothing,
        expected,
      );
    }
    expect(
      () => BrushPreset.fromJson({'smoothing': double.nan}),
      throwsFormatException,
    );
    expect(
      () => NoteObject.fromJson({...json, 'smoothing': double.infinity}),
      throwsFormatException,
    );
  });

  test('strength survives presets, per-stroke roundtrip and copy/clone', () {
    final preset = BrushPreset.fromJson(
      brush.copyWith(smoothing: .37).toJson(),
    );
    final stroke = NoteObject.fromJson(
      createInkStroke(points, preset).toJson(),
    );
    expect(preset.copyWith(width: 4).smoothing, .37);
    expect(stroke.brushPreset.smoothing, .37);
    expect(stroke.copyWith(position: Offset.zero).smoothing, .37);
    expect(stroke.clone().smoothing, .37);
    expect(stroke.points.length, points.length);
    // Future brush changes cannot mutate an already recorded stroke.
    expect(preset.copyWith(smoothing: .8).smoothing, .8);
    expect(stroke.smoothing, .37);
  });

  test(
    'zero is raw and corner rounding increases continuously without overshoot',
    () {
      for (final value in [0.0, .25, .5, .75, 1.0]) {
        final object = createInkStroke(
          points,
          brush.copyWith(smoothing: value),
        );
        final display = inkDisplaySamples(object);
        expect(
          display.first.point.offset + object.position,
          points.first.offset,
        );
        expect(display.last.point.offset + object.position, points.last.offset);
        if (value == 0) {
          expect(
            display.map((s) => s.point.offset + object.position),
            points.map((p) => p.offset),
          );
        } else {
          // Midpoint of the first rounded corner is inset 7.5 * strength.
          final center = Offset(80 - 7.5 * value, 20 + 7.5 * value);
          expect(
            display.any(
              (s) =>
                  (s.point.offset + object.position - center).distance < 1e-8,
            ),
            isTrue,
          );
        }
        expect(
          display.every(
            (s) =>
                s.point.x >= 0 &&
                s.point.x <= 90 &&
                s.point.y >= 0 &&
                s.point.y <= 70,
          ),
          isTrue,
        );
      }
    },
  );

  for (final value in [0.0, .25, .5, 1.0]) {
    test(
      'strength $value: incremental geometry matches saved render at every prefix',
      () async {
        final preset = brush.copyWith(smoothing: value);
        final builder = InkOutlineBuilder(preset);
        for (var count = 1; count <= points.length; count++) {
          builder.add(points[count - 1]);
          final object = createInkStroke(points.take(count).toList(), preset);
          final saved = buildInkOutline(object).shift(object.position);
          expect(await pixels(builder.path), await pixels(saved));
        }
      },
    );
    test('strength $value: pencil grain matches batch and remains linear', () {
      final preset = brush.copyWith(
        kind: BrushKind.pencil,
        width: 5,
        smoothing: value,
      );
      final grain = InkGrainBuilder(preset);
      final outline = InkOutlineBuilder(preset);
      final samples = [
        for (var i = 0; i < 10000; i++)
          InkPoint(i * .1, 20 * math.sin(i * .2), time: i * 8),
      ];
      for (final point in samples) {
        grain.add(point);
        outline.add(point);
      }
      final object = createInkStroke(samples, preset);
      final expected = inkGrainDots(object).toList();
      expect(grain.dots.length, expected.length);
      for (var i = 0; i < expected.length; i++) {
        expect(
          (grain.dots[i].$1 - expected[i].$1 - object.position).distance,
          lessThan(1e-8),
        );
      }
      expect(grain.generatedDots, lessThan(10000));
      expect(outline.geometryEdges, lessThan(660000));
    });
  }
}
