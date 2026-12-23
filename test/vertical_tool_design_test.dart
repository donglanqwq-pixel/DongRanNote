import 'support/font_fixtures.dart';

import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/ui/input_tool_button.dart';

void main() {
  for (final sample in [
    ('top', 390.0, 'light', 1.0),
    ('bottom', 390.0, 'dark', 1.6),
    ('left', 390.0, 'light', 1.0),
    ('right', 390.0, 'light', 1.0),
    ('top', 1100.0, 'light', 1.0),
    ('top', 1100.0, 'dark', 1.6),
  ]) {
    final (dock, width, theme, scale) = sample;
    testWidgets('original vertical tool design $sample', (tester) async {
      tester.view.physicalSize = Size(width, 844);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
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
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      await repo.saveSettings({
        'toolbarDock': dock,
        'theme': theme,
        // Recent colors are committed on panel close, not on width edits.
        'recentBrushColors': [0xff326ea5],
      });
      await repo.createNotebook('原图结构');
      final boundary = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: NotesApp(repository: repo),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('原图结构'));
      await tester.pumpAndSettle();
      final toolbar = find.byKey(const ValueKey('floating-toolbar'));
      if (dock == 'top' || dock == 'bottom') {
        expect(
          tester.getSize(toolbar).height,
          closeTo(width < 600 ? 56 * 2 / 3 : 56, .01),
        );
      }
      expect(find.text('钢笔'), findsNothing); // No always-on pen-type row.
      final modalCount = find.byType(ModalBarrier).evaluate().length;
      final pen = find.byWidgetPredicate(
        (widget) => widget is InputToolButton && widget.label == '书写笔',
      );
      await tester.ensureVisible(pen);
      await tester.longPress(pen);
      await tester.pumpAndSettle();
      final bar = find.byKey(const ValueKey('toolbar-property-bar'));
      expect(bar, findsOneWidget);
      expect(find.byType(ModalBarrier).evaluate().length, modalCount);
      final toolbarRect = tester.getRect(toolbar);
      final panelRect = tester.getRect(bar);
      final preferredWidth = width < 600 ? 279.0 : 340.0;
      final expectedWidth = dock == 'left' || dock == 'right'
          ? (width - 16 - toolbarRect.width - 28).clamp(0, preferredWidth)
          : preferredWidth;
      expect(panelRect.width, expectedWidth);
      switch (dock) {
        case 'bottom':
          expect(toolbarRect.top - panelRect.bottom, closeTo(28, .01));
        case 'left':
          expect(panelRect.left - toolbarRect.right, closeTo(28, .01));
        case 'right':
          expect(toolbarRect.left - panelRect.right, closeTo(28, .01));
        default:
          expect(panelRect.top - toolbarRect.bottom, closeTo(28, .01));
      }
      expect(tester.getRect(bar).bottom, lessThanOrEqualTo(844));
      expect(tester.getRect(bar).left, greaterThanOrEqualTo(0));
      expect(tester.getRect(bar).right, lessThanOrEqualTo(width));
      if (width == 1100 && dock == 'top') {
        expect(
          tester.getRect(bar).center.dx,
          closeTo(tester.getCenter(pen).dx, 1),
        );
      }
      expect(
        tester
            .getTopLeft(find.byKey(const ValueKey('brush-primary-palette')))
            .dy,
        lessThan(
          tester.getTopLeft(find.byKey(const ValueKey('brush-hsl-card'))).dy,
        ),
      );
      expect(
        tester.getTopLeft(find.byKey(const ValueKey('brush-hsl-card'))).dy,
        lessThan(tester.getTopLeft(find.text('不透明度')).dy),
      );
      expect(
        tester.getTopLeft(find.text('不透明度')).dy,
        lessThan(tester.getTopLeft(find.text('粗细')).dy),
      );
      expect(find.text('钢笔'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('brush-primary-palette')),
        findsOneWidget,
      );
      expect(find.text('常用颜色'), findsNothing);
      expect(find.widgetWithText(TextButton, 'HSL'), findsNothing);
      expect(find.widgetWithText(TextButton, '粗细/透明度'), findsNothing);
      Future<void> shot(String suffix) => tester.runAsync(() async {
        final image =
            await (boundary.currentContext!.findRenderObject()!
                    as RenderRepaintBoundary)
                .toImage();
        final bytes = await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        );
        final f = File(
          'artifacts/reports/verification/donglan/vertical-original-$dock-${width.toInt()}-$theme-$scale$suffix.jpg',
        );
        await f.parent.create(recursive: true);
        await f.writeAsBytes(
          img.encodeJpg(
            img.Image.fromBytes(
              width: image.width,
              height: image.height,
              bytes: bytes!.buffer,
              numChannels: 4,
              order: img.ChannelOrder.rgba,
            ),
            quality: 76,
          ),
        );
        image.dispose();
      });
      await shot('');
      await tester.ensureVisible(find.text('粗细'));
      await tester.pumpAndSettle();
      final slider = find.byKey(const ValueKey('brush-width'));
      final sliderNodes = <SemanticsNode>[];
      bool collectSlider(SemanticsNode node) {
        if (node.getSemanticsData().flagsCollection.isSlider) {
          sliderNodes.add(node);
        }
        node.visitChildren(collectSlider);
        return true;
      }

      collectSlider(tester.getSemantics(slider));
      expect(sliderNodes, hasLength(1));
      final semantics = sliderNodes.single.getSemanticsData();
      expect(semantics.label, '粗细');
      expect(semantics.value, contains('粗细'));
      expect(semantics.hasAction(ui.SemanticsAction.increase), isTrue);
      tester.widget<Slider>(slider).onChanged!(12);
      await tester.pump(const Duration(milliseconds: 220));
      await tester.pumpAndSettle();
      expect((repo.settings['currentBrush'] as Map)['width'], 12);
      expect(find.byTooltip('笔触与精确色值'), findsNothing);
      expect(find.text('钢笔'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('brush-primary-palette')),
        findsOneWidget,
      );
      expect(
        tester.getTopLeft(find.text('钢笔')).dy,
        lessThan(
          tester
              .getTopLeft(find.byKey(const ValueKey('brush-primary-palette')))
              .dy,
        ),
      );
      await tester.ensureVisible(find.text('最近颜色'));
      await tester.pumpAndSettle();
      expect(find.text('最近颜色').hitTestable(), findsOneWidget);
      await tester.ensureVisible(find.text('平滑'));
      await tester.pumpAndSettle();
      expect(find.text('平滑').hitTestable(), findsOneWidget);
      tester.view.physicalSize = const Size(374, 700);
      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel('HSL 饱和度与亮度色彩区域'), findsNothing);
      for (final key in ['brush-hue', 'brush-saturation', 'brush-lightness']) {
        final track = find.byKey(ValueKey(key));
        await tester.ensureVisible(track);
        await tester.pumpAndSettle();
        expect(track.hitTestable(), findsOneWidget);
        final trackRect = tester.getRect(track);
        final panelBounds = tester.getRect(bar);
        expect(trackRect.left, greaterThanOrEqualTo(panelBounds.left));
        expect(trackRect.right, lessThanOrEqualTo(panelBounds.right));
        expect(trackRect.top, greaterThanOrEqualTo(panelBounds.top));
        expect(trackRect.bottom, lessThanOrEqualTo(panelBounds.bottom));
      }
      final bounds = tester.getRect(bar);
      expect(bounds.left, greaterThanOrEqualTo(0));
      expect(bounds.right, lessThanOrEqualTo(374));
      expect(bounds.bottom, lessThanOrEqualTo(700));
      await shot('-resized');
      await tester.tapAt(const Offset(362, 688));
      await tester.pumpAndSettle();
      expect(bar, findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      await repo.close();
    });
  }
}
