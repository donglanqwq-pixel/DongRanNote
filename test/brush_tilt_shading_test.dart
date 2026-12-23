import 'dart:math' as math;
import 'dart:ui';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';

const brush = BrushPreset(
  kind: BrushKind.brush,
  color: 0xff000000,
  width: 12,
  speedEnabled: false,
);
List<InkPoint> line(double tilt) => [
  for (var i = 0; i <= 20; i++)
    InkPoint(
      20 + i * 5,
      50,
      time: i * 10,
      pressure: .5,
      tilt: tilt,
      orientation: 0,
    ),
];
Future<Uint8List> render(
  List<InkPoint> points,
  BrushPreset preset, {
  bool live = false,
  int width = 160,
}) async {
  final recorder = PictureRecorder();
  final canvas = Canvas(recorder);
  if (live) {
    final builder = InkOutlineBuilder(preset);
    for (final p in points) {
      builder.add(p);
    }
    paintInkOutline(canvas, builder, preset);
  } else {
    final object = createInkStroke(points, preset);
    canvas.translate(object.position.dx, object.position.dy);
    paintInk(canvas, object);
  }
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, 100);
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
    'new tilted brush is wider and lighter, missing tilt remains upright',
    () async {
      final upright = createInkStroke(line(0), brush);
      final tilted = createInkStroke(line(math.pi / 2), brush);
      expect(
        buildInkOutline(tilted).getBounds().height,
        greaterThan(buildInkOutline(upright).getBounds().height * 2),
      );
      final a = await render(line(0), brush),
          b = await render(line(math.pi / 2), brush);
      final center = (50 * 160 + 70) * 4 + 3;
      expect(
        a[center],
        inInclusiveRange(218, 222),
      ); // Half pressure on the upright v8 nib.
      expect(b[center], inInclusiveRange(113, 116));
      final disabled = await render(
        line(math.pi / 2),
        brush.copyWith(tiltEnabled: false),
      );
      expect(disabled[center], 255);
    },
  );
  test(
    'legacy strokes keep shading off through serialization and partial erase',
    () {
      final longLine = line(1.4).map((p) => p.copyWith(x: p.x * 5)).toList();
      final legacyJson = createInkStroke(longLine, brush).toJson()
        ..remove('tiltShading');
      final old = NoteObject.fromJson(legacyJson);
      expect(old.tiltShading, isFalse);
      expect(old.brushPreset.tiltShading, isFalse);
      expect(old.copyWith(opacity: .4).tiltShading, isFalse);
      expect(NoteObject.fromJson(old.toJson()).tiltShading, isFalse);
      final recreated = createInkStroke(old.points, old.brushPreset);
      expect(recreated.tiltShading, isFalse);
      final fresh = createInkStroke(longLine, brush);
      expect(NoteObject.fromJson(fresh.toJson()).tiltShading, isTrue);
      for (final original in [old, fresh]) {
        final erased = eraseInkObjects(
          [original],
          [const Offset(350, 20), const Offset(350, 80)],
          radius: 2,
        );
        expect(erased.changed, isTrue);
        expect(erased.objects.length, greaterThan(1));
        expect(
          erased.objects.every((p) => p.tiltShading == original.tiltShading),
          isTrue,
        );
      }
    },
  );
  test(
    'local density varies within a stroke and survives live-to-commit',
    () async {
      final points = [
        for (var i = 0; i <= 20; i++)
          InkPoint(
            20 + i * 24,
            50,
            time: i * 10,
            pressure: .5,
            tilt: i < 8
                ? 0
                : i > 12
                ? math.pi / 2
                : (i - 8) * math.pi / 8,
            orientation: 0,
          ),
      ];
      final live = await render(points, brush, width: 640),
          committed = await render(points, brush, live: true, width: 640);
      var changed = 0;
      for (var i = 0; i < live.length; i++) {
        if ((live[i] - committed[i]).abs() > 2) changed++;
      }
      expect(changed, 0);
      expect(live[(50 * 640 + 35) * 4 + 3], inInclusiveRange(218, 222));
      expect(live[(50 * 640 + 455) * 4 + 3], lessThan(130));
    },
  );
  test(
    'wash shading does not build up with duplicate or retraced samples',
    () async {
      final once = line(1.2);
      final twice = [
        ...once,
        ...once.reversed.map((p) => p.copyWith(time: 400 - p.time)),
      ];
      final a = await render(once, brush.copyWith(opacity: .6));
      final b = await render(twice, brush.copyWith(opacity: .6));
      expect(a[(50 * 160 + 70) * 4 + 3], b[(50 * 160 + 70) * 4 + 3]);
      final builder = InkOutlineBuilder(brush);
      for (var i = 0; i < 10000; i++) {
        builder.add(InkPoint(i * .1, 50, time: i * 8, tilt: (i % 20) * .07));
      }
      expect(builder.tonePaths.length, inkMaterialToneCount);
      expect(
        builder.totalGeometryEdges,
        lessThan(10000 * 66 * inkMaterialToneCount),
      );
      builder.clear();
      expect(builder.sampleCount, 0);
      expect(
        builder.tonePaths.every((p) => p.getBounds() == Rect.zero),
        isTrue,
      );
    },
  );
}
