import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const brush = BrushPreset(
    kind: BrushKind.brush,
    color: 0xff174983,
    width: 14,
    opacity: .62,
  );
  final points = [
    for (var i = 0; i < 16; i++)
      InkPoint(
        25 + (i < 8 ? i : 15 - i) * 15,
        45 + math.sin(i * .6) * 20,
        time: i * 9,
        pressure: .15 + (i % 5) * .16,
        tilt: (i % 7) * .24,
        orientation: i * .35,
      ),
  ];
  test('every incremental prefix preserves original tilt raster', () async {
    final recorder = PictureRecorder();
    final canvas = Canvas(recorder);
    final builder = InkOutlineBuilder(brush);
    for (var i = 0; i < points.length; i++) {
      builder.add(points[i]);
      if (i % 3 == 0) builder.add(points[i].copyWith(time: points[i].time + 1));
      canvas.save();
      canvas.translate((i % 4) * 160.0, (i ~/ 4) * 100.0);
      paintInkOutline(canvas, builder, brush);
      canvas.restore();
    }
    final picture = recorder.endRecording();
    final image = await picture.toImage(640, 400);
    await expectLater(image, matchesGoldenFile('goldens/tilt-prefixes.png'));
    image.dispose();
    picture.dispose();
    builder.clear();
    expect(builder.tonePaths.every((p) => p.getBounds() == Rect.zero), isTrue);
    Future<List<int>> raster(InkOutlineBuilder value) async {
      final r = PictureRecorder();
      paintInkOutline(Canvas(r), value, brush);
      final p = r.endRecording();
      final i = await p.toImage(160, 100);
      final bytes = (await i.toByteData(format: ImageByteFormat.rawRgba))!
          .buffer
          .asUint8List()
          .toList();
      i.dispose();
      p.dispose();
      return bytes;
    }

    final fresh = InkOutlineBuilder(brush);
    for (final point in points.reversed) {
      builder.add(point);
      fresh.add(point);
    }
    expect(await raster(builder), await raster(fresh));
  });
  test('tilt construction benchmark', () {
    final times = <int>[];
    for (var round = 0; round < 4; round++) {
      final b = InkOutlineBuilder(brush);
      final timer = Stopwatch()..start();
      for (var i = 0; i < 2500; i++) {
        b.add(
          InkPoint(
            i * .13,
            40 + math.sin(i * .1) * 20,
            time: i * 8,
            pressure: .2 + (i % 5) * .15,
            tilt: (i % 20) * .075,
            orientation: i * .01,
          ),
        );
      }
      timer.stop();
      times.add(timer.elapsedMicroseconds);
      expect(b.geometryEdges, lessThanOrEqualTo(2500 * 65));
    }
    // Diagnostic native construction only, not a browser frame-rate assertion.
    // ignore: avoid_print
    print('TILT_CONSTRUCTION_US $times');
  });
}
