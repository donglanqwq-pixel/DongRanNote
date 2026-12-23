import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/brush_popover.dart';
import 'package:lightweight_notes/ui/note_color_controls.dart';
import 'package:lightweight_notes/ui/note_menu.dart';

import 'support/font_fixtures.dart';

BorderRadius rowRadius(int index, int count) => BorderRadius.only(
  topLeft: index == 0 ? const Radius.circular(14) : Radius.zero,
  bottomLeft: index == 0 ? const Radius.circular(14) : Radius.zero,
  topRight: index == count - 1 ? const Radius.circular(14) : Radius.zero,
  bottomRight: index == count - 1 ? const Radius.circular(14) : Radius.zero,
);

void main() {
  for (final count in [1, 2, 3, 8]) {
    for (final dark in [false, true]) {
      testWidgets('recent $count colors share rounded ends dark=$dark', (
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
        const initial = BrushPreset();
        final colors = [initial.color, ...noteColorPalette.take(count - 1)];
        final boundary = GlobalKey();
        var current = initial;
        await tester.pumpWidget(
          MaterialApp(
            theme: buildNoteTheme(dark ? Brightness.dark : Brightness.light),
            home: Scaffold(
              body: RepaintBoundary(
                key: boundary,
                child: ColoredBox(
                  color: dark
                      ? const Color(0xff171b23)
                      : const Color(0xfffffefa),
                  child: SingleChildScrollView(
                    child: Center(
                      child: SizedBox(
                        width: 340,
                        child: NoteGlassSurface(
                          radius: 26,
                          child: BrushProperties(
                            initial: initial,
                            recentColors: colors,
                            onChanged: (value) => current = value,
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
        final primary = find.byWidgetPredicate(
          (widget) => widget is NoteColorSwatches && widget.values.length == 24,
        );
        expect(
          tester
              .widget<ClipRRect>(
                find.descendant(of: primary, matching: find.byType(ClipRRect)),
              )
              .borderRadius,
          BorderRadius.circular(14),
        );
        final recent = find.byWidgetPredicate(
          (widget) =>
              widget is NoteColorSwatches && widget.values.length == count,
        );
        await tester.ensureVisible(recent);
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<ClipRRect>(
                find.descendant(of: recent, matching: find.byType(ClipRRect)),
              )
              .borderRadius,
          BorderRadius.circular(14),
        );
        final first = find.byKey(const ValueKey('color-0'));
        final size = tester.getSize(first);
        expect(size.width, closeTo(size.height, .001));
        expect(
          size.width,
          closeTo(
            tester.getSize(find.byKey(const ValueKey('brush-color-0'))).width,
            .001,
          ),
        );
        for (var index = 0; index < count; index++) {
          final swatch = find.byKey(ValueKey('color-$index'));
          expect(
            tester.widget<InkWell>(swatch).borderRadius,
            rowRadius(index, count),
          );
          final material = find
              .ancestor(of: swatch, matching: find.byType(Material))
              .first;
          expect(
            tester.widget<Material>(material).borderRadius,
            rowRadius(index, count),
          );
          if (index > 0) {
            final previous = tester.getRect(
              find.byKey(ValueKey('color-${index - 1}')),
            );
            final next = tester.getRect(swatch);
            expect(next.left, closeTo(previous.right, .001));
            expect(next.top, previous.top);
          }
        }
        final selection = find.byKey(const ValueKey('color-selection'));
        void checkSelection(int index) {
          final decoration =
              tester.widget<AnimatedContainer>(selection).decoration!
                  as BoxDecoration;
          expect(decoration.borderRadius, rowRadius(index, count));
          expect((decoration.border! as Border).top.width, 2);
          expect(
            tester.getRect(selection),
            tester.getRect(find.byKey(ValueKey('color-$index'))),
          );
        }

        checkSelection(0);
        if (count > 1) {
          await tester.tap(find.byKey(ValueKey('color-${count - 1}')));
          await tester.pumpAndSettle();
          checkSelection(count - 1);
          expect(current.color, colors.last);
          await tester.tap(first);
          await tester.pumpAndSettle();
          checkSelection(0);
        }
        expect(current.color, initial.color);
        expect(tester.takeException(), isNull);
        await tester.runAsync(() async {
          final raster =
              await (boundary.currentContext!.findRenderObject()!
                      as RenderRepaintBoundary)
                  .toImage();
          try {
            final bytes = await raster.toByteData(
              format: ui.ImageByteFormat.rawRgba,
            );
            final pixels = image.Image.fromBytes(
              width: raster.width,
              height: raster.height,
              bytes: bytes!.buffer,
              numChannels: 4,
            );
            int rgbAt(int x, int y) {
              final pixel = pixels.getPixel(x, y);
              return (pixel.r.toInt() << 16) |
                  (pixel.g.toInt() << 8) |
                  pixel.b.toInt();
            }

            final origin =
                tester.getTopLeft(find.byKey(ValueKey('color-${count - 1}'))) -
                tester.getTopLeft(find.byKey(boundary));
            final right = (origin.dx + size.width).floor();
            final top = origin.dy.ceil();
            // The final occupied swatch rounds its own edge even in an
            // incomplete row; the eight-column parent cannot clip this corner.
            expect(rgbAt(right - 1, top + 1), isNot(colors.last & 0xffffff));
            expect(rgbAt(right - 8, top + 10), colors.last & 0xffffff);
            if (count >= 3) {
              final middle =
                  tester.getTopLeft(find.byKey(const ValueKey('color-1'))) -
                  tester.getTopLeft(find.byKey(boundary));
              // Interior top corners remain filled, with no rounded seam.
              expect(
                rgbAt(middle.dx.ceil() + 1, middle.dy.ceil() + 1),
                colors[1] & 0xffffff,
              );
              expect(
                rgbAt(
                  (middle.dx + size.width).floor() - 2,
                  middle.dy.ceil() + 1,
                ),
                colors[1] & 0xffffff,
              );
            }
            if (count != 2) {
              final file = File(
                'artifacts/reports/verification/toolbar-capture-fixes/recent-$count-${dark ? 'dark' : 'light'}.png',
              );
              await file.parent.create(recursive: true);
              await file.writeAsBytes(image.encodePng(pixels));
            }
          } finally {
            raster.dispose();
          }
        });
      });
    }
  }
}
