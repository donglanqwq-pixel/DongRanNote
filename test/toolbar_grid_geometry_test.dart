import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:lightweight_notes/ui/floating_toolbar.dart';
import 'package:lightweight_notes/ui/input_tool_button.dart';
import 'package:lightweight_notes/ui/toolbar_metrics.dart';

void main() {
  for (final width in [390.0, 1180.0]) {
    for (final vertical in [false, true]) {
      testWidgets(
        'actual highlights are smaller than hit cells and secondary pitch is fixed $width vertical=$vertical',
        (tester) async {
          tester.view.physicalSize = Size(width, 844);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          await tester.runAsync(() async {
            await (FontLoader('packages/lucide_icons_flutter/Lucide')..addFont(
                  rootBundle.load(
                    'packages/lucide_icons_flutter/assets/lucide.ttf',
                  ),
                ))
                .load();
          });
          final boundary = GlobalKey();
          await tester.pumpWidget(
            MaterialApp(
              debugShowCheckedModeBanner: false,
              home: RepaintBoundary(
                key: boundary,
                child: Scaffold(
                  backgroundColor: const Color(0xff16171b),
                  body: FloatingToolbar(
                    dock: vertical ? 'left' : 'top',
                    onPlacementChanged: (_) {},
                    secondaryChildren: [
                      for (var i = 0; i < 16; i++)
                        IconButton(
                          key: ValueKey('secondary-$i'),
                          onPressed: () {},
                          icon: const Icon(LucideIcons.square),
                        ),
                    ],
                    children: [
                      for (var i = 0; i < 10; i++)
                        InputToolButton(
                          key: ValueKey('primary-$i'),
                          icon: LucideIcons.penLine,
                          label: 'pen-$i',
                          pencilSelected: true,
                          fingerSelected: false,
                          onSelected: (_) {},
                          onLongPress: () {},
                        ),
                    ],
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          Rect material(String key) => tester.getRect(
            find
                .descendant(
                  of: find.byKey(ValueKey(key)),
                  matching: find.byType(Material),
                )
                .last,
          );
          for (var i = 0; i < 10; i++) {
            final rect = material('primary-$i');
            expect(rect.width, closeTo(toolbarHighlightDiameter, .001));
            expect(rect.height, closeTo(toolbarHighlightDiameter, .001));
            final hit = tester.getSize(find.byKey(ValueKey('primary-$i')));
            expect(hit.width, greaterThanOrEqualTo(44));
            expect(hit.height, greaterThanOrEqualTo(44));
          }
          final a = material('primary-0'), b = material('primary-1');
          expect(
            vertical ? b.top - a.bottom : b.left - a.right,
            greaterThanOrEqualTo(11.99),
          );
          final divider = tester.getRect(
            find.byKey(const ValueKey('toolbar-row-divider')),
          );
          expect(
            vertical ? divider.left - a.right : divider.top - a.bottom,
            greaterThan(0),
          );
          final row = tester.getRect(
            find.byKey(const ValueKey('toolbar-secondary-actions')),
          );
          const extent = 44.0;
          const content = 16 * extent;
          final room = vertical ? row.height : row.width;
          final rowStart = vertical ? row.top : row.left;
          final rowEnd = vertical ? row.bottom : row.right;
          final centers = <double>[];
          for (var i = 0; i < 16; i++) {
            final rect = material('secondary-$i');
            expect(rect.width, closeTo(toolbarHighlightDiameter, .001));
            expect(rect.height, closeTo(toolbarHighlightDiameter, .001));
            centers.add(vertical ? rect.center.dy : rect.center.dx);
          }
          for (var i = 1; i < centers.length; i++) {
            expect(
              centers[i] - centers[i - 1],
              closeTo(extent, .01),
              reason: 'fixed pitch between secondary ${i - 1} and $i',
            );
          }
          if (room >= content - .01) {
            expect(centers.last, closeTo(rowEnd - extent / 2, .01));
            expect(
              centers.first - rowStart,
              closeTo(room - content + extent / 2, .01),
            );
          } else {
            expect(centers.first, closeTo(rowStart + extent / 2, .01));
          }
          final mainStart = tester.getCenter(
            find.byKey(const ValueKey('primary-0')),
          );
          await tester.drag(
            find.byKey(const ValueKey('toolbar-secondary-actions')),
            vertical ? const Offset(0, -1000) : const Offset(-1000, 0),
          );
          await tester.pumpAndSettle();
          expect(
            tester.getCenter(find.byKey(const ValueKey('primary-0'))),
            mainStart,
          );
          final lastAfter = vertical
              ? material('secondary-15').center.dy
              : material('secondary-15').center.dx;
          expect(lastAfter, closeTo(rowEnd - extent / 2, .01));
          await tester.runAsync(() async {
            final image =
                await (boundary.currentContext!.findRenderObject()
                        as RenderRepaintBoundary)
                    .toImage();
            final bytes = (await image.toByteData(
              format: ui.ImageByteFormat.png,
            ))!.buffer.asUint8List();
            final file = File(
              'artifacts/reports/verification/external-toolbar-right-20261116/shots/grid-highlight-$width-$vertical.jpg',
            );
            await file.parent.create(recursive: true);
            await file.writeAsBytes(
              img.encodeJpg(img.decodePng(bytes)!, quality: 85),
            );
            image.dispose();
          });
          expect(tester.takeException(), isNull);
        },
      );
    }
  }
  for (final brightness in Brightness.values) {
    testWidgets('blue cap and connected glass match ${brightness.name}', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(900, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final pen = GlobalKey(), boundary = GlobalKey();
      late StateSetter setVisibility;
      var visible = true;
      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: ThemeData(brightness: brightness),
          home: RepaintBoundary(
            key: boundary,
            child: Scaffold(
              body: StatefulBuilder(
                builder: (context, setState) {
                  setVisibility = setState;
                  return FloatingToolbar(
                    position: const Offset(.3, .2),
                    propertyAnchorKey: pen,
                    onPlacementChanged: (_) {},
                    properties: visible
                        ? const SizedBox(
                            key: ValueKey('inline-pen-properties'),
                            width: 220,
                            height: 120,
                          )
                        : null,
                    children: [
                      for (var i = 0; i < 3; i++)
                        IconButton(
                          onPressed: () {},
                          icon: const Icon(LucideIcons.undo2),
                        ),
                      InputToolButton(
                        key: pen,
                        icon: LucideIcons.penLine,
                        label: 'pen',
                        pencilSelected: true,
                        fingerSelected: false,
                        propertiesActive: true,
                        onSelected: (_) {},
                        onLongPress: () {},
                      ),
                      for (var i = 0; i < 3; i++)
                        IconButton(
                          onPressed: () {},
                          icon: const Icon(LucideIcons.redo2),
                        ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final material = tester.getRect(
        find
            .descendant(of: find.byKey(pen), matching: find.byType(Material))
            .last,
      );
      expect(material.size, const Size.square(toolbarHighlightDiameter));
      final toolbarBounds = tester.getRect(
        find.byKey(const ValueKey('floating-toolbar')),
      );
      final panelBounds = tester.getRect(
        find.byKey(const ValueKey('toolbar-property-bar')),
      );
      final bridgeX = material.center.dx.round();
      final bridgeY = ((toolbarBounds.bottom + panelBounds.top) / 2).round();
      await tester.runAsync(() async {
        final image =
            await (boundary.currentContext!.findRenderObject()
                    as RenderRepaintBoundary)
                .toImage();
        final rgba = (await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        ))!;
        final pixels = img.Image.fromBytes(
          width: image.width,
          height: image.height,
          bytes: rgba.buffer,
          bytesOffset: rgba.offsetInBytes,
          numChannels: 4,
          order: img.ChannelOrder.rgba,
        );
        bool blue(int x, int y) {
          final p = pixels.getPixel(x, y);
          return p.r < 110 && p.g > 80 && p.g < 180 && p.b > 210;
        }

        final toolbar = toolbarBounds;
        final panel = panelBounds;
        final bridgePixel = pixels.getPixel(bridgeX, bridgeY);
        final toolbarPixel = pixels.getPixel(
          toolbar.center.dx.round(),
          (toolbar.top + 4).round(),
        );
        final panelPixel = pixels.getPixel(
          (panel.left + 6).round(),
          panel.center.dy.round(),
        );
        final debugFile = File(
          'artifacts/reports/verification/frontend-toolbar-round/material-samples.jpg',
        );
        await debugFile.parent.create(recursive: true);
        await debugFile.writeAsBytes(img.encodeJpg(pixels, quality: 88));
        print(
          'MATERIAL bridge=$bridgePixel toolbar=$toolbarPixel panel=$panelPixel toolbarRect=$toolbar panelRect=$panel',
        );
        for (final pixel in [toolbarPixel, panelPixel]) {
          expect((bridgePixel.r - pixel.r).abs(), lessThanOrEqualTo(2));
          expect((bridgePixel.g - pixel.g).abs(), lessThanOrEqualTo(2));
          expect((bridgePixel.b - pixel.b).abs(), lessThanOrEqualTo(2));
        }
        final x = material.center.dx.round();
        final cap = [
          for (
            var y = (material.top - 5).floor();
            y < material.center.dy - 8;
            y++
          )
            if (blue(x, y)) y,
        ];
        expect(cap, isNotEmpty);
        expect(cap.first, closeTo(material.top, 1.5));
        final file = File(
          'artifacts/reports/verification/library-reference/grid/blue-cap-tangent.jpg',
        );
        await file.parent.create(recursive: true);
        await file.writeAsBytes(img.encodeJpg(pixels, quality: 86));
        image.dispose();
      });
      Future<int> bridgeRed() async => (await tester.runAsync(() async {
        final frame =
            await (boundary.currentContext!.findRenderObject()
                    as RenderRepaintBoundary)
                .toImage();
        try {
          final rgba = (await frame.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          ))!;
          return rgba.getUint8((bridgeY * frame.width + bridgeX) * 4);
        } finally {
          frame.dispose();
        }
      }))!;

      final openRed = await bridgeRed();
      setVisibility(() => visible = false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      final firstExitRed = await bridgeRed();
      await tester.pump(const Duration(milliseconds: 64));
      final midExitRed = await bridgeRed();
      await tester.pumpAndSettle();
      final canvasRed = await bridgeRed();
      final backgroundDirection = (canvasRed - openRed).sign;
      int progress(int red) => backgroundDirection * (red - openRed);
      expect(
        progress(firstExitRed),
        greaterThanOrEqualTo(-1),
        reason: 'First exit frame must fade toward the canvas color',
      );
      expect(
        progress(midExitRed),
        greaterThanOrEqualTo(progress(firstExitRed)),
      );
      expect(progress(canvasRed), greaterThan(progress(midExitRed)));
    });
  }
}
