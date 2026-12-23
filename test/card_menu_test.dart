import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/card_menu.dart';
import 'package:lightweight_notes/ui/note_menu.dart';
import 'package:lightweight_notes/ui/setting_choice.dart';
import 'package:lightweight_notes/ui/settings_base.dart';
import 'package:lightweight_notes/data/library_repository.dart';

import 'support/font_fixtures.dart';

dynamic geometry(WidgetTester tester) =>
    (tester
                .widget<ClipPath>(
                  find.byWidgetPredicate(
                    (w) =>
                        w is ClipPath &&
                        w.clipper.runtimeType.toString() == '_CardMenuClip',
                  ),
                )
                .clipper
            as dynamic)
        .layout;

Future<void> capture(WidgetTester tester, GlobalKey key, String name) async {
  await tester.runAsync(() async {
    final image =
        await (key.currentContext!.findRenderObject()! as RenderRepaintBoundary)
            .toImage();
    try {
      final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      final raster = img.Image.fromBytes(
        width: image.width,
        height: image.height,
        bytes: bytes!.buffer,
        numChannels: 4,
        order: img.ChannelOrder.rgba,
      );
      final file = File('artifacts/reports/verification/card-menu-20261125/$name.jpg');
      await file.parent.create(recursive: true);
      await file.writeAsBytes(img.encodeJpg(raster, quality: 88));
    } finally {
      image.dispose();
    }
  });
}

Future<List<int>> pixelAt(
  WidgetTester tester,
  GlobalKey key,
  Offset point,
) async {
  return (await tester.runAsync(() async {
    final image =
        await (key.currentContext!.findRenderObject()! as RenderRepaintBoundary)
            .toImage();
    try {
      final data = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      final offset = (point.dy.round() * image.width + point.dx.round()) * 4;
      return List.generate(3, (channel) => data.getUint8(offset + channel));
    } finally {
      image.dispose();
    }
  }))!;
}

