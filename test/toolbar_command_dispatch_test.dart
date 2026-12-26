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
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';
import 'package:lightweight_notes/ui/note_color_controls.dart';
import 'package:lightweight_notes/ui/note_menu.dart';
import 'package:lightweight_notes/ui/toolbar_popover.dart';

import 'text_font_menu_visual_test.dart' show loadMenuFonts;
import 'support/export_preview.dart';

Future<void> shot(WidgetTester tester, GlobalKey key, String name) async {
  await tester.runAsync(() async {
    final image =
        await (key.currentContext!.findRenderObject()! as RenderRepaintBoundary)
            .toImage();
    try {
      final bytes = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      final raster = img.Image.fromBytes(
        width: image.width,
        height: image.height,
        bytes: bytes.buffer,
        numChannels: 4,
        order: img.ChannelOrder.rgba,
      );
      final outputFile = File(
        'artifacts/reports/verification/toolbar-command-dispatch-20261125/$name.jpg',
      );
      await outputFile.parent.create(recursive: true);
      await outputFile.writeAsBytes(img.encodeJpg(raster, quality: 88));
    } finally {
      image.dispose();
    }
  });
}

void main() {
  for (final height in [720.0, 900.0]) {
    testWidgets(
      'selected rectangle cannot intercept export panel title hit test height=$height',
      (tester) async {
        tester.view.physicalSize = Size(1280, height);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await loadMenuFonts(tester);
        final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
        await repo.createNotebook('导出标题层级');
        final capture = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: capture,
            child: NotesApp(repository: repo),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('导出标题层级'));
        await tester.pumpAndSettle();
        final editor = tester
            .widget<NoteCanvas>(find.byType(NoteCanvas))
            .editor;
        await tester.tap(find.byTooltip('更多工具'));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('插入几何图形'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('矩形'));
        await tester.pumpAndSettle();
        expect(editor.hasSelection, true);
        final selectedIds = editor.selection.toSet();
        await tester.tap(find.byTooltip('对象属性'));
        await tester.pumpAndSettle();
        expect(find.text('对象属性'), findsOneWidget);
        await shot(tester, capture, 'selection-object-properties-$height');
        // Keyboard activation can open the main host without an outside pointer
        // dismissing the existing selection host.
        final fileIcon = find
            .descendant(
              of: find.byWidgetPredicate(
                (widget) => widget is IconButton && widget.tooltip == '文件',
              ),
              matching: find.byType(Icon),
            )
            .first;
        Focus.of(tester.element(fileIcon)).requestFocus();
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(find.text('导入 PDF'), findsOneWidget);
        expect(find.text('对象属性'), findsOneWidget);
        expect(find.byType(ToolbarPopoverScope), findsNWidgets(2));
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(
          find.text('导入 PDF'),
          findsNothing,
          reason: 'Escape closes the visually upper main command first',
        );
        expect(find.text('对象属性'), findsOneWidget);
        expect(find.byType(ToolbarPopoverScope), findsOneWidget);
        await shot(
          tester,
          capture,
          'selection-properties-after-main-escape-$height',
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.text('对象属性'), findsNothing);
        expect(editor.selection.toSet(), selectedIds);
        await tester.tap(find.byTooltip('文件'));
        await tester.pumpAndSettle();
        await shot(
          tester,
          capture,
          'selected-rectangle-file-menu-layering-$height',
        );
        final exportRow = find.widgetWithText(TextButton, '导出 PDF / 图片');
        final exportRender = tester.renderObject<RenderBox>(exportRow);
        final exportHit = tester.hitTestOnBinding(tester.getCenter(exportRow));
        expect(
          exportHit.path.any((entry) => identical(entry.target, exportRender)),
          true,
          reason: 'the file command must remain a real pointer target above the selection strip',
        );
        await tester.tap(exportRow);
        await settleExportPreview(tester);
        expect(
          editor.hasSelection,
          true,
          reason: 'opening export must preserve the existing selection',
        );
        expect(editor.selection.toSet(), selectedIds);
        final title = find.text('导出笔记');
        expect(title, findsOneWidget);
        final selection = find.byKey(
          const ValueKey('selection-toolbar-surface'),
        );
        expect(
          selection,
          findsOneWidget,
          reason: 'the selection toolbar remains present',
        );
        final titleRender = tester.renderObject<RenderParagraph>(title);
        final glyphBox = titleRender
            .getBoxesForSelection(
              const TextSelection(baseOffset: 0, extentOffset: 4),
            )
            .first
            .toRect();
        final titlePoint = titleRender.localToGlobal(glyphBox.center);
        final hit = tester.hitTestOnBinding(titlePoint);
        final intercepted = hit.path
            .where((entry) => entry.target is RenderObject)
            .any((entry) {
              var object = entry.target as RenderObject?;
              final selectionRender = tester.renderObject<RenderObject>(
                selection,
              );
              while (object != null) {
                if (identical(object, selectionRender)) return true;
                object = object.parent;
              }
              return false;
            });
        debugPrint(
          'Export title hit at $titlePoint; title=${tester.getRect(title)}; selection=${tester.getRect(selection)}; intercepted=$intercepted',
        );
        await shot(
          tester,
          capture,
          'selected-rectangle-export-title-layering-$height',
        );
        expect(
          intercepted,
          false,
          reason: 'selection commands must not intercept the export title',
        );
        expect(
          hit.path.any((entry) => identical(entry.target, titleRender)),
          true,
          reason: 'the actual title glyph center remains the hit-test target',
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        await repo.close();
      },
    );
  }

  testWidgets(
    'real editor shapes dispatch before exit and ink palette applies live',
    (tester) async {
      tester.view.physicalSize = const Size(1180, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await loadMenuFonts(tester);
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      await repo.createNotebook('即时工具栏命令');
      final capture = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: capture,
          child: NotesApp(repository: repo),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('即时工具栏命令'));
      await tester.pumpAndSettle();
      final editor = tester.widget<NoteCanvas>(find.byType(NoteCanvas)).editor;
      await tester.tap(find.byTooltip('更多工具'));
      await tester.pumpAndSettle();
      Future<void> open() async {
        await tester.ensureVisible(find.byTooltip('插入几何图形'));
        await tester.tap(find.byTooltip('插入几何图形'));
        await tester.pumpAndSettle();
      }

      Future<void> exit(String name) async {
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        expect(
          find.text('直线'),
          findsOneWidget,
          reason: 'real toolbar host retains its 240ms exit',
        );
        await shot(tester, capture, name);
        await tester.pump(const Duration(milliseconds: 181));
        await tester.pump();
        expect(find.text('直线'), findsNothing);
      }

      await open();
      final count = editor.page.objects.length;
      final duplicate = tester
          .widget<TextButton>(find.widgetWithText(TextButton, '直线'))
          .onPressed!;
      await tester.tap(find.text('直线'));
      duplicate();
      await tester.idle();
      expect(
        editor.page.objects.length,
        count + 1,
        reason: 'business runs before the first reverse frame and only once',
      );
      await exit('editor-shape-click-exit-060ms');
      await open();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.idle();
      expect(editor.page.objects.length, count + 2);
      await exit('editor-shape-keyboard-exit-060ms');
      await open();
      final stale = tester
          .widget<TextButton>(find.widgetWithText(TextButton, '直线'))
          .onPressed!;
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      stale();
      await tester.idle();
      expect(
        editor.page.objects.length,
        count + 2,
        reason: 'cancel and stale callback do not dispatch',
      );
      await tester.tap(find.byTooltip('插入几何图形'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 1));
      await tester.tapAt(tester.getCenter(find.text('直线')));
      await tester.idle();
      expect(
        editor.page.objects.length,
        count + 2,
        reason: 'entry animation rejects pointer activation',
      );
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      editor.clearSelection();
      editor.addObject(
        NoteObject(
          id: 'dispatch-ink',
          type: ObjectType.ink,
          points: const [InkPoint(80, 120), InkPoint(200, 180)],
          color: 0xff29282d,
        ),
        select: true,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('笔画改色'));
      await tester.pumpAndSettle();
      const swatch = 13;
      final color = find.byKey(const ValueKey('stroke-color-$swatch'));
      await tester.tap(color);
      await tester.idle();
      expect(
        editor.page.objects
            .firstWhere((object) => object.id == 'dispatch-ink')
            .color,
        noteColorPalette[swatch],
        reason: 'the palette applies the chosen color before closing',
      );
      await tester.pumpAndSettle();
      expect(color, findsOneWidget);
      await tester.tap(find.byTooltip('关闭笔画改色'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(color, findsOneWidget);
      await shot(tester, capture, 'editor-ink-grid-exit-060ms');
      await tester.pumpAndSettle();
      expect(color, findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await repo.close();
    },
  );

  for (final connected in [false, true]) {
    testWidgets(
      'fallback connected=$connected dispatch pushes dialog without popping it',
      (tester) async {
        tester.view.physicalSize = const Size(800, 700);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await loadMenuFonts(tester);
        final capture = GlobalKey();
        var calls = 0;
        await tester.pumpWidget(
          RepaintBoundary(
            key: capture,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildNoteTheme(Brightness.dark),
              home: Scaffold(
                body: Builder(
                  builder: (context) {
                    void run(String value) {
                      calls++;
                      showDialog<void>(
                        context: context,
                        builder: (_) =>
                            const AlertDialog(title: Text('下一步对话框')),
                      );
                    }

                    const entries = [
                      PopupMenuItem(value: 'next', child: Text('打开下一步')),
                    ];
                    return Center(
                      child: connected
                          ? NoteMenuButton<String>(
                              connected: true,
                              tooltip: '命令来源',
                              itemBuilder: (_) => entries,
                              onSelected: run,
                            )
                          : TextButton(
                              child: const Text('命令来源'),
                              onPressed: () async {
                                final result =
                                    await showNoteCommandMenu<String>(
                                      context: context,
                                      anchor: const Rect.fromLTWH(
                                        370,
                                        320,
                                        44,
                                        44,
                                      ),
                                      entries: entries,
                                      label: '下一步命令',
                                    );
                                if (result != null) run(result);
                              },
                            ),
                    );
                  },
                ),
              ),
            ),
          ),
        );
        Future<void> open() async {
          await tester.tap(
            connected ? find.byTooltip('命令来源') : find.text('命令来源'),
          );
          await tester.pumpAndSettle();
        }

        await open();
        final button = tester.widget<TextButton>(
          find.widgetWithText(TextButton, '打开下一步'),
        );
        button.onPressed!();
        button.onPressed!();
        await tester.idle();
        expect(calls, 1);
        await tester.pump();
        expect(find.text('下一步对话框'), findsOneWidget);
        await tester.pump(const Duration(milliseconds: 60));
        expect(find.text('打开下一步', skipOffstage: false), findsOneWidget);
        await shot(tester, capture, 'fallback-$connected-dialog-exit-060ms');
        await tester.pump(const Duration(milliseconds: 61));
        await tester.pumpAndSettle();
        expect(find.text('打开下一步', skipOffstage: false), findsNothing);
        expect(find.text('下一步对话框'), findsOneWidget);
        Navigator.of(tester.element(find.text('下一步对话框'))).pop();
        await tester.pumpAndSettle();
        await open();
        final canceled = tester
            .widget<TextButton>(find.widgetWithText(TextButton, '打开下一步'))
            .onPressed!;
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        canceled();
        await tester.idle();
        expect(calls, 1);
        expect(find.text('下一步对话框'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
