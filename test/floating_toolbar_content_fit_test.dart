import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/ui/floating_toolbar.dart';

const _out = 'artifacts/reports/verification/toolbar-capture-fixes';
const _icons = [
  LucideIcons.arrowLeft,
  LucideIcons.triangle,
  LucideIcons.clipboardPaste,
  LucideIcons.type,
  LucideIcons.imagePlus,
  LucideIcons.folder,
  LucideIcons.camera,
  LucideIcons.squareMenu,
  LucideIcons.eyeOff,
  LucideIcons.settings,
];

void main() {
  final boundary = GlobalKey();
  setUpAll(() async {
    await (FontLoader('packages/lucide_icons_flutter/Lucide')..addFont(
          rootBundle.load('packages/lucide_icons_flutter/assets/lucide.ttf'),
        ))
        .load();
  });

  Future<GlobalKey> mount(
    WidgetTester tester, {
    int primary = 9,
    int secondary = 10,
    String dock = 'top',
  }) async {
    tester.view.physicalSize = const Size(1100, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        home: RepaintBoundary(
          key: boundary,
          child: Scaffold(
            backgroundColor: const Color(0xfff9f8f5),
            body: Stack(
              children: [
                FloatingToolbar(
                  dock: dock,
                  onPlacementChanged: (_) {},
                  secondaryChildren: [
                    for (var i = 0; i < secondary; i++)
                      IconButton(
                        key: ValueKey('secondary-$i'),
                        onPressed: () {},
                        icon: Icon(_icons[i % _icons.length]),
                      ),
                  ],
                  children: [
                    for (var i = 0; i < primary; i++)
                      IconButton(
                        key: ValueKey('primary-$i'),
                        onPressed: () {},
                        icon: Icon(
                          i == primary - 1
                              ? LucideIcons.ellipsis
                              : LucideIcons.penLine,
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return boundary;
  }

  Finder row(bool secondary) => find.byKey(
    ValueKey(secondary ? 'toolbar-secondary-actions' : 'toolbar-actions'),
  );
  ScrollPosition position(WidgetTester tester, bool secondary) => tester
      .state<ScrollableState>(
        find.descendant(of: row(secondary), matching: find.byType(Scrollable)),
      )
      .position;

  for (final dock in ['top', 'left']) {
    testWidgets('normal ten cells fully visible and aligned $dock', (
      tester,
    ) async {
      final boundary = await mount(tester, dock: dock);
      final vertical = dock == 'left';
      for (final secondary in [false, true]) {
        expect(position(tester, secondary).maxScrollExtent, closeTo(0, .01));
      }
      final primaryLast = tester.getCenter(
        find.byKey(const ValueKey('primary-8')),
      );
      final secondaryLast = tester.getCenter(
        find.byKey(const ValueKey('secondary-9')),
      );
      expect(
        vertical ? primaryLast.dy : primaryLast.dx,
        closeTo(vertical ? secondaryLast.dy : secondaryLast.dx, .01),
      );
      final rect = tester.getRect(row(true));
      expect(vertical ? rect.height : rect.width, closeTo(440, .01));
      for (var i = 0; i < 10; i++) {
        expect(
          find.byKey(ValueKey('secondary-$i')).hitTestable(),
          findsOneWidget,
        );
      }
      expect(
        find.byKey(const ValueKey('secondary-6')).hitTestable(),
        findsOneWidget,
        reason: 'Screenshot command remains fully visible in the normal ten-cell row',
      );
      await tester.runAsync(() async {
        final image =
            await (boundary.currentContext!.findRenderObject()!
                    as RenderRepaintBoundary)
                .toImage();
        try {
          final data = (await image.toByteData(
            format: ui.ImageByteFormat.png,
          ))!;
          final outputFile = File('$_out/normal-ten-$dock.png');
          await outputFile.parent.create(recursive: true);
          await outputFile.writeAsBytes(data.buffer.asUint8List());
        } finally {
          image.dispose();
        }
      });
    });
  }

  testWidgets(
    'secondary count changes shared length naturally with twelve-cell cap',
    (tester) async {
      await mount(tester, primary: 5, secondary: 7);
      expect(tester.getSize(row(true)).width, closeTo(7 * 44, .01));
      await mount(tester, primary: 5, secondary: 10);
      expect(tester.getSize(row(true)).width, closeTo(10 * 44, .01));
      await mount(tester, primary: 5, secondary: 15);
      expect(tester.getSize(row(true)).width, closeTo(12 * 44, .01));
      expect(position(tester, true).maxScrollExtent, closeTo(3 * 44, .01));
      await mount(tester, primary: 15, secondary: 10);
      expect(tester.getSize(row(false)).width, closeTo(11 * 44, .01));
      expect(position(tester, false).maxScrollExtent, closeTo(4 * 44, .01));
    },
  );

  Future<void> wheel(WidgetTester tester, bool secondary, Offset delta) async {
    await tester.sendEventToBinding(
      PointerScrollEvent(
        position: tester.getCenter(row(secondary)),
        scrollDelta: delta,
        kind: PointerDeviceKind.mouse,
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'horizontal mouse dy scrolls each overflowing row independently both ways',
    (tester) async {
      await mount(tester, primary: 16, secondary: 16);
      for (final secondary in [false, true]) {
        await wheel(tester, secondary, const Offset(0, 88));
        expect(position(tester, secondary).pixels, closeTo(88, .01));
        expect(position(tester, !secondary).pixels, closeTo(0, .01));
        await wheel(tester, secondary, const Offset(0, -88));
        expect(position(tester, secondary).pixels, closeTo(0, .01));
      }
    },
  );

  testWidgets(
    'horizontal native dx and vertical native dy paths remain active',
    (tester) async {
      await mount(tester, primary: 16, secondary: 16);
      await wheel(tester, false, const Offset(88, 0));
      expect(position(tester, false).pixels, closeTo(88, .01));
      expect(position(tester, true).pixels, 0);
      await wheel(tester, false, const Offset(-88, 0));
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await wheel(tester, false, const Offset(0, 88));
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      expect(
        position(tester, false).pixels,
        closeTo(88, .01),
        reason: 'Shift uses the native axis modifier exactly once',
      );
      await mount(tester, primary: 16, secondary: 16, dock: 'left');
      final primaryBefore = position(tester, false).pixels;
      await wheel(tester, true, const Offset(0, 88));
      expect(position(tester, true).pixels, closeTo(88, .01));
      expect(position(tester, false).pixels, primaryBefore);
    },
  );
}
