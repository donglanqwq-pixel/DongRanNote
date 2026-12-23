import 'dart:ui';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';

const brush = BrushPreset(kind: BrushKind.pencil, width: 7, inkVersion: 1);

List<InkPoint> samples(int count) => [
  for (var i = 0; i < count; i++)
    InkPoint(
      math.sin(i * .3) * 60 - i * .1,
      math.cos(i * .17) * 40,
      time: i * 8,
      pressure: .1 + (i % 9) / 10,
      tilt: (i % 12) * .12,
      orientation: i * .8,
    ),
];

Future<Uint8List> pixels(Iterable<(Offset, double)> dots) async {
  final recorder = PictureRecorder();
  final canvas = Canvas(recorder)..translate(110, 70);
  final paint = Paint()..color = const Color(0x25333333);
  for (final dot in dots) {
    canvas.drawCircle(dot.$1, dot.$2, paint);
  }
  final picture = recorder.endRecording();
  final image = await picture.toImage(240, 150);
  final bytes = await image.toByteData(format: ImageByteFormat.rawRgba);
  final result = Uint8List.fromList(bytes!.buffer.asUint8List());
  image.dispose();
  picture.dispose();
  return result;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('rendered pencil texture matches existing batch output', () async {
    final points = samples(70);
    final builder = InkGrainBuilder(brush);
    for (final point in points) {
      builder.add(point);
    }
    final object = NoteObject(
      id: 'grain',
      type: ObjectType.ink,
      points: points,
      brush: brush.kind,
      strokeWidth: brush.width,
    );
    expect(await pixels(builder.dots), await pixels(inkGrainDots(object)));
  });

  test('1500-point grain generation benchmark', () {
    final points = samples(1500);
    final history = <InkPoint>[];
    final old = Stopwatch()..start();
    var oldDots = 0;
    for (var i = 0; i < points.length; i++) {
      history.add(points[i]);
      if (i % 4 == 0) {
        oldDots += inkGrainDots(createInkStroke(history, brush)).length;
      }
    }
    old.stop();
    final builder = InkGrainBuilder(brush);
    final incremental = Stopwatch()..start();
    for (final point in points) {
      builder.add(point);
    }
    incremental.stop();
    // Timing is diagnostic, not a noisy CI threshold or a device FPS claim.
    // ignore: avoid_print
    print(
      'grain 1500 samples: batch ${old.elapsedMicroseconds} us, '
      'incremental ${incremental.elapsedMicroseconds} us; '
      'old emitted $oldDots, new computed ${builder.generatedDots}',
    );
    expect(builder.generatedDots, lessThan(1500));
  });

  test('every prefix matches batch grain including duplicate up samples', () {
    final builder = InkGrainBuilder(brush);
    final points = <InkPoint>[];
    for (final p in samples(130)) {
      for (final point in [p, p.copyWith(time: p.time + 1)]) {
        points.add(point);
        builder.add(point);
        final object = createInkStroke(points, brush);
        final expected = inkGrainDots(object).toList();
        expect(builder.dots.length, expected.length);
        for (var i = 0; i < expected.length; i++) {
          expect(
            (builder.dots[i].$1 - expected[i].$1 - object.position).distance,
            lessThan(1e-8),
          );
          expect(builder.dots[i].$2, closeTo(expected[i].$2, 1e-9));
        }
      }
    }
    expect(builder.sampleCount, 130);
  });

  test('linear geometry work and read-only zero-copy frame view', () {
    final builder = InkGrainBuilder(brush);
    final view = builder.dots;
    for (final point in samples(10000)) {
      builder.add(point);
      expect(identical(view, builder.dots), isTrue);
    }
    expect(builder.generatedDots, lessThan(10000));
    expect(view.length, 3334);
    expect(() => view.add((Offset.zero, 1)), throwsUnsupportedError);
    builder.clear();
    expect(view, isEmpty);
    expect(builder.sampleCount, 0);
    expect(builder.generatedDots, 0);
    builder.add(const InkPoint(40, 50));
    expect(view.length, 1);
  });

  test('non-pencil and narrow pencil produce no grain', () {
    for (final preset in [
      const BrushPreset(kind: BrushKind.pencil, width: 1.5),
      const BrushPreset(kind: BrushKind.brush, width: 8),
      const BrushPreset(kind: BrushKind.highlighter, width: 8),
    ]) {
      final builder = InkGrainBuilder(preset);
      for (final point in samples(12)) {
        builder.add(point);
      }
      expect(builder.dots, isEmpty);
      expect(builder.generatedDots, 0);
    }
  });
}
