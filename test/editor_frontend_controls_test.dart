import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/ui/brush_popover.dart';
import 'package:lightweight_notes/ui/input_tool_button.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';

import 'support/font_fixtures.dart';

void main() {
  for (final width in [390.0, 1100.0]) {
    for (final theme in ['light', 'dark']) {
      testWidgets('page rail and direct jump $width $theme', (tester) async {
        tester.view.physicalSize = Size(width, 900);
        tester.view.devicePixelRatio = 1;
        tester.view.padding = const FakeViewPadding(top: 44, bottom: 34);
        tester.view.viewPadding = const FakeViewPadding(top: 44, bottom: 34);
        tester.platformDispatcher.textScaleFactorTestValue = 1.6;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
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
        await repo.saveSettings({'theme': theme});
        final note = await repo.createNotebook('页面控件');
        final pages = [
          for (var i = 0; i < 5; i++)
            NotePage(id: 'control-page-$i', automaticBlank: i >= 3),
        ];
        await repo.saveNotebook(note.copyWith(pages: pages));
        final capture = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: capture,
            child: NotesApp(repository: repo),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('页面控件'));
        await tester.pumpAndSettle();
        final canvas = tester.widget<NoteCanvas>(find.byType(NoteCanvas));
        Future<void> shot(String phase) => tester.runAsync(() async {
          final image =
              await (capture.currentContext!.findRenderObject()!
                      as RenderRepaintBoundary)
                  .toImage();
          final bytes = (await image.toByteData(
            format: ui.ImageByteFormat.png,
          ))!.buffer.asUint8List();
          final out = File(
            'artifacts/reports/verification/frontend-toolbar-round/editor/$width-$theme-$phase.jpg',
          );
          await out.parent.create(recursive: true);
          await out.writeAsBytes(
            img.encodeJpg(img.decodePng(bytes)!, quality: 86),
          );
          image.dispose();
        });
        await tester.ensureVisible(find.byTooltip('更多工具'));
        await tester.tap(find.byTooltip('更多工具'));
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byTooltip('插入几何图形'),
            matching: find.byIcon(LucideIcons.triangle),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byTooltip('笔记与页面'),
            matching: find.byIcon(LucideIcons.squareMenu),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byTooltip('粘贴'),
            matching: find.byIcon(LucideIcons.clipboardPaste),
          ),
          findsOneWidget,
        );
        await tester.ensureVisible(find.byTooltip('笔记与页面'));
        await tester.tap(find.byTooltip('笔记与页面'));
        await tester.pumpAndSettle();
        expect(find.text('已保存到本机'), findsNothing);
        final utility = find.byKey(const ValueKey('editor-utility-panel'));
        final navigation = find.byKey(const ValueKey('page-navigation-toggle'));
        final previous = find.byKey(const ValueKey('page-jump-previous'));
        final next = find.byKey(const ValueKey('page-jump-next'));
        final input = find.byKey(const ValueKey('page-jump-input'));
        expect(tester.widget<TextField>(input).textAlign, TextAlign.center);
        expect(
          tester.getCenter(previous).dx,
          lessThan(tester.getCenter(input).dx),
        );
        expect(tester.getCenter(input).dx, lessThan(tester.getCenter(next).dx));
        expect(
          tester.getRect(next).right,
          lessThanOrEqualTo(tester.getRect(navigation).left),
        );
        expect(
          tester.getCenter(next).dy,
          closeTo(tester.getCenter(navigation).dy, .01),
        );
        await tester.ensureVisible(input);
        await tester.enterText(input, '3');
        await tester.testTextInput.receiveAction(TextInputAction.go);
        await tester.pumpAndSettle();
        expect(canvas.editor.pageIndex, 2);
        expect(find.text('跳转页码'), findsNothing);
        await tester.enterText(input, '2');
        await tester.testTextInput.receiveAction(TextInputAction.go);
        await tester.pumpAndSettle();
        expect(canvas.editor.pageIndex, 1);
        await tester.enterText(input, '999');
        await tester.pump();
        await tester.testTextInput.receiveAction(TextInputAction.go);
        await tester.pumpAndSettle();
        expect(canvas.editor.pageIndex, 1);
        await tester.enterText(input, '2');
        await tester.testTextInput.receiveAction(TextInputAction.go);
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.byTooltip('页面导航'));
        await tester.tap(find.byTooltip('页面导航'));
        await tester.pumpAndSettle();
        final rail = find.byKey(const ValueKey('page-navigation-rail'));
        final utilityRect = tester.getRect(utility);
        for (final control in [navigation, previous, next]) {
          final rect = tester.getRect(control);
          expect(rect.width, greaterThanOrEqualTo(44));
          expect(rect.height, greaterThanOrEqualTo(44));
          expect(rect.center.dy - 16, greaterThan(utilityRect.top + 8));
          expect(rect.center.dy + 16, lessThan(utilityRect.bottom - 8));
          expect(rect.center.dx - 16, greaterThan(utilityRect.left + 8));
          expect(rect.center.dx + 16, lessThan(utilityRect.right - 8));
        }
        final grips = find.descendant(
          of: rail,
          matching: find.byIcon(LucideIcons.gripVertical),
        );
        final xs = tester.getCenter(grips.first).dx;
        for (var i = 0; i < grips.evaluate().length; i++) {
          expect(tester.getCenter(grips.at(i)).dx, closeTo(xs, .01));
        }
        final mouse = await tester.createGesture(
          kind: ui.PointerDeviceKind.mouse,
        );
        await mouse.addPointer(location: tester.getCenter(navigation));
        await tester.pumpAndSettle();
        await shot('rail-hover-top');
        await mouse.moveTo(tester.getCenter(previous));
        await tester.pumpAndSettle();
        await shot('rail-hover-bottom');
        await mouse.removePointer();
        final title = find.byKey(
          const ValueKey('page-title-drag-control-page-0'),
        );
        final before = canvas.editor.notebook.pages.map((p) => p.id).toList();
        final start = tester.getRect(title).centerLeft + const Offset(15, 0);
        final gesture = await tester.startGesture(start);
        await tester.pump();
        for (var step = 1; step <= 12; step++) {
          await gesture.moveTo(start + Offset(0, step * 20));
          await tester.pump(const Duration(milliseconds: 32));
        }
        await tester.pump(const Duration(milliseconds: 600));
        final proxy = tester.widget<Material>(
          find.byKey(const ValueKey('page-drag-preview')),
        );
        expect(proxy.type, MaterialType.transparency);
        expect(proxy.elevation, 0);
        await shot('title-mid-drag');
        await gesture.up();
        await tester.pumpAndSettle();
        expect(
          canvas.editor.notebook.pages.map((p) => p.id).toList(),
          isNot(before),
        );
        expect(canvas.editor.notebook.pages.first.id, 'control-page-1');
        await shot('title-dragged');
        await tester.ensureVisible(navigation);
        await tester.tap(navigation);
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.byTooltip('关闭笔记与页面'));
        await tester.pumpAndSettle();
        expect(find.byTooltip('关闭笔记与页面').hitTestable(), findsOneWidget);
        await tester.tap(find.byTooltip('关闭笔记与页面'));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.byTooltip('更多工具'));
        await tester.ensureVisible(find.byTooltip('收起工具栏'));
        await tester.tap(find.byTooltip('收起工具栏').first);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('collapsed-toolbar-ball')),
          findsOneWidget,
        );
        await tester.tap(find.byTooltip('展开工具栏'));
        await tester.pumpAndSettle();
        expect(find.byTooltip('更多工具'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await repo.close();
      });
    }
  }

  testWidgets(
    'recent colors commit only the final color on closing pen panel',
    (tester) async {
      tester.view.physicalSize = const Size(1100, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      await repo.saveSettings({
        'recentBrushColors': [0xff123456, 0xffabcdef],
        'pencilTool': 'eraser',
      });
      await repo.createNotebook('最近颜色');
      await tester.pumpWidget(NotesApp(repository: repo));
      await tester.pumpAndSettle();
      await tester.tap(find.text('最近颜色'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('调笔'));
      await tester.pumpAndSettle();
      final properties = tester.widget<BrushProperties>(
        find.byType(BrushProperties),
      );
      for (final color in [0xff556677, 0xff778899, 0xffaa8833]) {
        properties.onChanged(BrushPreset(color: color));
        await tester.pump(const Duration(milliseconds: 250));
        await tester.pumpAndSettle();
        expect(repo.settings['recentBrushColors'], [0xff123456, 0xffabcdef]);
        expect(
          tester
              .widget<BrushProperties>(find.byType(BrushProperties))
              .recentColors,
          [0xff123456, 0xffabcdef],
        );
      }
      await tester.tapAt(const Offset(1040, 820));
      await tester.pumpAndSettle();
      expect(find.byType(BrushProperties), findsNothing);
      expect(repo.settings['recentBrushColors'], [
        0xffaa8833,
        0xff123456,
        0xffabcdef,
      ]);
      await tester.tap(find.byTooltip('调笔'));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<BrushProperties>(find.byType(BrushProperties))
            .recentColors
            .first,
        0xffaa8833,
      );
      tester
          .widget<BrushProperties>(find.byType(BrushProperties))
          .onChanged(const BrushPreset(color: 0xff0099aa));
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pumpAndSettle();
      final eraser = tester.widget<InputToolButton>(
        find.ancestor(
          of: find.byTooltip('橡皮擦'),
          matching: find.byType(InputToolButton),
        ),
      );
      eraser.onSelected(ui.PointerDeviceKind.stylus);
      await tester.pumpAndSettle();
      expect(find.byType(BrushProperties), findsNothing);
      expect(repo.settings['recentBrushColors'], [
        0xff0099aa,
        0xffaa8833,
        0xff123456,
        0xffabcdef,
      ]);
      await tester.pumpWidget(const SizedBox());
      await repo.close();
    },
  );

  testWidgets('desktop can grab the right opacity thumb without scrolling', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(1100, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    await repo.createNotebook('端点拖动');
    await tester.pumpWidget(NotesApp(repository: repo));
    await tester.pumpAndSettle();
    await tester.tap(find.text('端点拖动'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('调笔'));
    await tester.pumpAndSettle();
    final opacity = find.byKey(const ValueKey('brush-opacity'));
    await tester.ensureVisible(opacity);
    await tester.pumpAndSettle();
    final rect = tester.getRect(opacity);
    final right = rect.centerRight - const Offset(12, 0);
    final left = rect.centerLeft + const Offset(12, 0);
    final drag = await tester.startGesture(
      right,
      kind: ui.PointerDeviceKind.mouse,
    );
    await drag.moveTo(rect.center);
    await tester.pump();
    await drag.moveTo(left);
    await tester.pump();
    await drag.up();
    await tester.pumpAndSettle();
    expect(tester.widget<Slider>(opacity).value, closeTo(0, .001));
    expect(tester.getRect(opacity).top, closeTo(rect.top, .01));
    expect(find.text('0%'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await repo.close();
  });
}
