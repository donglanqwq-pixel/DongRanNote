import 'support/font_fixtures.dart';

import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';
import 'package:lightweight_notes/ui/input_tool_button.dart';
import 'package:lightweight_notes/ui/note_menu.dart';
import 'package:lightweight_notes/core/interaction.dart';

void main() {
  for (final scenario in [
    ('top', 390.0, 'light', 1.0),
    ('bottom', 390.0, 'light', 1.0),
    ('left', 390.0, 'light', 1.0),
    ('right', 390.0, 'light', 1.0),
    ('top', 1100.0, 'dark', 1.6),
    ('bottom', 390.0, 'dark', 1.6),
  ]) {
    final (dock, width, theme, scale) = scenario;
    testWidgets(
      'inline properties $dock $width $theme $scale stay inward without modal',
      (tester) async {
        tester.view.physicalSize = Size(width, 844);
        tester.view.devicePixelRatio = 1;

        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.runAsync(() async {
          await (FontLoader('NotoSansSC')..addFont(
                loadFontFixture('assets/fonts/NotoSansSC-Regular.ttf'),
              ))
              .load();
          await (FontLoader('packages/lucide_icons_flutter/Lucide')..addFont(
                rootBundle.load(
                  'packages/lucide_icons_flutter/assets/lucide.ttf',
                ),
              ))
              .load();
        });
        final store = MemoryKeyValueStore();
        final repo = await LibraryRepository.open(store: store);
        // Imported values can exceed the default 2–60 slider range.
        final radius = switch (dock) {
          'left' => .1,
          'right' => 200.0,
          _ => 9.0,
        };
        await repo.saveSettings({
          'toolbarDock': dock,
          'theme': theme,
          'eraserRadius': radius,
        });
        await repo.createNotebook('属性栏');
        final boundary = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: NotesApp(repository: repo),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('属性栏'));
        await tester.pumpAndSettle();
        final canvas = tester.widget<NoteCanvas>(find.byType(NoteCanvas));
        final penButton = find.byWidgetPredicate(
          (widget) => widget is InputToolButton && widget.label == '书写笔',
        );
        final selected = canvas.coordinator.pencilTool;
        final barriers = find.byType(ModalBarrier).evaluate().length;
        await tester.ensureVisible(find.byTooltip('更多工具'));
        await tester.tap(find.byTooltip('更多工具'));
        await tester.pumpAndSettle();
        await tester.ensureVisible(penButton);
        await tester.longPress(penButton);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        final propertyFade = find
            .descendant(
              of: find.byKey(const ValueKey('toolbar-properties-position')),
              matching: find.byType(FadeTransition),
            )
            .first;
        final partial = tester
            .widget<FadeTransition>(propertyFade)
            .opacity
            .value;
        // Opening properties alone preserves the secondary row. Staged
        // retirement applies to a dock/axis change, not an ordinary open.
        expect(partial, inExclusiveRange(0, 1));
        expect(
          find.byKey(const ValueKey('toolbar-secondary-actions')),
          findsOneWidget,
        );
        await tester.pumpAndSettle();
        expect(tester.widget<FadeTransition>(propertyFade).opacity.value, 1);
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.byType(ModalBarrier).evaluate().length, barriers);
        expect(canvas.coordinator.pencilTool, selected);
        final bar = find.byKey(const ValueKey('toolbar-property-bar'));
        expect(bar, findsOneWidget);
        if (theme == 'dark') {
          expect(
            tester
                .widget<FadeTransition>(
                  find
                      .descendant(
                        of: find.byKey(
                          const ValueKey('toolbar-properties-position'),
                        ),
                        matching: find.byType(FadeTransition),
                      )
                      .first,
                )
                .opacity
                .value,
            1,
          );
        }
        final rect = tester.getRect(bar);
        final toolbar = tester.getRect(
          find.byKey(const ValueKey('floating-toolbar')),
        );
        switch (dock) {
          case 'bottom':
            expect(toolbar.top - rect.bottom, closeTo(28, .01));
          case 'left':
            expect(rect.left - toolbar.right, closeTo(28, .01));
          case 'right':
            expect(toolbar.left - rect.right, closeTo(28, .01));
          default:
            expect(rect.top - toolbar.bottom, closeTo(28, .01));
        }
        expect(rect.bottom, lessThanOrEqualTo(844));
        expect(rect.left, greaterThanOrEqualTo(0));
        expect(rect.right, lessThanOrEqualTo(width));
        expect(find.byTooltip('笔触与精确色值'), findsNothing);
        final preset = find.bySemanticsLabel('颜色 #f7b4c6').first;
        await tester.ensureVisible(preset);
        await tester.tap(preset);
        await tester.pumpAndSettle();
        expect((repo.settings['currentBrush'] as Map)['color'], 0xfff7b4c6);
        final count = canvas.editor.page.objects.length;
        final pen = await tester.startGesture(
          Offset(width - 4, 650),
          kind: ui.PointerDeviceKind.stylus,
        );
        await pen.moveBy(const Offset(-1, 20));
        await pen.up();
        await tester.pumpAndSettle();
        expect(bar, findsNothing);
        // A clear area outside the toolbar is live; for bottom docking use only route check here.
        if (dock == 'top') {
          expect(canvas.editor.page.objects.length, greaterThan(count));
        }
        await tester.ensureVisible(penButton);
        await tester.longPress(penButton);
        await tester.pumpAndSettle();
        Future<void> capture(String suffix) => tester.runAsync(() async {
          final im =
              await (boundary.currentContext!.findRenderObject()!
                      as RenderRepaintBoundary)
                  .toImage();
          final b = await im.toByteData(format: ui.ImageByteFormat.png);
          final f = File(
            'artifacts/reports/verification/donglan/inline-properties-$dock-${width.toInt()}-$theme-$scale$suffix.png',
          );
          await f.parent.create(recursive: true);
          await f.writeAsBytes(b!.buffer.asUint8List());
          im.dispose();
        });
        await capture('');
        await tester.ensureVisible(
          find.byKey(const ValueKey('brush-hsl-card')),
        );
        await tester.pumpAndSettle();
        final hsl = tester.getRect(
          find.byKey(const ValueKey('brush-hsl-card')),
        );
        expect(hsl.left, greaterThanOrEqualTo(rect.left));
        expect(hsl.right, lessThanOrEqualTo(rect.right));
        await capture('-hsl');
        await tester.ensureVisible(find.text('粗细'));
        await tester.pumpAndSettle();
        expect(find.text('粗细').hitTestable(), findsOneWidget);
        await capture('-width');
        await tester.tapAt(Offset(width - 12, 832));
        await tester.pumpAndSettle();
        expect(bar, findsNothing);
        await tester.ensureVisible(find.byTooltip('更多工具'));
        await tester.tap(find.byTooltip('更多工具'));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.byTooltip('橡皮擦'));
        final heldEraser = await tester.startGesture(
          tester.getCenter(find.byTooltip('橡皮擦')),
        );
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('橡皮擦属性'), findsOneWidget);
        await heldEraser.up();
        await tester.pumpAndSettle();
        expect(find.text('橡皮擦属性'), findsOneWidget);
        expect(
          tester.widget<NoteGlassSurface>(bar).borderColor,
          Colors.transparent,
        );
        expect(
          find.byWidgetPredicate(
            (w) =>
                w is CustomPaint &&
                w.painter.runtimeType.toString() == '_ToolPropertyConnection',
          ),
          findsOneWidget,
        );
        await capture('-eraser');
        final eraserButton = find.byWidgetPredicate(
          (w) => w is InputToolButton && w.label == '橡皮擦',
        );
        expect(
          tester.widget<InputToolButton>(eraserButton).propertiesActive,
          isTrue,
        );
        expect(
          tester
              .widget<AnimatedScale>(
                find.descendant(
                  of: eraserButton,
                  matching: find.byType(AnimatedScale),
                ),
              )
              .scale,
          1,
        );
        await tester.pumpAndSettle();
        expect(canvas.coordinator.pencilTool, InputTool.pen);
        final slider = tester.widget<Slider>(find.byType(Slider));
        expect(slider.value, radius);
        expect(repo.settings['eraserRadius'], radius);
        slider.onChanged!(25);
        await tester.pump();
        expect(
          tester
              .widget<NoteCanvas>(find.byType(NoteCanvas))
              .settings['eraserRadius'],
          25,
        );
        await tester.pump(const Duration(milliseconds: 200));
        await tester.pumpAndSettle();
        expect(repo.settings['eraserRadius'], 25);
        expect(find.byType(AlertDialog), findsNothing);
        for (final label in ['圈选', '移动']) {
          await tester.ensureVisible(find.byTooltip(label));
          final held = await tester.startGesture(
            tester.getCenter(find.byTooltip(label)),
          );
          await tester.pump(const Duration(milliseconds: 300));
          await held.up();
          await tester.pumpAndSettle();
          final button = find.byWidgetPredicate(
            (w) => w is InputToolButton && w.label == label,
          );
          expect(
            tester.widget<InputToolButton>(button).propertiesActive,
            isTrue,
          );
          expect(
            tester
                .widget<AnimatedScale>(
                  find.descendant(
                    of: button,
                    matching: find.byType(AnimatedScale),
                  ),
                )
                .scale,
            1,
          );
          expect(
            tester.widget<NoteGlassSurface>(bar).borderColor,
            Colors.transparent,
          );
          expect(
            find.byWidgetPredicate(
              (w) =>
                  w is CustomPaint &&
                  w.painter.runtimeType.toString() == '_ToolPropertyConnection',
            ),
            findsOneWidget,
          );
          await capture(label == '圈选' ? '-lasso' : '-move');
          await tester.pumpAndSettle();
        }
        await tester.ensureVisible(penButton);
        await tester.longPress(penButton);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('inline-pen-properties')),
          findsOneWidget,
        );
        await tester.longPress(penButton);
        await tester.pumpAndSettle();
        expect(bar, findsNothing);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
        await repo.close();
      },
    );
  }
}
