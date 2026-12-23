import 'dart:io';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final version in [5, 6]) {
    test(
      'v$version engages the side earlier with identical end stops',
      () async {
        final recorder = PictureRecorder(), canvasSize = const Size(660, 390);
        final canvas = Canvas(recorder)
          ..drawColor(const Color(0xffffffff), BlendMode.src);
        for (final (row, kind) in [
          BrushKind.pencil,
          BrushKind.brush,
          BrushKind.highlighter,
        ].indexed) {
          final current = BrushPreset(
            kind: kind,
            inkVersion: version,
            width: kind == BrushKind.brush ? 5 : 9,
            color: [0xff247aa3, 0xff18181a, 0xffffb900][row],
          );
          final old = current.copyWith(inkVersion: version - 1);
          for (final angle in [0.0, math.pi / 2]) {
            final point = InkPoint(0, 0, tilt: angle);
            if (version == 6) {
              expect(
                materialTiltAngle(point, current),
                closeTo(
                  math.min(math.pi / 2, 3 * materialTiltAngle(point, old)),
                  1e-12,
                ),
              );
            }
            expect(
              inkPointWidth(point, null, current),
              closeTo(inkPointWidth(point, null, old), 1e-8),
            );
            expect(
              inkDensity(point, current),
              closeTo(inkDensity(point, old), 1e-8),
            );
          }
          for (final degrees in [5, 15, 24, 25, 30, 45, 60]) {
            final point = InkPoint(0, 0, tilt: degrees * math.pi / 180);
            if (version == 6) {
              expect(
                materialTiltAngle(point, current),
                closeTo(
                  math.min(math.pi / 2, 3 * materialTiltAngle(point, old)),
                  1e-12,
                ),
              );
            }
            expect(
              inkPointWidth(point, null, current),
              greaterThan(inkPointWidth(point, null, old)),
            );
            if (kind != BrushKind.highlighter) {
              expect(
                inkDensity(point, current),
                lessThan(inkDensity(point, old)),
              );
            }
            expect(
              inkPointWidth(point, null, current.copyWith(tiltEnabled: false)),
              inkPointWidth(const InkPoint(0, 0), null, current),
            );
          }
          for (final (col, brush) in [old, current].indexed) {
            for (final (line, deg)
                in (version == 5 ? [0, 30, 60] : [0, 10, 25]).indexed) {
              final builder = InkOutlineBuilder(brush);
              for (var i = 0; i < 100; i++) {
                builder.add(
                  InkPoint(
                    20 + col * 330 + i * 2.9,
                    20 + row * 130 + line * 41 + 4 * math.sin(i / 10),
                    time: i * 8,
                    pressure: .65,
                    tilt: deg * math.pi / 180,
                  ),
                );
              }
              paintInkOutline(canvas, builder, brush);
            }
          }
        }
        final picture = recorder.endRecording();
        final image = await picture.toImage(
          canvasSize.width.toInt(),
          canvasSize.height.toInt(),
        );
        final data = await image.toByteData(format: ImageByteFormat.png);
        await File('build/v${version - 1}-v$version-angles.png')
            .writeAsBytes(data!.buffer.asUint8List());
        picture.dispose();
        image.dispose();
      },
    );
  }
}
