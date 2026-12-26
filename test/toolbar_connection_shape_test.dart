import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/ui/toolbar_popover.dart';
import 'package:lightweight_notes/ui/toolbar_connected_glass.dart';
import 'package:lightweight_notes/ui/note_menu.dart' show NoteGlassSurface;

void main() {
  testWidgets('two-row panel retains a full-width rounded connection', (
    tester,
  ) async {
    const anchor = Offset(364, 126);
    const panel = Rect.fromLTWH(80, 80, 240, 92);
    final path = connectedToolbarPanelPath(anchor, panel, true);
    // At a 92-high two-row menu the 26 outer corners leave room for a
    // 32-wide neck and 4-radius concave joins, without reducing the source.
    expect(path.contains(const Offset(321, 111)), isTrue);
    expect(path.contains(const Offset(321, 141)), isTrue);
    expect(path.contains(const Offset(364, 110.1)), isTrue);
    expect(path.contains(const Offset(364, 109.9)), isFalse);
    await tester.runAsync(() async {
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      canvas.drawColor(const Color(0xfffaf8f5), BlendMode.src);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          const Rect.fromLTWH(336, 50, 56, 180),
          const Radius.circular(28),
        ),
        Paint()..color = const Color(0xff626262),
      );
      canvas.drawPath(path, Paint()..color = const Color(0xff626262));
      canvas.drawPath(
        path,
        Paint()
          ..color = const Color(0xff3b82f6)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2,
      );
      final picture = recorder.endRecording();
      final image = await picture.toImage(480, 280);
      try {
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        final outputFile = File(
          'artifacts/reports/verification/toolbar-capture-fixes/compact-two-row-connection.png',
        );
        await outputFile.parent.create(recursive: true);
        await outputFile.writeAsBytes(bytes!.buffer.asUint8List());
      } finally {
        image.dispose();
        picture.dispose();
      }
    });
  });

  test('thin region connection has no source cap', () {
    const source = Rect.fromLTWH(100, 100, 10, 10);
    final path = connectedToolbarPanelPath(
      source.bottomCenter,
      const Rect.fromLTWH(25, 138, 160, 120),
      false,
      highlightRadius: source.width / 2,
      roundedSource: false,
    );
    expect(path.getBounds().top, source.bottom);
    expect(path.contains(const Offset(105, 108)), isFalse);
    expect(path.contains(const Offset(98, 108)), isFalse);
    expect(path.contains(const Offset(105, 114)), isTrue);
  });

  for (final direction in ['down', 'up', 'right', 'left']) {
    test('end-aligned connection has a continuous tangent $direction', () {
      final horizontal = direction == 'left' || direction == 'right';
      final normal = switch (direction) {
        'up' => const Offset(0, -1),
        'left' => const Offset(-1, 0),
        'right' => const Offset(1, 0),
        _ => const Offset(0, 1),
      };
      final tangent = horizontal ? const Offset(0, 1) : const Offset(1, 0);
      const origin = Offset(250, 250);
      Offset map(double x, double y) => origin + tangent * x + normal * y;
      final panel = Rect.fromPoints(map(-121, 40), map(39, 360));
      final path = connectedToolbarPanelPath(origin, panel, horizontal);
      final body = RRect.fromRectAndRadius(panel, const Radius.circular(26));
      for (var u = -120.5; u < 39; u += 2) {
        for (var v = 40.5; v < 66; v += 2) {
          expect(
            path.contains(map(u, v)),
            body.contains(map(u, v)),
            reason: 'neck must not distort the outside body corner at $u,$v',
          );
        }
      }
      final contour = path.computeMetrics().single;
      ui.Tangent? previous;
      for (var distance = .25; distance < contour.length; distance += .25) {
        final current = contour.getTangentForOffset(distance)!;
        if (previous != null) {
          final a = previous.vector, b = current.vector;
          final dot = (a.dx * b.dx + a.dy * b.dy) / (a.distance * b.distance);
          expect(dot, greaterThan(.98), reason: 'no square ledge at $distance');
        }
        previous = current;
      }
    });

    test('neck has concave fillets $direction', () {
      final horizontal = direction == 'left' || direction == 'right';
      final normal = switch (direction) {
        'up' => const Offset(0, -1),
        'left' => const Offset(-1, 0),
        'right' => const Offset(1, 0),
        _ => const Offset(0, 1),
      };
      final tangent = horizontal ? const Offset(0, 1) : const Offset(1, 0);
      const origin = Offset(250, 250);
      Offset map(double x, double y) => origin + tangent * x + normal * y;
      final panel = Rect.fromPoints(map(-100, 70), map(100, 230));
      final path = connectedToolbarPanelPath(origin, panel, horizontal);
      for (final sign in [-1.0, 1.0]) {
        expect(
          path.contains(map(sign * 18, 68)),
          isTrue,
          reason: 'fillet fills the sharp neck-panel recess',
        );
        expect(
          path.contains(map(sign * 22, 64)),
          isFalse,
          reason: 'outside the arc remains outside the glass',
        );
      }
      expect(path.contains(origin), isTrue);
      expect(path.contains(map(0, -16.1)), isFalse);
      expect(path.contains(map(0, -15.9)), isTrue);
    });
  }

  testWidgets(
    'hidden connection cannot escape rounded toolbar; fade is shared',
    (tester) async {
      tester.view.physicalSize = const Size(420, 300);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final changes = ValueNotifier(0), capture = GlobalKey();
      var opacity = 0.0, hasPanel = true;
      late StateSetter update;
      const toolbar = Rect.fromLTWH(40, 40, 340, 56);
      ConnectedToolbarGeometry geometry() => ConnectedToolbarGeometry(
        const Offset(50, 68),
        const Rect.fromLTWH(0, 124, 180, 120),
        toolbar,
        Offset.zero,
        1,
        hasPanel: hasPanel,
      );
      Path bar(Rect r) =>
          Path()
            ..addRRect(RRect.fromRectAndRadius(r, const Radius.circular(28)));
      // Mount the production shared material, including its live clip callbacks.
      await tester.pumpWidget(
        MaterialApp(
          home: RepaintBoundary(
            key: capture,
            child: StatefulBuilder(
              builder: (context, set) {
                update = set;
                return Stack(
                  fit: StackFit.expand,
                  children: [
                    const ColoredBox(color: Colors.white),
                    ConnectedToolbarGlass(
                      geometry: geometry,
                      toolbarPath: bar,
                      horizontal: false,
                      opacity: () => opacity,
                      changes: changes,
                      color: const Color(0x9e1c1c1e),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      );
      Future<img.Image> frame(String name) async =>
          (await tester.runAsync(() async {
            final image =
                await (capture.currentContext!.findRenderObject()
                        as RenderRepaintBoundary)
                    .toImage();
            try {
              final data = await image.toByteData(
                format: ui.ImageByteFormat.rawRgba,
              );
              final output = img.Image.fromBytes(
                width: image.width,
                height: image.height,
                bytes: data!.buffer,
                numChannels: 4,
                order: img.ChannelOrder.rgba,
              );
              final dir = Directory(
                'artifacts/reports/verification/toolbar-junction-20261123',
              );
              await dir.create(recursive: true);
              await File('${dir.path}/$name.jpg')
                  .writeAsBytes(img.encodeJpg(output, quality: 88));
              return output;
            } finally {
              image.dispose();
            }
          }))!;
      await tester.pump();
      final hidden = await frame('hidden');
      update(() => hasPanel = false);
      changes.value++;
      await tester.pump();
      final bare = await frame('bare-toolbar');
      expect(hidden.getBytes(), orderedEquals(bare.getBytes()));
      update(() {
        hasPanel = true;
        opacity = 1;
      });
      changes.value++;
      await tester.pump();
      final open = await frame('open');
      update(() => opacity = .25);
      changes.value++;
      await tester.pump();
      final quarter = await frame('quarter');
      final p = quarter.getPixel(41, 55), full = open.getPixel(41, 55);
      expect(bare.getPixel(41, 55).r, 255);
      // Tone strength and tint alpha both follow reveal, so their composition
      // is quadratic rather than an interpolation of the final RGB pixel.
      // The white backdrop must nevertheless have the same tone near the bar
      // and in the panel, without sampling an already tone-mapped toolbar.
      final tone = NoteGlassSurface.toneMappedColor(
        Colors.white,
        progress: .25,
        brightness: Brightness.light,
      );
      const tint = Color(0x9e1c1c1e);
      final channels = [tone.r, tone.g, tone.b];
      final tintChannels = [tint.r, tint.g, tint.b];
      for (var c = 0; c < 3; c++) {
        final expected =
            255 *
            (channels[c] * (1 - tint.a * .25) + tintChannels[c] * tint.a * .25);
        expect(p[c], closeTo(expected, 3));
        expect(p[c], closeTo(quarter.getPixel(90, 180)[c], 3));
        expect(full[c], lessThan(p[c]));
      }
      // Geometry-only notifications must also observe the hidden state, even
      // without rebuilding the widget that previously used unified glass.
      opacity = 0;
      changes.value++;
      await tester.pump();
      expect(
        (await frame('hidden-after-fade')).getBytes(),
        orderedEquals(bare.getBytes()),
      );
      await tester.pumpWidget(const SizedBox());
      changes.dispose();
    },
  );
}
