import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:lightweight_notes/ui/floating_toolbar.dart';
import 'package:lightweight_notes/ui/toolbar_connected_glass.dart';

void main() {
  testWidgets('hidden panel material leaves no stub during dock rotation', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(900, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      await (FontLoader('packages/lucide_icons_flutter/Lucide')..addFont(
            rootBundle.load('packages/lucide_icons_flutter/assets/lucide.ttf'),
          ))
          .load();
    });
    final capture = GlobalKey(), source = GlobalKey();
    var dock = 'top';
    late StateSetter update;
    await tester.pumpWidget(
      MaterialApp(
        home: RepaintBoundary(
          key: capture,
          child: StatefulBuilder(
            builder: (context, set) {
              update = set;
              return ColoredBox(
                color: Colors.white,
                child: FloatingToolbar(
                  dock: dock,
                  position: const Offset(.35, .25),
                  onPlacementChanged: (_) {},
                  propertyAnchorKey: source,
                  properties: const SizedBox(width: 220, height: 150),
                  children: [
                    for (var i = 0; i < 8; i++)
                      SizedBox(
                        key: i == 2 ? source : null,
                        width: 44,
                        height: 44,
                        child: const Icon(
                          LucideIcons.penLine,
                          color: Colors.white,
                        ),
                      ),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    var checked = 0;
    for (final target in ['left', 'bottom', 'right']) {
      update(() => dock = target);
      await tester.pump();
      for (var step = 0; step < 23; step++) {
        await tester.pump(const Duration(milliseconds: 24));
        final glasses = find.byType(ConnectedToolbarGlass);
        if (glasses.evaluate().isEmpty) continue;
        final glass = tester.widget<ConnectedToolbarGlass>(glasses.first);
        final geometry = glass.geometry();
        if (geometry == null || glass.opacity() != 0) continue;
        final path = glass
            .toolbarPath(geometry.toolbar)
            .shift(geometry.globalOrigin);
        final frame = checked++;
        await tester.runAsync(() async {
          final image =
              await (capture.currentContext!.findRenderObject()
                      as RenderRepaintBoundary)
                  .toImage();
          try {
            final data = (await image.toByteData(
              format: ui.ImageByteFormat.rawRgba,
            ))!;
            final pixels = data.buffer.asUint8List();
            var leaked = 0;
            // Allow the antialiased one-pixel toolbar edge; all other material
            // must be inside the current, potentially diagonal toolbar path.
            for (var y = 2; y < image.height - 2; y += 2) {
              for (var x = 2; x < image.width - 2; x += 2) {
                final offset = (y * image.width + x) * 4;
                if (pixels[offset] >= 250 &&
                    pixels[offset + 1] >= 250 &&
                    pixels[offset + 2] >= 250) {
                  continue;
                }
                var near = false;
                for (final dx in [-1.5, 0.0, 1.5]) {
                  for (final dy in [-1.5, 0.0, 1.5]) {
                    if (path.contains(Offset(x + dx, y + dy))) near = true;
                  }
                }
                if (!near) leaked++;
              }
            }
            final output = img.Image.fromBytes(
              width: image.width,
              height: image.height,
              bytes: data.buffer,
              numChannels: 4,
              order: img.ChannelOrder.rgba,
            );
            final dir = Directory(
              'artifacts/reports/verification/toolbar-junction-20261123/rotation',
            );
            await dir.create(recursive: true);
            if (frame % 3 == 0) {
              await File('${dir.path}/$target-$step.jpg')
                  .writeAsBytes(img.encodeJpg(output, quality: 84));
            }
            expect(
              leaked,
              0,
              reason: '$target frame $step has material outside the bar',
            );
          } finally {
            image.dispose();
          }
        });
      }
      await tester.pumpAndSettle();
    }
    expect(checked, greaterThan(6));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
