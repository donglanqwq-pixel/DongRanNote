import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/ui/brush_popover.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/editor_dialogs.dart' show brushNames;
import 'package:lightweight_notes/ui/note_menu.dart' show NoteGlassSurface;

import 'support/font_fixtures.dart';

void main() {
  for (final dark in [false, true]) {
    testWidgets('brush selection preserves visible size dark=$dark', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1100, 1000);
      addTearDown(tester.view.reset);
      await tester.runAsync(() async {
        for (final entry in {
          'NotoSansSC': 'assets/fonts/NotoSansSC-Regular.ttf',
          'packages/lucide_icons_flutter/Lucide':
              'packages/lucide_icons_flutter/assets/lucide.ttf',
        }.entries) {
          await (FontLoader(
            entry.key,
          )..addFont(loadFontFixture(entry.value))).load();
        }
      });
      final boundary = GlobalKey();
      BrushPreset? changed;
      Future<void> mount({double textScale = 1}) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: buildNoteTheme(dark ? Brightness.dark : Brightness.light),
            home: MediaQuery(
              data: MediaQueryData(textScaler: TextScaler.linear(textScale)),
              child: Scaffold(
                body: RepaintBoundary(
                  key: boundary,
                  child: ColoredBox(
                    color: dark
                        ? const Color(0xff171b23)
                        : const Color(0xfffffefa),
                    child: Center(
                      child: SizedBox(
                        width: 340,
                        child: NoteGlassSurface(
                          radius: 26,
                          child: BrushProperties(
                            initial: const BrushPreset(),
                            recentColors: const [
                              0xff253849,
                              0xfff7b4c6,
                              0xfffbcfb4,
                            ],
                            onChanged: (value) => changed = value,
                          ),
                        ),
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

      Future<void> capture(String name) async {
        await tester.runAsync(() async {
          final raster =
              await (boundary.currentContext!.findRenderObject()!
                      as RenderRepaintBoundary)
                  .toImage();
          try {
            final bytes = await raster.toByteData(
              format: ui.ImageByteFormat.png,
            );
            final file = File(
              'artifacts/reports/verification/toolbar-capture-fixes/brush-selection-${dark ? 'dark' : 'light'}-$name.png',
            );
            await file.parent.create(recursive: true);
            await file.writeAsBytes(bytes!.buffer.asUint8List());
          } finally {
            raster.dispose();
          }
        });
      }

      await mount();
      final sizes = <BrushKind, Size>{};
      final scales = <BrushKind, double>{};
      final fonts = <BrushKind, double?>{};
      for (final kind in BrushKind.values) {
        final chip = find.widgetWithText(ChoiceChip, brushNames[kind]!);
        final box = tester.renderObject<RenderBox>(chip);
        sizes[kind] = MatrixUtils.transformRect(
          box.getTransformTo(null),
          Offset.zero & box.size,
        ).size;
        final text = tester.renderObject<RenderParagraph>(
          find.text(brushNames[kind]!),
        );
        scales[kind] = text.getTransformTo(null).storage[0];
        fonts[kind] = text.text.style!.fontSize;
      }
      await capture('before');
      for (final kind in BrushKind.values) {
        final chip = find.widgetWithText(ChoiceChip, brushNames[kind]!);
        await tester.tap(chip);
        await tester.pumpAndSettle();
        expect(changed!.kind, kind);
        expect(tester.widget<ChoiceChip>(chip).selected, isTrue);
        expect(tester.widget<ChoiceChip>(chip).avatar, isNull);
        final box = tester.renderObject<RenderBox>(chip);
        final visible = MatrixUtils.transformRect(
          box.getTransformTo(null),
          Offset.zero & box.size,
        ).size;
        expect(visible.width, closeTo(sizes[kind]!.width, .001));
        expect(visible.height, closeTo(sizes[kind]!.height, .001));
        final text = tester.renderObject<RenderParagraph>(
          find.text(brushNames[kind]!),
        );
        expect(
          text.getTransformTo(null).storage[0],
          closeTo(scales[kind]!, .001),
        );
        expect(text.text.style!.fontSize, fonts[kind]);
      }
      await capture('after');
      await mount(textScale: 1.8);
      expect(
        find.descendant(
          of: find.byType(BrushProperties),
          matching: find.byType(Wrap),
        ),
        findsOneWidget,
      );
      for (final kind in BrushKind.values) {
        final chip = find.widgetWithText(ChoiceChip, brushNames[kind]!);
        await tester.ensureVisible(chip);
        await tester.tap(chip);
        await tester.pumpAndSettle();
        expect(changed!.kind, kind);
        expect(tester.widget<ChoiceChip>(chip).avatar, isNull);
      }
      expect(tester.takeException(), isNull);
    });
  }
  testWidgets('brush properties update immediately without an apply action', (
    tester,
  ) async {
    BrushPreset? changed;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 340,
            child: BrushProperties(
              initial: const BrushPreset(),
              recentColors: const [0xffff0000],
              onChanged: (value) => changed = value,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    for (final chip in tester.widgetList<ChoiceChip>(find.byType(ChoiceChip))) {
      expect(chip.showCheckmark, isFalse);
      expect(chip.avatar, isNull);
    }
    await tester.tap(find.widgetWithText(ChoiceChip, '铅笔'));
    await tester.pumpAndSettle();
    expect(changed!.kind, BrushKind.pencil);
    final selectedChip = tester.widget<ChoiceChip>(
      find.widgetWithText(ChoiceChip, '铅笔'),
    );
    expect(selectedChip.selected, isTrue);
    expect(selectedChip.avatar, isNull);
    expect(find.text('应用'), findsNothing);
    expect(find.bySemanticsLabel('原颜色'), findsOneWidget);
    expect(find.bySemanticsLabel('新颜色'), findsOneWidget);
    Color swatch(String label) =>
        (tester
                    .widget<Container>(
                      find.descendant(
                        of: find.bySemanticsLabel(label),
                        matching: find.byType(Container),
                      ),
                    )
                    .decoration!
                as BoxDecoration)
            .color!;
    expect(swatch('原颜色'), Color(const BrushPreset().color));
    expect(swatch('新颜色'), Color(const BrushPreset().color));
    final slider = tester.widget<Slider>(find.byType(Slider).first);
    slider.onChanged!(120);
    await tester.pump();
    expect(changed, isNotNull);
    expect(swatch('新颜色'), Color(changed!.color));
    expect(swatch('原颜色'), Color(const BrushPreset().color));
    expect(find.byTooltip('笔触与精确色值'), findsNothing);
    await tester.ensureVisible(find.text('最近颜色'));
    expect(find.text('最近颜色'), findsOneWidget);
    final recent = find.bySemanticsLabel('颜色 #ff0000');
    await tester.ensureVisible(recent);
    await tester.tap(recent);
    await tester.pump();
    expect(changed!.color, 0xffff0000);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    expect(changed!.color, 0xffff0000);
    expect(find.byType(BrushProperties), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
