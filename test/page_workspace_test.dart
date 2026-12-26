import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/gestures.dart';
import 'package:lightweight_notes/ui/editor_utility_panels.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:material_ui/material_ui.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';
import 'package:lightweight_notes/ui/paper_style_controls.dart';
import 'package:lightweight_notes/ui/page_jump_control.dart';
import 'package:lightweight_notes/ui/setting_choice.dart';
import 'package:lightweight_notes/ui/settings_screen.dart';
import 'package:lightweight_notes/core/editor_controller.dart';

import 'support/font_fixtures.dart';

void main() {
  for (final width in [320.0, 390.0, 1180.0]) {
    for (final dark in [false, true]) {
      testWidgets('retained page workspace $width dark=$dark', (tester) async {
        tester.view.physicalSize = Size(width, 1000);
        tester.view.devicePixelRatio = 1;
        tester.view.padding = const FakeViewPadding(top: 44, bottom: 34);
        tester.view.viewPadding = const FakeViewPadding(top: 44, bottom: 34);
        tester.platformDispatcher.textScaleFactorTestValue = width < 400
            ? 1.6
            : 1;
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
        await repo.saveSettings({'theme': dark ? 'dark' : 'light'});
        final note = await repo.createNotebook('纸张与书签');
        await repo.saveNotebook(
          note.copyWith(
            pages: [
              NotePage(
                id: 'one',
                objects: [
                  NoteObject(
                    id: 'ink',
                    type: ObjectType.ink,
                    points: const [InkPoint(40, 50), InkPoint(180, 160)],
                  ),
                ],
              ),
              NotePage(id: 'two', bookmarked: true, label: '公式'),
              for (var i = 3; i <= 42; i++)
                NotePage(id: 'page-$i', label: '页面 $i'),
            ],
          ),
        );
        final capture = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: capture,
            child: NotesApp(repository: repo),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('纸张与书签'));
        await tester.pumpAndSettle();
        final editor = tester
            .widget<NoteCanvas>(find.byType(NoteCanvas))
            .editor;
        await tester.ensureVisible(find.byTooltip('更多工具'));
        await tester.tap(find.byTooltip('更多工具'));
        await tester.pumpAndSettle();
        final secondary = find.byKey(
          const ValueKey('toolbar-secondary-actions'),
        );
        expect(
          find.descendant(
            of: secondary,
            matching: find.byIcon(LucideIcons.triangle),
          ),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('paste-copied-objects')),
          findsNothing,
        );
        await tester.ensureVisible(find.byTooltip('笔记与页面'));
        await tester.tap(find.byTooltip('笔记与页面'));
        await tester.pumpAndSettle();
        expect(secondary, findsOneWidget);
        final panel = find.byKey(const ValueKey('editor-utility-panel'));
        Finder within(Finder target) =>
            find.descendant(of: panel, matching: target);
        Future<void> tap(String label) async {
          final target = within(find.byTooltip(label));
          await tester.ensureVisible(target);
          await tester.tap(target);
          await tester.pumpAndSettle();
        }

        Future<void> shot(String name) => tester.runAsync(() async {
          final frame =
              await (capture.currentContext!.findRenderObject()
                      as RenderRepaintBoundary)
                  .toImage();
          final bytes = (await frame.toByteData(
            format: ui.ImageByteFormat.png,
          ))!.buffer.asUint8List();
          final file = File(
            'artifacts/reports/verification/embedded-page-workspace-20261117/workspace-$width-$dark-$name.jpg',
          );
          await file.parent.create(recursive: true);
          await file.writeAsBytes(
            image.encodeJpg(image.decodePng(bytes)!, quality: 86),
          );
          frame.dispose();
        });
        expect(tester.getSize(panel).width, width < 600 ? 280 : 340);
        expect(
          tester.getSize(panel).height,
          closeTo(
            tester.getSize(find.byType(EditorUtilityPanels)).height - 24,
            .01,
          ),
        );
        expect(within(find.byTooltip('收起工具栏')), findsNothing);
        expect(within(find.byTooltip('视图')), findsNothing);
        final canvas = tester.widget<NoteCanvas>(find.byType(NoteCanvas));
        canvas.viewport.setTransform(scale: 1.4, rotation: .2);
        await tester.pumpAndSettle();
        await tap('页面导航');
        final navigation = find.byKey(const ValueKey('page-navigation-rail'));
        expect(tester.getSize(navigation).width, greaterThan(240));
        await shot('navigation');
        await tester.enterText(
          find.byKey(const ValueKey('page-jump-input')),
          '2',
        );
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pumpAndSettle();
        expect(editor.pageIndex, 1);
        expect(canvas.viewport.scale, 1.4);
        expect(canvas.viewport.rotation, .2);
        final list = tester.widget<ReorderableListView>(
          find.byType(ReorderableListView),
        );
        final inner = list.scrollController!;
        final outer = tester
            .widget<SingleChildScrollView>(
              find.byKey(const ValueKey('page-workspace-scroll')),
            )
            .controller!;
        await tap('纸张样式');
        outer.jumpTo(0);
        await tester.pumpAndSettle();
        expect(outer.position.maxScrollExtent, greaterThan(0));
        await tester.drag(navigation, const Offset(0, -160));
        await tester.pumpAndSettle();
        expect(inner.offset, greaterThan(0));
        expect(outer.offset, 0);
        inner.jumpTo(inner.position.maxScrollExtent);
        await tester.pumpAndSettle();
        await tester.sendEventToBinding(
          PointerScrollEvent(
            position: tester.getCenter(navigation),
            scrollDelta: const Offset(0, 50),
          ),
        );
        await tester.pumpAndSettle();
        expect(outer.offset, greaterThan(0));
        await tap('纸张样式');
        outer.jumpTo(0);
        inner.jumpTo(246);
        await tester.pumpAndSettle();
        await tester.tap(
          find.byWidgetPredicate(
            (widget) =>
                widget is Semantics && widget.properties.label == '第 2 页，书签',
          ),
        );
        await tester.pumpAndSettle();
        expect(editor.pageIndex, 1);
        expect(canvas.viewport.scale, 1.4);
        expect(canvas.viewport.rotation, .2);
        inner.jumpTo(width < 600 ? 80 : 0);
        await tester.pumpAndSettle();
        final title = find.byKey(const ValueKey('page-title-drag-one'));
        final drag = await tester.startGesture(
          tester.getTopLeft(title) + const Offset(24, 20),
        );
        await drag.moveBy(const Offset(0, 10));
        await tester.pump();
        await drag.moveTo(
          Offset(
            tester.getRect(navigation).left + 40,
            math.min(
                  tester.getRect(navigation).bottom,
                  tester
                      .getRect(
                        find.byKey(const ValueKey('page-workspace-viewport')),
                      )
                      .bottom,
                ) -
                8,
          ),
        );
        for (var frame = 0; frame < 90; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
        }
        await drag.up();
        await tester.pumpAndSettle();
        expect(editor.notebook.pages.first.id, isNot('one'));
        editor.reorderPage(
          editor.notebook.pages.indexWhere((p) => p.id == 'one'),
          0,
        );
        await tester.pumpAndSettle();
        await tester.ensureVisible(within(find.byTooltip('页面导航')));
        await tap('页面导航');
        final actualSize = within(find.byTooltip('视口 100%'));
        await tester.ensureVisible(actualSize);
        final canvasState = tester.state<NoteCanvasState>(
          find.byType(NoteCanvas),
        );
        final screenCenter = canvasState.viewportSize.center(Offset.zero);
        final docCenter = canvas.viewport.screenToDocument(screenCenter);
        final startingScale = canvas.viewport.scale;
        await tester.tap(actualSize);
        await tester.pump();
        expect(canvas.viewport.scale, startingScale);
        await tester.pump(const Duration(milliseconds: 110));
        expect(canvas.viewport.scale, inExclusiveRange(1, startingScale));
        expect(canvas.viewport.rotation, .2);
        expect(
          (canvas.viewport.documentToScreen(docCenter) - screenCenter).distance,
          lessThan(.001),
        );
        await tester.pumpAndSettle();
        expect(canvas.viewport.scale, 1);
        await tap('画布归正 0°');
        expect(canvas.viewport.rotation, 0);
        await tap('适合页面');
        expect(panel, findsOneWidget);
        final prior = canvas.viewport.translation;
        await tester.sendEventToBinding(
          PointerScrollEvent(
            position: Offset(width - 10, 500),
            scrollDelta: const Offset(0, 35),
          ),
        );
        await tester.pumpAndSettle();
        expect(canvas.viewport.translation, isNot(prior));
        expect(panel, findsOneWidget);
        final jump = tester.getRect(find.byType(PageJumpControl));
        expect(
          tester.getCenter(find.byKey(const ValueKey('page-jump-input'))).dx,
          lessThanOrEqualTo(jump.center.dx + 1),
        );
        editor.setPage(0);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('page-jump-next')));
        await tester.pumpAndSettle();
        expect(editor.pageIndex, 1);
        await tap('书签');
        expect(within(find.text('移除当前页书签')), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('page-bookmarks-section')),
            matching: find.text('2 · 公式'),
          ),
          findsOneWidget,
        );
        await shot('bookmarks');
        await tap('书签');
        await tap('纸张样式');
        expect(within(find.byType(PaperStyleControls)), findsOneWidget);
        final scopes = within(find.byType(SettingChoice<PaperStyleScope>));
        final scopeMenu = find
            .descendant(of: scopes, matching: find.byType(TextButton))
            .first;
        await tester.ensureVisible(scopeMenu);
        await tester.tap(scopeMenu);
        await tester.pumpAndSettle();
        await tester.tap(find.text('后续新页').last);
        await tester.pumpAndSettle();
        await tester.ensureVisible(
          find.byKey(const ValueKey('paper-kind-menu')),
        );
        await tester.tap(find.byKey(const ValueKey('paper-kind-menu')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('点阵').last);
        await tester.pumpAndSettle();
        expect(editor.notebook.newPageStyle!.kind, BackgroundKind.dots);
        expect(editor.notebook.pages.first.objects.single.id, 'ink');
        expect(panel, findsOneWidget);
        expect(within(find.byType(PaperStyleControls)), findsOneWidget);
        expect(outer.offset, greaterThan(0));
        await shot('paper');
        await tap('纸张样式');
        await tap('页面导航');
        inner.jumpTo(0);
        outer.jumpTo(0);
        await tester.pumpAndSettle();
        final selectedBeforeMenu = editor.page.id;
        await tester.longPress(
          find.byKey(const ValueKey('page-thumbnail-one')),
        );
        await tester.pumpAndSettle();
        expect(editor.page.id, selectedBeforeMenu);
        expect(find.text('复制第 1 页'), findsOneWidget);
        expect(find.text('添加书签'), findsNothing);
        expect(find.text('纸张与尺寸'), findsNothing);
        await shot('page-actions');
        await tester.tap(find.text('新增页面').last);
        await tester.pumpAndSettle();
        expect(editor.page.background.kind, BackgroundKind.dots);
        expect(editor.pageIndex, 1);
        expect(editor.notebook.pages[0].id, 'one');
        expect(editor.notebook.pages[2].id, 'two');
        expect(panel, findsOneWidget);
        expect(secondary, findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await repo.close();
      });
    }
  }

  testWidgets('settings default paper stays open and creates new notes', (
    tester,
  ) async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    await tester.pumpWidget(
      MaterialApp(home: SettingsScreen(repository: repo)),
    );
    await tester.pumpAndSettle();
    final label = find.byTooltip('默认纸张');
    await tester.scrollUntilVisible(
      label,
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(label);
    await tester.pumpAndSettle();
    final menu = find.byKey(const ValueKey('paper-kind-menu'));
    await tester.ensureVisible(menu);
    await tester.tap(menu);
    await tester.pumpAndSettle();
    await tester.tap(find.text('网格').last);
    await tester.pumpAndSettle();
    expect(find.byType(PaperStyleControls), findsOneWidget);
    final created = await repo.createNotebook('默认网格');
    expect(created.pages.first.background.kind, BackgroundKind.grid);
    expect(created.newPageStyle!.kind, BackgroundKind.grid);
    await tester.pumpWidget(const SizedBox());
    await repo.close();
  });
}
