import 'support/font_fixtures.dart';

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

void main() {
  for (final width in [390.0, 1180.0]) {
    testWidgets(
      'left-right side switching keeps grip and settles measured property layout width=$width',
      (tester) async {
        tester.view.physicalSize = Size(width, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.runAsync(() async {
          for (final f in {
            'NotoSansSC': 'assets/fonts/NotoSansSC-Regular.ttf',
            'packages/lucide_icons_flutter/Lucide':
                'packages/lucide_icons_flutter/assets/lucide.ttf',
          }.entries) {
            await (FontLoader(f.key)..addFont(loadFontFixture(f.value))).load();
          }
        });
        final pen = GlobalKey(), boundary = GlobalKey();
        final saved = <ToolbarPlacement>[];
        await tester.pumpWidget(
          MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: ThemeData(
              brightness: Brightness.dark,
              fontFamily: 'NotoSansSC',
            ),
            home: RepaintBoundary(
              key: boundary,
              child: Scaffold(
                body: FloatingToolbar(
                  dock: 'left',
                  position: const Offset(0, .25),
                  onPlacementChanged: saved.add,
                  propertyAnchorKey: pen,
                  properties: const SizedBox(
                    key: ValueKey('inline-pen-properties'),
                    width: 220,
                    height: 120,
                    child: Center(child: Text('H / S / L')),
                  ),
                  secondaryChildren: [
                    for (var i = 0; i < 8; i++)
                      IconButton(
                        onPressed: () {},
                        icon: const Icon(LucideIcons.square),
                      ),
                  ],
                  children: [
                    InputToolButton(
                      key: pen,
                      label: 'pen',
                      icon: LucideIcons.penLine,
                      pencilSelected: true,
                      fingerSelected: false,
                      propertiesActive: true,
                      onSelected: (_) {},
                      onLongPress: () {},
                    ),
                    for (var i = 0; i < 5; i++)
                      IconButton(
                        onPressed: () {},
                        icon: const Icon(LucideIcons.undo2),
                      ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final grip = find.byKey(const ValueKey('toolbar-drag-handle'));
        final toolbar = find.byKey(const ValueKey('floating-toolbar'));
        final panel = find.byKey(const ValueKey('toolbar-property-bar'));
        void settled() {
          final bar = tester.getRect(toolbar), property = tester.getRect(panel);
          expect(bar.overlaps(property), isFalse);
          final gaps = [
            property.left - bar.right,
            bar.left - property.right,
            property.top - bar.bottom,
            bar.top - property.bottom,
          ];
          expect(gaps.any((g) => (g - 28).abs() < .01), isTrue);
        }

        Future<void> capture(String frame) => tester.runAsync(() async {
          final image =
              await (boundary.currentContext!.findRenderObject()
                      as RenderRepaintBoundary)
                  .toImage();
          final bytes = (await image.toByteData(
            format: ui.ImageByteFormat.png,
          ))!.buffer.asUint8List();
          final file = File(
            'artifacts/reports/verification/library-reference/toolbar-side/vertical-$width-$frame.jpg',
          );
          await file.parent.create(recursive: true);
          await file.writeAsBytes(
            img.encodeJpg(img.decodePng(bytes)!, quality: 82),
          );
          image.dispose();
        });
        final point = Offset(width - 160, 250);
        final drag = await tester.startGesture(tester.getCenter(grip));
        await drag.moveTo(point);
        await tester.pump();
        for (var frame = 1; frame <= 8; frame++) {
          await tester.pump(const Duration(milliseconds: 40));
          expect(tester.getCenter(grip).dx, closeTo(point.dx, .01));
          if ([1, 4, 8].contains(frame)) await capture('$frame');
        }
        await drag.up();
        await tester.pumpAndSettle();
        settled();
        expect(saved.last.dock, 'right');
        final reverse = await tester.startGesture(tester.getCenter(grip));
        await reverse.moveTo(const Offset(160, 250));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 40));
        await reverse.moveTo(point);
        await tester.pump();
        await reverse.up();
        await tester.pumpAndSettle();
        settled();
        expect(saved.last.dock, 'right');
        await capture('final');
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final width in [390.0, 1180.0]) {
    testWidgets('row changes side without jumping grip width=$width', (
      tester,
    ) async {
      tester.view.physicalSize = Size(width, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.runAsync(() async {
        await (FontLoader('NotoSansSC')
              ..addFont(loadFontFixture('assets/fonts/NotoSansSC-Regular.ttf')))
            .load();
        await (FontLoader('packages/lucide_icons_flutter/Lucide')..addFont(
              rootBundle.load(
                'packages/lucide_icons_flutter/assets/lucide.ttf',
              ),
            ))
            .load();
      });
      final boundary = GlobalKey(), pen = GlobalKey();
      final saved = <ToolbarPlacement>[];
      var presses = 0;
      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: ThemeData(fontFamily: 'NotoSansSC'),
          home: MediaQuery(
            data: MediaQueryData(
              size: Size(width, 844),
              padding: const EdgeInsets.only(top: 24, bottom: 24),

              textScaler: const TextScaler.linear(1.6),
            ),
            child: RepaintBoundary(
              key: boundary,
              child: Scaffold(
                backgroundColor: width == 390
                    ? const Color(0xfff9f8f5)
                    : const Color(0xff16171b),
                body: FloatingToolbar(
                  onPlacementChanged: saved.add,
                  propertyAnchorKey: pen,
                  properties: const SizedBox(
                    key: ValueKey('inline-pen-properties'),
                    width: 220,
                    height: 120,
                    child: Center(child: Text('H / S / L')),
                  ),
                  secondaryChildren: [
                    for (final icon in [
                      LucideIcons.square,
                      LucideIcons.clipboard,
                      LucideIcons.type,
                      LucideIcons.imagePlus,
                      LucideIcons.folder,
                      LucideIcons.panelsTopLeft,
                      LucideIcons.eyeOff,
                      LucideIcons.settings,
                    ])
                      IconButton(onPressed: () => presses++, icon: Icon(icon)),
                  ],
                  children: [
                    InputToolButton(
                      key: pen,
                      icon: LucideIcons.penLine,
                      label: 'pen',
                      fingerSelected: false,
                      pencilSelected: true,
                      propertiesActive: true,
                      onSelected: (_) {},
                      onLongPress: () {},
                    ),
                    for (var i = 0; i < 7; i++)
                      IconButton(
                        tooltip: 'main-$i',
                        onPressed: () {},
                        icon: const Icon(LucideIcons.undo2),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final grip = find.byKey(const ValueKey('toolbar-drag-handle'));
      final toolbar = find.byKey(const ValueKey('floating-toolbar'));
      final secondary = find.byKey(const ValueKey('toolbar-secondary-actions'));
      final main = find.byKey(const ValueKey('toolbar-actions'));
      final panel = find.byKey(const ValueKey('toolbar-property-bar'));
      Future<void> capture(String phase) => tester.runAsync(() async {
        final image =
            await (boundary.currentContext!.findRenderObject()
                    as RenderRepaintBoundary)
                .toImage();
        final data = (await image.toByteData(format: ui.ImageByteFormat.png))!;
        final decoded = img.decodePng(data.buffer.asUint8List())!;
        final file = File(
          'artifacts/reports/verification/library-reference/toolbar-side/$width-$phase.jpg',
        );
        await file.parent.create(recursive: true);
        await file.writeAsBytes(img.encodeJpg(decoded, quality: 82));
        image.dispose();
      });
      expect(
        tester.getCenter(secondary).dy,
        greaterThan(tester.getCenter(main).dy),
      );
      final gesture = await tester.startGesture(tester.getCenter(grip));
      final point = Offset(width == 390 ? 195 : 350, 720);
      await gesture.moveTo(point);
      await tester.pump();
      final panelStart = tester.getTopLeft(panel);
      final heights = <double>[tester.getSize(toolbar).height];
      for (var step = 1; step <= 8; step++) {
        await tester.pump(const Duration(milliseconds: 40));
        heights.add(tester.getSize(toolbar).height);
        final actual = tester.getCenter(grip);
        expect(actual.dy, closeTo(point.dy, .01));
        if (width > 390) expect(actual.dx, closeTo(point.dx, .01));
        final rect = tester.getRect(toolbar), prop = tester.getRect(panel);
        expect(rect.top, greaterThanOrEqualTo(0));
        expect(rect.bottom, lessThanOrEqualTo(844));
        expect(prop.top, greaterThanOrEqualTo(24));
        expect(prop.bottom, lessThanOrEqualTo(820));
        if (step == 1 || step == 4 || step == 8) await capture('$step');
        if (step == 1) {
          expect(
            (tester.renderObject(
              find.byKey(const ValueKey('property-placement-opacity')),
            ) as dynamic).opacity,
            lessThan(1),
          );
        }
      }

      expect(heights.reduce((a, b) => a < b ? a : b), lessThan(110));
      expect(heights.first, greaterThan(110));

      await gesture.up();
      final gripAtRelease = tester.getCenter(grip);
      await tester.pumpAndSettle();

      expect((tester.getTopLeft(panel) - panelStart).distance, greaterThan(0));

      expect(tester.getCenter(grip), gripAtRelease);
      expect(saved.single.dock, 'bottom');
      expect(
        tester.getCenter(secondary).dy,
        lessThan(tester.getCenter(main).dy),
      );
      expect(
        tester.getRect(toolbar).top - tester.getRect(panel).bottom,
        closeTo(28, .01),
      );
      expect(tester.takeException(), isNull);
      // Reverse before collapse completes, then release; controls stay live
      // once settled and no stale disappearing row can dispatch.
      final reverse = await tester.startGesture(tester.getCenter(grip));
      await reverse.moveTo(Offset(point.dx, 100));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));
      await reverse.moveTo(point);
      await tester.pump();
      await reverse.up();
      await tester.pumpAndSettle();
      expect(saved.last.dock, 'bottom');
      expect(tester.getRect(toolbar).overlaps(tester.getRect(panel)), isFalse);
      expect(
        tester.getRect(toolbar).top - tester.getRect(panel).bottom,
        closeTo(28, .01),
      );
      expect(
        tester.getCenter(secondary).dy,
        lessThan(tester.getCenter(main).dy),
      );
      expect(presses, 0);
      final firstAction = find
          .descendant(of: secondary, matching: find.byType(IconButton))
          .first;
      await tester.tap(firstAction);
      expect(presses, 1);
      await capture('final');
      expect(tester.takeException(), isNull);
    });
  }
}
