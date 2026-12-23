import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/note_menu.dart';
import 'package:material_ui/material_ui.dart';

import 'support/font_fixtures.dart';

const _outputDir = 'artifacts/reports/verification/frontend-toolbar-round/menu';

void main() {
  Future<void> loadFonts(WidgetTester tester) => tester.runAsync(() async {
    await (FontLoader(
      'NotoSansSC',
    )..addFont(loadFontFixture('assets/fonts/NotoSansSC-Regular.ttf'))).load();
    await (FontLoader('packages/lucide_icons_flutter/Lucide')..addFont(
          rootBundle.load('packages/lucide_icons_flutter/assets/lucide.ttf'),
        ))
        .load();
  });

  Future<void> host(
    WidgetTester tester, {
    required GlobalKey boundary,
    required Brightness brightness,
    int count = 3,
    Size size = const Size(390, 844),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: buildNoteTheme(brightness),
          home: Scaffold(
            body: SafeArea(
              child: Align(
                alignment: Alignment.bottomRight,
                child: NoteMenuButton<String>(
                  tooltip: '操作',
                  onSelected: (_) {},
                  itemBuilder: (_) => [
                    for (var i = 0; i < count; i++)
                      PopupMenuItem(
                        value: 'value-$i',
                        enabled: i != 1,
                        child: Text('菜单项目 $i'),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> openMenu(WidgetTester tester) async {
    await tester.tap(find.byTooltip('操作'));
    await tester.pumpAndSettle();
  }

  Rect menuRect(WidgetTester tester) => tester.getRect(
    find
        .ancestor(
          of: find.byKey(const ValueKey('note-command-menu-entries')),
          matching: find.byType(Material),
        )
        .first,
  );

  Future<({Uint8List bytes, int width, int height})> raster(
    WidgetTester tester,
    GlobalKey boundary,
  ) async {
    final result = await tester.runAsync(() async {
      final image =
          await (boundary.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary)
              .toImage(pixelRatio: 1);
      try {
        final data = await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        );
        return (
          bytes: data!.buffer.asUint8List(),
          width: image.width,
          height: image.height,
        );
      } finally {
        image.dispose();
      }
    });
    return result!;
  }

  int pixelDiff(
    ({Uint8List bytes, int width, int height}) before,
    ({Uint8List bytes, int width, int height}) after,
    int x,
    int y,
  ) {
    final px = x.clamp(0, before.width - 1), py = y.clamp(0, before.height - 1);
    final index = (py * before.width + px) * 4;
    var sum = 0;
    for (var channel = 0; channel < 3; channel++) {
      sum += (before.bytes[index + channel] - after.bytes[index + channel]).abs();
    }
    return sum;
  }

  double areaDiff(
    ({Uint8List bytes, int width, int height}) before,
    ({Uint8List bytes, int width, int height}) after,
    Rect area,
  ) {
    var total = 0.0, samples = 0;
    for (var y = area.top.ceil(); y < area.bottom.floor(); y += 2) {
      for (var x = area.left.ceil(); x < area.right.floor(); x += 2) {
        total += pixelDiff(before, after, x, y);
        samples++;
      }
    }
    return samples == 0 ? 0 : total / samples;
  }

  Future<void> captureJpg(
    WidgetTester tester,
    GlobalKey boundary,
    String name, {
    Rect? crop,
  }) => tester.runAsync(() async {
    final image =
        await (boundary.currentContext!.findRenderObject()!
                as RenderRepaintBoundary)
            .toImage(pixelRatio: 1);
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      var decoded = img.Image.fromBytes(
        width: image.width,
        height: image.height,
        bytes: data!.buffer,
        numChannels: 4,
        order: img.ChannelOrder.rgba,
      );
      if (crop != null) {
        final x = crop.left.floor().clamp(0, image.width - 1);
        final y = crop.top.floor().clamp(0, image.height - 1);
        final width = crop.width.ceil().clamp(1, image.width - x);
        final height = crop.height.ceil().clamp(1, image.height - y);
        decoded = img.copyResize(
          img.copyCrop(
            decoded,
            x: x,
            y: y,
            width: width,
            height: height,
          ),
          width: width * 2,
          height: height * 2,
          interpolation: img.Interpolation.nearest,
        );
      }
      await Directory(_outputDir).create(recursive: true);
      await File(
        '$_outputDir/$name.jpg',
      ).writeAsBytes(img.encodeJpg(decoded, quality: 72));
    } finally {
      image.dispose();
    }
  });

  for (final brightness in Brightness.values) {
    testWidgets(
      'rows fill to the glass edge without corner overflow ($brightness)',
      (tester) async {
        await loadFonts(tester);
        final boundary = GlobalKey();
        await host(tester, boundary: boundary, brightness: brightness);
        await openMenu(tester);

        final menu = menuRect(tester);
        final scroll = tester.widget<SingleChildScrollView>(
          find.byType(SingleChildScrollView),
        );
        expect(scroll.padding, isNull);
        final buttons = tester
            .widgetList<TextButton>(find.byType(TextButton))
            .toList();
        expect(buttons, hasLength(3));
        for (final button in buttons) {
          final shape = button.style!.shape!.resolve(<WidgetState>{});
          expect(shape, isA<RoundedRectangleBorder>());
          expect(
            (shape as RoundedRectangleBorder).borderRadius,
            BorderRadius.zero,
          );
          expect(
            button.style!.tapTargetSize,
            MaterialTapTargetSize.shrinkWrap,
          );
        }
        final glassClip = find.ancestor(
          of: find.byKey(const ValueKey('note-command-menu-entries')),
          matching: find.byType(ClipPath),
        );
        expect(glassClip, findsAtLeastNWidgets(1));

        final first = tester.getRect(
          find.widgetWithText(TextButton, '菜单项目 0'),
        );
        final last = tester.getRect(
          find.widgetWithText(TextButton, '菜单项目 2'),
        );
        expect(first.top, closeTo(menu.top, 0.51));
        expect(last.bottom, closeTo(menu.bottom, 0.51));

        final base = await raster(tester, boundary);
        final pointer = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
        );
        await pointer.addPointer(location: const Offset(4, 4));
        addTearDown(pointer.removePointer);
        await tester.pump();

        await pointer.moveTo(first.center);
        await tester.pumpAndSettle();
        final hoverFirst = await raster(tester, boundary);
        expect(
          pixelDiff(
            base,
            hoverFirst,
            menu.center.dx.round(),
            menu.top.round() + 1,
          ),
          greaterThan(6),
        );
        expect(
          pixelDiff(
            base,
            hoverFirst,
            menu.left.round() + 1,
            menu.top.round() + 1,
          ),
          lessThanOrEqualTo(8),
        );
        await captureJpg(
          tester,
          boundary,
          'first-hover-${brightness.name}',
          crop: menu.inflate(24),
        );

        final press = await tester.startGesture(first.center);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        final pressFirst = await raster(tester, boundary);
        expect(areaDiff(hoverFirst, pressFirst, first), greaterThan(0.5));
        await captureJpg(
          tester,
          boundary,
          'first-press-${brightness.name}',
          crop: menu.inflate(24),
        );
        await press.cancel();
        await tester.pumpAndSettle();

        await pointer.moveTo(last.center);
        await tester.pumpAndSettle();
        final hoverLast = await raster(tester, boundary);
        expect(
          pixelDiff(
            base,
            hoverLast,
            menu.center.dx.round(),
            menu.bottom.round() - 2,
          ),
          greaterThan(6),
        );
        expect(
          pixelDiff(
            base,
            hoverLast,
            menu.right.round() - 2,
            menu.bottom.round() - 2,
          ),
          lessThanOrEqualTo(8),
        );
        await captureJpg(
          tester,
          boundary,
          'last-hover-${brightness.name}',
          crop: menu.inflate(24),
        );
        final pressLast = await tester.startGesture(last.center);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        final pressLastRaster = await raster(tester, boundary);
        expect(areaDiff(hoverLast, pressLastRaster, last), greaterThan(0.5));
        await captureJpg(
          tester,
          boundary,
          'last-press-${brightness.name}',
          crop: menu.inflate(24),
        );
        await pressLast.cancel();
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('long scrolling menu keeps clipped edges while hovered', (
    tester,
  ) async {
    await loadFonts(tester);
    final boundary = GlobalKey();
    await host(
      tester,
      boundary: boundary,
      brightness: Brightness.light,
      count: 16,
      size: const Size(320, 640),
    );
    await openMenu(tester);
    final menu = menuRect(tester);
    expect(
      tester
          .widget<SingleChildScrollView>(find.byType(SingleChildScrollView))
          .padding,
      isNull,
    );
    final pointer = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await pointer.addPointer(location: const Offset(4, 4));
    addTearDown(pointer.removePointer);
    await tester.pump();
    final base = await raster(tester, boundary);
    final first = tester.getRect(
      find.widgetWithText(TextButton, '菜单项目 0'),
    );
    await pointer.moveTo(first.center);
    await tester.pumpAndSettle();
    final hoverFirst = await raster(tester, boundary);
    expect(
      pixelDiff(base, hoverFirst, menu.center.dx.round(), menu.top.round() + 1),
      greaterThan(6),
    );
    await captureJpg(
      tester,
      boundary,
      'scroll-first-hover',
      crop: menu.inflate(24),
    );

    await pointer.moveTo(const Offset(4, 4));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('菜单项目 15'));
    await tester.pumpAndSettle();
    final scrolled = await raster(tester, boundary);
    final last = tester.getRect(find.widgetWithText(TextButton, '菜单项目 15'));
    expect(last.bottom, closeTo(menu.bottom, 0.51));
    await pointer.moveTo(last.center);
    await tester.pumpAndSettle();
    final hoverLast = await raster(tester, boundary);
    expect(
      pixelDiff(
        scrolled,
        hoverLast,
        menu.center.dx.round(),
        menu.bottom.round() - 2,
      ),
      greaterThan(6),
    );
    expect(
      pixelDiff(
        scrolled,
        hoverLast,
        menu.left.round() + 1,
        menu.bottom.round() - 2,
      ),
      lessThanOrEqualTo(8),
    );
    await captureJpg(
      tester,
      boundary,
      'scroll-last-hover',
      crop: menu.inflate(24),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('keyboard selection and escape remain unchanged', (
    tester,
  ) async {
    final selected = <String>[];
    final boundary = GlobalKey();
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: buildNoteTheme(Brightness.light),
          home: Scaffold(
            body: SafeArea(
              child: Align(
                alignment: Alignment.bottomRight,
                child: NoteMenuButton<String>(
                  tooltip: '操作',
                  onSelected: selected.add,
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: 'a', child: Text('菜单项目 0')),
                    PopupMenuItem(
                      value: 'disabled',
                      enabled: false,
                      child: Text('菜单项目 1'),
                    ),
                    PopupMenuItem(value: 'c', child: Text('菜单项目 2')),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await openMenu(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(selected, ['c']);
    await openMenu(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('菜单项目 0'), findsNothing);
    expect(selected, ['c']);
  });
}
