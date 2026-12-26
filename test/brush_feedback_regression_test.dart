import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/ui/brush_popover.dart';
import 'package:lightweight_notes/ui/note_color_controls.dart';
import 'package:material_ui/material_ui.dart';

import 'support/font_fixtures.dart';

void main() {
  const directory =
      'artifacts/reports/verification/frontend-toolbar-round/brush';
  final boundary = GlobalKey();

  Future<void> mount(
    WidgetTester tester, {
    BrushPreset initial = const BrushPreset(),
    List<int> recent = const [],
    ValueChanged<BrushPreset>? onChanged,
    bool dark = false,
  }) async {
    tester.view.physicalSize = const Size(380, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.runAsync(() async {
      await (FontLoader('NotoSansSC')
            ..addFont(loadFontFixture('assets/fonts/NotoSansSC-Regular.ttf')))
          .load();
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          brightness: dark ? Brightness.dark : Brightness.light,
          fontFamily: 'NotoSansSC',
        ),
        home: Scaffold(
          backgroundColor: dark
              ? const Color(0xff303238)
              : const Color(0xff777779),
          body: Center(
            child: RepaintBoundary(
              key: boundary,
              child: SizedBox(
                width: 340,
                child: ColoredBox(
                  color: dark
                      ? const Color(0xff303238)
                      : const Color(0xfff5f5f5),
                  child: BrushProperties(
                    key: UniqueKey(),
                    initial: initial,
                    recentColors: recent,
                    onChanged: onChanged ?? (_) {},
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> shot(WidgetTester tester, String name) async {
    await tester.runAsync(() async {
      final raster =
          await (boundary.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary)
              .toImage(pixelRatio: 2);
      final bytes = await raster.toByteData(format: ui.ImageByteFormat.rawRgba);
      final jpg = image.encodeJpg(
        image.Image.fromBytes(
          width: raster.width,
          height: raster.height,
          bytes: bytes!.buffer,
          numChannels: 4,
        ),
        quality: 88,
      );
      final file = File('$directory/$name.jpg');
      await file.parent.create(recursive: true);
      await file.writeAsBytes(jpg);
      raster.dispose();
    });
    expect(tester.takeException(), isNull);
  }

  testWidgets('opacity pointer endpoints, midpoint, drag and callbacks agree', (
    tester,
  ) async {
    final changes = <BrushPreset>[];
    await mount(tester, onChanged: changes.add);
    final control = find.byKey(const ValueKey('brush-opacity'));
    Finder opacityValue(String value) => find.descendant(
      of: find.ancestor(of: control, matching: find.byType(NoteColorSlider)),
      matching: find.text(value),
    );
    final rect = tester.getRect(control);
    for (final value in [0.0, .5, 1.0]) {
      // Pointer hit testing includes the full slider width, including endpoints.
      await tester.tapAt(
        Offset(rect.left + (rect.width - .01) * value, rect.center.dy),
      );
      await tester.pumpAndSettle();
      expect(changes.last.opacity, closeTo(value, .001));
      expect(tester.widget<Slider>(control).value, closeTo(value, .001));
      expect(opacityValue('${(value * 100).round()}%'), findsOneWidget);
      await shot(tester, 'opacity-${(value * 100).round()}');
    }
    final drag = await tester.startGesture(
      rect.centerRight - const Offset(1, 0),
    );
    await drag.moveTo(rect.centerLeft);
    await tester.pump();
    expect(changes.last.opacity, 0);
    expect(opacityValue('0%'), findsOneWidget);
    await drag.moveTo(rect.center);
    await tester.pump();
    expect(changes.last.opacity, closeTo(.5, .001));
    expect(opacityValue('50%'), findsOneWidget);
    await drag.moveTo(rect.centerRight);
    await tester.pump();
    expect(changes.last.opacity, 1);
    expect(opacityValue('100%'), findsOneWidget);
    await drag.up();
    for (final value in [0.0, .5, 1.0]) {
      tester.widget<Slider>(control).onChanged!(value);
      await tester.pump();
      expect(changes.last.opacity, value);
      expect(opacityValue('${(value * 100).round()}%'), findsOneWidget);
    }
  });

  testWidgets('recent colors are limited to a stable eight-color row', (
    tester,
  ) async {
    final colors = List.generate(10, (i) => 0xff812345 + i);
    await mount(tester, recent: colors);
    Finder swatch(int value) =>
        find.bySemanticsLabel('颜色 #${value.toRadixString(16).substring(2)}');
    expect(swatch(colors[7]), findsOneWidget);
    expect(swatch(colors[8]), findsNothing);
    await tester.tap(swatch(colors[0]));
    await tester.pumpAndSettle();
    expect(swatch(colors[7]), findsOneWidget);
    expect(swatch(colors[8]), findsNothing);
  });

  for (final count in [1, 2, 8]) {
    for (final dark in [false, true]) {
      testWidgets('recent $count ${dark ? 'dark' : 'light'} clipped feedback', (
        tester,
      ) async {
        final colors = List.generate(count, (i) => 0xff894563 + i * 0x000b0804);
        BrushPreset? changed;
        await mount(
          tester,
          initial: BrushPreset(color: colors.last),
          recent: colors,
          dark: dark,
          onChanged: (value) => changed = value,
        );
        final selected = find.bySemanticsLabel(
          '颜色 #${colors.last.toRadixString(16).substring(2)}',
        );
        final material = tester.widget<Material>(
          find.descendant(of: selected, matching: find.byType(Material)),
        );
        final radius = material.borderRadius!.resolve(TextDirection.ltr);
        expect(material.clipBehavior, Clip.antiAlias);
        expect(radius.topRight, const Radius.circular(14));
        expect(radius.bottomRight, const Radius.circular(14));
        expect(
          radius.topLeft,
          count == 1 ? const Radius.circular(14) : Radius.zero,
        );
        final size = tester.getSize(selected);
        expect(size.width, 38.5);
        expect(size.height, 38.5);
        final name = 'recent-$count-${dark ? 'dark' : 'light'}';
        await shot(tester, '$name-selected');
        final press = await tester.startGesture(tester.getCenter(selected));
        await tester.pump(const Duration(milliseconds: 160));
        await shot(tester, '$name-pressed');
        await press.up();
        await tester.pumpAndSettle();
        expect(changed!.color, colors.last);
      });
    }
  }

  for (final index in [0, 7, 9, 16, 23]) {
    testWidgets('primary cell $index follows outside corners only', (
      tester,
    ) async {
      await mount(tester, initial: BrushPreset(color: noteColorPalette[index]));
      final palette = find.byKey(const ValueKey('brush-primary-palette'));
      expect(tester.getSize(palette), const Size(308, 115.5));
      final selected = find
          .descendant(of: palette, matching: find.byType(InkWell))
          .at(index);
      final radius = tester.widget<InkWell>(selected).borderRadius!;
      expect(
        radius.topLeft,
        index == 0 ? const Radius.circular(14) : Radius.zero,
      );
      expect(
        radius.topRight,
        index == 7 ? const Radius.circular(14) : Radius.zero,
      );
      expect(
        radius.bottomLeft,
        index == 16 ? const Radius.circular(14) : Radius.zero,
      );
      expect(
        radius.bottomRight,
        index == 23 ? const Radius.circular(14) : Radius.zero,
      );
      await shot(tester, 'primary-$index-selected');
      final press = await tester.startGesture(tester.getCenter(selected));
      await tester.pump(const Duration(milliseconds: 160));
      await shot(tester, 'primary-$index-pressed');
      await press.up();
      await tester.pumpAndSettle();
    });
  }
}
