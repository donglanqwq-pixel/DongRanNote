import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/note_square_palette.dart';
import 'package:lightweight_notes/ui/paper_style_controls.dart';

import 'support/font_fixtures.dart';

Future<void> capture(GlobalKey key, String name) async {
  final frame =
      await (key.currentContext!.findRenderObject()! as RenderRepaintBoundary)
          .toImage();
  try {
    final data = (await frame.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    final raster = img.Image.fromBytes(
      width: frame.width,
      height: frame.height,
      bytes: data.buffer,
      numChannels: 4,
      order: img.ChannelOrder.rgba,
    );
    final file = File(
      'artifacts/reports/verification/paper-controls-motion-20261125/$name.jpg',
    );
    await file.parent.create(recursive: true);
    await file.writeAsBytes(img.encodeJpg(raster, quality: 88));
  } finally {
    frame.dispose();
  }
}

void main() {
  for (final (width, brightness, scale) in [
    (340.0, Brightness.dark, 1.0),
    (280.0, Brightness.light, 2.0),
  ]) {
    testWidgets('paper choices retain breathing room at $width $scale', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(900, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.runAsync(() async {
        await (FontLoader('packages/lucide_icons_flutter/Lucide')..addFont(
              loadFontFixture(
                'packages/lucide_icons_flutter/assets/lucide.ttf',
              ),
            ))
            .load();
        await (FontLoader('NotoSansSC')
              ..addFont(loadFontFixture('assets/fonts/NotoSansSC-Regular.ttf')))
            .load();
      });
      final root = GlobalKey();
      var value = PaperStyle(
        width: 595,
        height: 842,
        kind: BackgroundKind.blank,
      );
      await tester.pumpWidget(
        RepaintBoundary(
          key: root,
          child: MaterialApp(
            theme: buildNoteTheme(brightness),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(scale)),
              child: child!,
            ),
            home: Scaffold(
              body: Align(
                alignment: Alignment.topCenter,
                child: SingleChildScrollView(
                  padding: const EdgeInsets.only(top: 120),
                  child: SizedBox(
                    width: width,
                    child: StatefulBuilder(
                      builder: (context, change) => PaperStyleControls(
                        value: value,
                        onChanged: (next) async {
                          change(() => value = next);
                          return true;
                        },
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
      final kind = find.byKey(const ValueKey('paper-kind-menu'));
      final theme = find.byKey(const ValueKey('paper-theme-menu'));
      final gap = tester.getRect(theme).top - tester.getRect(kind).bottom;
      expect(gap, greaterThanOrEqualTo(8 * scale - .01));
      expect(tester.getSize(kind).height, greaterThanOrEqualTo(44));
      await tester.runAsync(() => capture(root, 'rows-$width-$scale'));
      await tester.tap(kind);
      await tester.pumpAndSettle();
      final lifted = tester.getRect(
        find.byKey(const ValueKey('card-menu-live-source')),
      );
      expect(lifted.bottom, lessThan(tester.getRect(theme).top));
      await tester.runAsync(() => capture(root, 'expanded-$width-$scale'));
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      if (width == 340) {
        await tester.tap(find.byKey(const ValueKey('paper-color-23')));
        await tester.pump();
        expect(value.color, 0xff494450);
        await tester.pump(const Duration(milliseconds: 88));
        await tester.runAsync(
          () => capture(root, 'paper-selection-mid-flight'),
        );
        await tester.pumpAndSettle();
        expect(
          tester.getRect(find.byKey(const ValueKey('paper-color-selection'))),
          tester.getRect(find.byKey(const ValueKey('paper-color-23'))),
        );
        await tester.runAsync(() => capture(root, 'paper-selection-complete'));
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('one paper selection frame moves and retargets continuously', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(640, 500);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final root = GlobalKey();
    var selected = 0;
    final colors = List.generate(
      24,
      (i) => i < 12 ? 0xffeeeeee + i : 0xff101010 + i,
    );
    await tester.pumpWidget(
      RepaintBoundary(
        key: root,
        child: MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 400,
                child: StatefulBuilder(
                  builder: (context, change) => NoteSquarePalette(
                    colors: colors,
                    names: List.generate(24, (i) => '色$i'),
                    color: colors[selected],
                    onSelected: (value) =>
                        change(() => selected = colors.indexOf(value)),
                    labelPrefix: '纸张颜色',
                    cellKeyPrefix: 'paper-color',
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final frame = find.byKey(const ValueKey('paper-color-selection'));
    Finder cell(int i) => find.byKey(ValueKey('paper-color-$i'));
    final start = tester.getRect(frame);
    expect(start, tester.getRect(cell(0)));
    await tester.tap(cell(23));
    await tester.pump();
    expect(
      selected,
      23,
      reason: 'the color applies before the frame finishes moving',
    );
    expect(tester.getRect(frame), start);
    await tester.pump(const Duration(milliseconds: 88));
    final middle = tester.getRect(frame);
    expect(
      middle.left,
      inExclusiveRange(start.left, tester.getRect(cell(23)).left),
    );
    expect(
      middle.top,
      inExclusiveRange(start.top, tester.getRect(cell(23)).top),
    );
    await tester.runAsync(() => capture(root, 'selection-mid-flight'));
    await tester.tap(cell(7));
    await tester.pump();
    expect(
      tester.getRect(frame),
      middle,
      reason: 'retarget from the current visible frame',
    );
    await tester.pumpAndSettle();
    expect(tester.getRect(frame), tester.getRect(cell(7)));
    expect(find.byKey(const ValueKey('paper-color-selection')), findsOneWidget);
    await tester.runAsync(() => capture(root, 'selection-top-right'));
    await tester.tap(cell(16));
    await tester.pumpAndSettle();
    expect(tester.getRect(frame), tester.getRect(cell(16)));
    await tester.runAsync(() => capture(root, 'selection-bottom-left'));
    expect(tester.takeException(), isNull);
  });
}
