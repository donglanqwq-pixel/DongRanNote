import 'support/editor_navigation.dart';
import 'support/font_fixtures.dart';
import 'support/library_actions.dart';

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/ui/input_tool_button.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';
import 'package:lightweight_notes/ui/note_color_controls.dart';
import 'package:lightweight_notes/ui/note_menu.dart';

void main() {
  testWidgets('long press fires at 250ms and does not select a tool', (
    tester,
  ) async {
    var holds = 0, taps = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: InputToolButton(
            icon: Icons.edit,
            label: 'pen',
            fingerSelected: false,
            pencilSelected: true,
            onSelected: (_) => taps++,
            onLongPress: () => holds++,
          ),
        ),
      ),
    );
    final gesture = await tester.startGesture(
      tester.getCenter(find.byTooltip('pen')),
    );
    await tester.pump(const Duration(milliseconds: 249));
    expect(holds, 0);
    await tester.pump(const Duration(milliseconds: 1));
    expect(holds, 1);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(taps, 0);
  });

  for (final dark in [false, true]) {
    for (final width in [390.0, 1100.0]) {
      testWidgets(
        'unified panels square colors values outside close hug $dark $width',
        (tester) async {
          tester.view.physicalSize = Size(width, 844);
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
              'MaterialIcons': 'fonts/MaterialIcons-Regular.otf',
            }.entries) {
              await (FontLoader(
                font.key,
              )..addFont(loadFontFixture(font.value))).load();
            }
          });
          final store = MemoryKeyValueStore();
          final repo = await LibraryRepository.open(store: store);
          await repo.saveSettings({'theme': dark ? 'dark' : 'light'});
          final note = await repo.createNotebook('面板验收');
          final captureKey = GlobalKey();
          await tester.pumpWidget(
            RepaintBoundary(
              key: captureKey,
              child: NotesApp(repository: repo),
            ),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.text('面板验收'));
          await tester.pumpAndSettle();
          final canvas = tester.widget<NoteCanvas>(find.byType(NoteCanvas));
          final original = canvas.coordinator.pencilTool;
          Future<void> shot(String stage) => tester.runAsync(() async {
            final image =
                await (captureKey.currentContext!.findRenderObject()!
                        as RenderRepaintBoundary)
                    .toImage();
            try {
              final bytes = await image.toByteData(
                format: ui.ImageByteFormat.rawRgba,
              );
              final file = File(
                'artifacts/reports/verification/ui-current-revision/panels/${dark ? 'dark' : 'light'}-${width.toInt()}-$stage.jpg',
              );
              await file.parent.create(recursive: true);
              await file.writeAsBytes(
                img.encodeJpg(
                  img.Image.fromBytes(
                    width: image.width,
                    height: image.height,
                    bytes: bytes!.buffer,
                    numChannels: 4,
                  ),
                  quality: 78,
                ),
              );
            } finally {
              image.dispose();
            }
          });
          Future<void> hold(String label) async {
            final target = find.byTooltip(label);
            await tester.ensureVisible(target);
            final pointer = await tester.startGesture(
              tester.getCenter(target),
              kind: ui.PointerDeviceKind.stylus,
            );
            await tester.pump(const Duration(milliseconds: 250));
            await pointer.up();
            await tester.pumpAndSettle();
          }

          final panel = find.byKey(const ValueKey('toolbar-property-bar'));
          await hold('书写笔');
          expect(panel, findsOneWidget);
          expect(canvas.coordinator.pencilTool, original);
          expect(find.byTooltip('关闭笔设置'), findsNothing);
          expect(find.byTooltip('笔触与精确色值'), findsNothing);
          for (final kind in BrushKind.values) {
            expect(
              find.widgetWithText(ChoiceChip, switch (kind) {
                BrushKind.fountain => '钢笔',
                BrushKind.ballpoint => '圆珠笔',
                BrushKind.pencil => '铅笔',
                BrushKind.brush => '毛笔',
                BrushKind.highlighter => '荧光笔',
              }),
              findsOneWidget,
            );
          }
          final palette = tester.getSize(
            find.byKey(const ValueKey('brush-primary-palette')),
          );
          final chipContext = tester.element(find.byType(ChoiceChip).first);
          expect(Theme.of(chipContext).canvasColor, Colors.transparent);
          expect(
            Theme.of(chipContext).chipTheme.labelStyle!.color,
            NoteGlassSurface.foregroundOf(chipContext),
          );
          expect(palette.height, closeTo(palette.width * 3 / 8, .01));
          final opacityControl = find.ancestor(
            of: find.byKey(const ValueKey('brush-opacity')),
            matching: find.byType(NoteColorSlider),
          );
          expect(
            find.descendant(of: opacityControl, matching: find.text('100%')),
            findsOneWidget,
          );
          expect(find.text('2.6'), findsOneWidget);
          final surface = tester.widget<NoteGlassSurface>(panel);
          expect(surface.borderColor, Colors.transparent);
          expect(surface.paintBackground, isFalse);
          final base = tester.widget<Material>(
            find.descendant(of: panel, matching: find.byType(Material)).first,
          );
          expect(base.color, Colors.transparent);
          final bounds = tester.getRect(panel);
          expect(bounds.left, greaterThanOrEqualTo(0));
          expect(bounds.right, lessThanOrEqualTo(width));
          expect(bounds.top, greaterThanOrEqualTo(44));
          expect(bounds.bottom, lessThanOrEqualTo(810));
          await shot('pen');
          tester
              .widget<Slider>(find.byKey(const ValueKey('brush-opacity')))
              .onChanged!(.5);
          tester
              .widget<Slider>(find.byKey(const ValueKey('brush-width')))
              .onChanged!(12);
          await tester.pump(const Duration(milliseconds: 200));
          await tester.pumpAndSettle();
          expect(find.text('50%'), findsOneWidget);
          expect(find.text('12.0'), findsOneWidget);
          expect((repo.settings['currentBrush'] as Map)['width'], 12);
          store.failNextCommit = true;
          tester
              .widget<Slider>(find.byKey(const ValueKey('brush-width')))
              .onChanged!(13);
          await tester.tapAt(Offset(width - 16, 790));
          await tester.pumpAndSettle();
          expect(panel, findsOneWidget);
          expect((repo.settings['currentBrush'] as Map)['width'], 12);
          expect(find.text('工具属性未保存，请重试'), findsOneWidget);
          await tester.tapAt(Offset(width - 16, 790));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 80));
          await shot('pen-exit-80');
          await tester.pumpAndSettle();
          expect(panel, findsNothing);
          expect((repo.settings['currentBrush'] as Map)['opacity'], .5);
          expect((repo.settings['currentBrush'] as Map)['width'], 13);
          await hold('橡皮擦');
          expect(panel, findsOneWidget);
          expect(tester.getSize(panel).height, lessThan(280));
          await shot('eraser');
          await tester.tapAt(Offset(width - 16, 790));
          await tester.pumpAndSettle();
          expect(panel, findsNothing);
          await tester.ensureVisible(find.byTooltip('更多工具'));
          await tester.tap(find.byTooltip('更多工具'));
          await tester.pumpAndSettle();
          final row = find.byKey(const ValueKey('toolbar-secondary-actions'));
          final tips = [
            '返回笔记库',
            '插入几何图形',
            '粘贴',
            '插入文字',
            '插入媒体',
            '文件',
            '框选截图',
            '笔记与页面',
            '收起工具栏',
            '设置',
          ];
          for (final label in tips) {
            expect(find.byTooltip(label), findsOneWidget);
          }
          expect(
            find.descendant(of: row, matching: find.byType(Tooltip)),
            findsNWidgets(tips.length),
          );
          await shot('secondary');
          await tester.ensureVisible(find.byTooltip('收起工具栏'));
          await tester.tap(find.byTooltip('收起工具栏'));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 80));
          await shot('secondary-exit-80');
          await tester.pumpAndSettle();
          expect(row, findsNothing);
          expect(
            tester.getSize(find.byKey(const ValueKey('floating-toolbar'))),
            const Size.square(44),
          );
          expect(find.byTooltip('更多工具'), findsNothing);
          expect(find.byTooltip('展开工具栏'), findsOneWidget);
          await tester.tap(find.byTooltip('展开工具栏'));
          await tester.pumpAndSettle();
          expect(
            find.byKey(const ValueKey('floating-toolbar')),
            findsOneWidget,
          );
          expect(find.byTooltip('更多工具'), findsOneWidget);
          await tapReturnToLibrary(tester);
          await tester.pumpAndSettle();
          await openLibraryCardMenu(
            tester,
            find.byKey(ValueKey('note-card-${note.id}')),
          );
          await tester.pumpAndSettle();
          final menu = find.byKey(const ValueKey('card-menu-items'));
          expect(menu, findsOneWidget);
          expect(tester.getSize(menu).width, lessThan(320));
          final clip = find.byWidgetPredicate(
            (widget) =>
                widget is ClipPath &&
                widget.clipper.runtimeType.toString() == '_CardMenuClip',
          );
          expect(
            find.descendant(of: clip, matching: find.byType(BackdropFilter)),
            findsOneWidget,
          );
          await shot('context-menu');
          await tester.tapAt(Offset(width - 10, 780));
          await tester.pumpAndSettle();
          expect(menu, findsNothing);
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox());
          await tester.pumpAndSettle();
          await repo.close();
        },
      );
    }
  }
}
