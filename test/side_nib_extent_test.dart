import 'dart:io';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('side nibs reach double v8 at physical full tilt', () async {
    final recorder = PictureRecorder(),
        canvas = Canvas(recorder)
          ..drawColor(const Color(0xffffffff), BlendMode.src);
    for (final (row, kind) in [
      BrushKind.pencil,
      BrushKind.brush,
      BrushKind.highlighter,
    ].indexed) {
      final brush = BrushPreset(
        kind: kind,
        width: 3,
        inkVersion: 9,
        color: [0xff314557, 0xff202228, 0xff279956][row],
      );
      for (final pressure in [.2, .7, 1.0]) {
        final p = InkPoint(0, 0, tilt: math.pi / 2, pressure: pressure);
        final old = brush.copyWith(inkVersion: 8);
        for (final angle in [0, 15, 45, 60]) {
          final low = p.copyWith(tilt: angle * math.pi / 180);
          expect(
            inkPointWidth(low, null, brush),
            closeTo(inkPointWidth(low, null, old), 1e-8),
          );
        }
        expect(
          inkPointWidth(p, null, brush),
          closeTo(2 * inkPointWidth(p, null, old), 1e-8),
        );
        final off = brush.copyWith(tiltEnabled: false);
        expect(
          inkPointWidth(p, null, off),
          inkPointWidth(p.copyWith(tilt: 0), null, off),
        );
      }
      for (final (col, angle) in [0, 15, 45, 60, 75, 85, 90].indexed) {
        final path = InkOutlineBuilder(brush);
        for (var i = 0; i < 72; i++) {
          path.add(
            InkPoint(
              8 + col * 165 + i.toDouble(),
              100 + row * 195.0,
              time: i * 8,
              pressure: .78,
              tilt: angle * math.pi / 180,
            ),
          );
        }
        paintInkOutline(canvas, path, brush);
      }
    }
    final pic = recorder.endRecording(), img = await pic.toImage(1155, 590);
    final output = File('artifacts/reports/legacy-build-root/side-nibs-v9.png');
    await output.parent.create(recursive: true);
    await output.writeAsBytes(
      (await img.toByteData(format: ImageByteFormat.png))!.buffer.asUint8List(),
    );
    img.dispose();
    pic.dispose();
  });
}
