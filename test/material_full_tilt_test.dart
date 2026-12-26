import 'dart:io';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/geometry.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'new brush widths expand the side increment without widening upright ink',
    () {
      for (final kind in BrushKind.values) {
        final before = BrushPreset(kind: kind, width: 5, inkVersion: 9);
        final after = before.copyWith(inkVersion: currentInkVersion);
        final spread = switch (kind) {
          BrushKind.brush => 2.0,
          BrushKind.highlighter => 1.5,
          _ => 1.0,
        };
        for (final pressure in [0.0, .25, .5, .8, 1.0]) {
          final upright = InkPoint(0, 0, pressure: pressure);
          final side = InkPoint(0, 0, pressure: pressure, tilt: math.pi / 2);
          final base = inkPointWidth(upright, null, before);
          expect(inkPointWidth(upright, null, after), closeTo(base, 1e-10));
          expect(
            inkPointWidth(side, null, after),
            closeTo(
              base + spread * (inkPointWidth(side, null, before) - base),
              1e-10,
            ),
          );
          if (spread > 1) {
            expect(
              inkPointWidth(side, null, after) / 2,
              lessThanOrEqualTo(after.width * inkRadiusFactor(after) + 1e-10),
            );
          }
          final disabled = after.copyWith(tiltEnabled: false);
          expect(inkPointWidth(side, null, disabled), closeTo(base, 1e-10));
        }
      }
    },
  );

  test('brush opens earlier and separates light and heavy pressure more', () {
    const before = BrushPreset(kind: BrushKind.brush, width: 5, inkVersion: 9);
    final after = before.copyWith(inkVersion: currentInkVersion);
    const sample = InkPoint(0, 0, pressure: .5, tilt: math.pi / 6);
    const upright = InkPoint(0, 0, pressure: .5);
    final base = inkPointWidth(upright, null, before);
    expect(
      inkPointWidth(sample, null, after) - base,
      greaterThan(2 * (inkPointWidth(sample, null, before) - base)),
    );
    double contrast(BrushPreset brush) =>
        inkDensity(sample.copyWith(pressure: .75), brush) -
        inkDensity(sample.copyWith(pressure: .25), brush);
    expect(contrast(after), greaterThan(contrast(before)));
    final disabled = after.copyWith(pressureEnabled: false);
    expect(contrast(disabled), 0);
  });
  test('physical tilt keeps changing to 90 degrees; low pencil angles retain pressure', () async {
    final picture = PictureRecorder(),
        canvas = Canvas(picture)
          ..drawColor(const Color(0xffffffff), BlendMode.src);
    for (final kind in [
      BrushKind.pencil,
      BrushKind.brush,
      BrushKind.highlighter,
    ]) {
      final pen = BrushPreset(kind: kind, width: 5);
      var prev = 0.0;
      for (var degree = 0; degree <= 90; degree++) {
        final p = InkPoint(0, 0, pressure: .7, tilt: degree * math.pi / 180);
        final width = inkPointWidth(p, null, pen);
        expect(width, greaterThan(prev));
        prev = width;
      }
    }
    const graphite = BrushPreset(
      kind: BrushKind.pencil,
      width: 5,
      color: 0xff214b69,
    );
    for (final (col, pressure) in [.25, .85].indexed) {
      for (final (row, deg) in [0, 15, 30, 45, 60, 75, 90].indexed) {
        final y = 22.0 + row * 42;
        final builder = InkOutlineBuilder(graphite);
        for (var i = 0; i < 75; i++) {
          builder.add(
            InkPoint(
              16 + col * 250 + i * 2.9,
              y + 3 * math.sin(i / 11),
              time: i * 7,
              pressure: pressure,
              tilt: deg * math.pi / 180,
            ),
          );
        }
        paintInkOutline(canvas, builder, graphite);
      }
    }
    final pic = picture.endRecording(), im = await pic.toImage(500, 305);
    final raw = (await im.toByteData(format: ImageByteFormat.rawRgba))!;
    double darkness(int col, int row) {
      var sum = 0.0;
      for (var i = 5; i < 70; i++) {
        final x = (16 + col * 250 + i * 2.9).round(),
            y = (22 + row * 42 + 3 * math.sin(i / 11)).round();
        sum += 255 - raw.getUint8(4 * (y * 500 + x));
      }
      return sum / 65;
    }

    final lowLight = darkness(0, 1),
        lowHeavy = darkness(1, 1),
        side = darkness(1, 6);
    print(
      '15deg graphite light/heavy: $lowLight/$lowHeavy, 90deg heavy: $side',
    );
    expect(lowHeavy, greaterThan(lowLight * 1.6));
    expect(lowHeavy, greaterThan(side * 2));
    final output = File('artifacts/reports/legacy-build-root/physical-tilt.png');
    await output.parent.create(recursive: true);
    await output.writeAsBytes(
      (await im.toByteData(format: ImageByteFormat.png))!.buffer.asUint8List(),
    );
    im.dispose();
    pic.dispose();
  });
}