void main() {
  for (final width in [390.0, 1180.0]) {
    testWidgets('actual settings value menus escape panel at $width', (
      tester,
    ) async {
      tester.view.physicalSize = Size(width, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.runAsync(() async {
        for (final font in {
          'NotoSansSC': 'assets/fonts/NotoSansSC-Regular.ttf',
          'packages/lucide_icons_flutter/Lucide':
              'packages/lucide_icons_flutter/assets/lucide.ttf',
        }.entries) {
          await (FontLoader(
            font.key,
          )..addFont(loadFontFixture(font.value))).load();
        }
      });
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final key = GlobalKey();
      final panelWidth = width < 600 ? 280.0 : 340.0;
      await tester.pumpWidget(
        RepaintBoundary(
          key: key,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: buildNoteTheme(
              width < 600 ? Brightness.dark : Brightness.light,
            ),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                padding: const EdgeInsets.only(top: 24, bottom: 20),
                textScaler: TextScaler.linear(width < 600 ? 1.6 : 1),
              ),
              child: child!,
            ),
            home: Scaffold(
              body: Align(
                alignment: Alignment.centerLeft,
                child: SizedBox(
                  width: panelWidth,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(24),
                    child: SettingsScreen(repository: repo, onClose: () {}),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      for (final (label, phase) in [
        ('笔记库背景', 'background'),
        ('吸附角度步长', 'angle'),
      ]) {
        await tester.scrollUntilVisible(
          find.text(label),
          260,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.ensureVisible(find.byTooltip(label));
        await tester.pumpAndSettle();
        final before = tester.getRect(find.text(label));
        final button = tester.getRect(find.byTooltip(label));
        await tester.tap(find.byTooltip(label));
        await tester.pumpAndSettle();
        final layout = geometry(tester);
        final card = layout.card as Rect, menu = layout.menu as Rect;
        expect(card.width, closeTo(button.width * 1.2, .01));
        expect(card.expandToInclude(menu).right, greaterThan(panelWidth));
        expect(menu.right, lessThanOrEqualTo(width - 12 + .01));
        await capture(tester, key, 'actual-settings-$phase-$width');
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(tester.getRect(find.text(label)), before);
      }
      await tester.pumpWidget(const SizedBox());
      await repo.close();
      expect(tester.takeException(), isNull);
    });
  }
  for (final (name, size, alignment, scale, brightness) in [
    (
      'right',
      const Size(1000, 700),
      Alignment.centerLeft,
      1.0,
      Brightness.dark,
    ),
    (
      'left',
      const Size(1000, 700),
      Alignment.bottomRight,
      1.0,
      Brightness.light,
    ),
    ('down', const Size(320, 800), Alignment.topCenter, 1.0, Brightness.dark),
    ('up', const Size(320, 800), Alignment.bottomCenter, 1.6, Brightness.light),
  ]) {
    testWidgets('whole value button $name scales before global menu', (
      tester,
    ) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.runAsync(() async {
        await (FontLoader('NotoSansSC')
              ..addFont(loadFontFixture('assets/fonts/NotoSansSC-Regular.ttf')))
            .load();
        await (FontLoader('packages/lucide_icons_flutter/Lucide')..addFont(
              loadFontFixture(
                'packages/lucide_icons_flutter/assets/lucide.ttf',
              ),
            ))
            .load();
      });
      final root = GlobalKey();
      var selected = '';
      await tester.pumpWidget(
        RepaintBoundary(
          key: root,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: buildNoteTheme(brightness),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                padding: const EdgeInsets.fromLTRB(12, 24, 12, 20),
                textScaler: TextScaler.linear(scale),
              ),
              child: child!,
            ),
            home: Scaffold(
              body: Align(
                alignment: alignment,
                child: Padding(
                  padding: const EdgeInsets.all(32),
                  child: SizedBox(
                    width: 220,
                    height: 100,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: ColoredBox(
                        color: Colors.transparent,
                        child: SettingChoice<String>(
                          label: '背景',
                          valueLabel: '冬日窗边',
                          menuKey: const ValueKey('source'),
                          itemBuilder: (_) => const [
                            PopupMenuItem(value: 'choose', child: Text('选择图片')),
                            PopupMenuItem(
                              value: 'clear',
                              textStyle: noteDestructiveTextStyle,
                              child: Text('移除背景'),
                            ),
                          ],
                          onSelected: (value) => selected = value,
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
      final source = tester.getRect(find.byType(NoteCardMenuAnchor));
      final label = tester.getRect(find.text('背景'));
      expect(source.overlaps(label), isFalse);
      final normalPixel = await pixelAt(
        tester,
        root,
        source.topLeft + Offset(6, source.height / 2),
      );
      await capture(tester, root, '$name-normal');
      final sourceFocus = Focus.of(tester.element(find.text('冬日窗边')));
      if (name == 'right') {
        sourceFocus.requestFocus();
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      } else {
        await tester.tap(find.byKey(const ValueKey('source')));
      }
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 144));
      final growing = geometry(tester);
      expect(
        (growing.card as Rect).size.width,
        closeTo(source.width * 1.2, .01),
      );
      expect((growing.menu as Rect).isEmpty, isTrue);
      await capture(tester, root, '$name-lift');
      await tester.pumpAndSettle();
      final layout = geometry(tester);
      final card = layout.card as Rect, menu = layout.menu as Rect;
      expect(card.size.height, closeTo(source.height * 1.2, .01));
      expect(menu.width, greaterThanOrEqualTo(noteCommandMenuMinWidth));
      expect(layout.horizontal, name == 'right' || name == 'left');
      expect(layout.positive, name == 'right' || name == 'down');
      final liftedPixel = await pixelAt(
        tester,
        root,
        card.topLeft + Offset(6 * 1.2, card.height / 2),
      );
      for (var i = 0; i < 3; i++) {
        expect((normalPixel[i] - liftedPixel[i]).abs(), lessThanOrEqualTo(20));
      }
      final safe = Rect.fromLTRB(24, 36, size.width - 24, size.height - 32);
      expect(safe.inflate(.01).contains(card.topLeft), isTrue);
      expect(safe.inflate(.01).contains(menu.bottomRight), isTrue);
      final row = tester.widget<TextButton>(
        find.widgetWithText(TextButton, '选择图片'),
      );
      expect(row.style!.backgroundColor!.resolve({}), Colors.transparent);
      await capture(tester, root, name);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 168));
      final closing = geometry(tester);
      expect(
        (closing.card as Rect).size.width,
        closeTo(source.width * 1.2, .01),
      );
      expect((closing.menu as Rect).isEmpty, isTrue);
      await tester.pumpAndSettle();
      expect(find.text('选择图片'), findsNothing);
      expect(tester.getRect(find.byType(NoteCardMenuAnchor)), source);
      expect(selected, isEmpty);
      if (name == 'right') {
        expect(sourceFocus.hasPrimaryFocus, isTrue);
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      } else {
        await tester.tap(find.byKey(const ValueKey('source')));
      }
      await tester.pumpAndSettle();
      if (name == 'right') {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump();
        expect(
          tester
              .widget<TextButton>(find.widgetWithText(TextButton, '选择图片'))
              .style!
              .backgroundColor!
              .resolve({}),
          isNot(Colors.transparent),
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      } else {
        await tester.tap(find.text('选择图片'));
      }
      await tester.pumpAndSettle();
      expect(selected, 'choose');
      if (name == 'right') {
        sourceFocus.requestFocus();
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 72));
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.text('选择图片'), findsNothing);
        expect(sourceFocus.hasPrimaryFocus, isTrue);
      }
      expect(tester.takeException(), isNull);
    });
  }
}
