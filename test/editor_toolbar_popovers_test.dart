import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';
import 'package:lightweight_notes/ui/note_dialog.dart';
import 'package:lightweight_notes/ui/export_preview.dart';
import 'package:lightweight_notes/ui/toolbar_popover.dart';

import 'support/font_fixtures.dart';

void main() {
  for (final dark in [false, true]) {
    for (final width in [390.0, 1180.0]) {
      testWidgets('toolbar parameters use connected popovers $width $dark', (
        tester,
      ) async {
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
        final media = MediaService(repo);
        final picture = await media.importImage(
          Uint8List.fromList(img.encodePng(img.Image(width: 80, height: 60))),
          'test.png',
        );
        final note = await repo.createNotebook('工具栏参数');
        await repo.saveNotebook(
          note.copyWith(
            pages: [
              NotePage(
                id: 'page',
                objects: [
                  picture.copyWith(
                    position: const Offset(120, 160),
                    width: 160,
                    height: 120,
                  ),
                ],
              ),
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
        await tester.tap(find.text('工具栏参数'));
        await tester.pumpAndSettle();
        final editor = tester
            .widget<NoteCanvas>(find.byType(NoteCanvas))
            .editor;
        Future<void> shot(String stage) => tester.runAsync(() async {
          final frame =
              await (capture.currentContext!.findRenderObject()
                      as RenderRepaintBoundary)
                  .toImage();
          final bytes = (await frame.toByteData(
            format: ui.ImageByteFormat.png,
          ))!.buffer.asUint8List();
          final file = File(
            'artifacts/reports/verification/page-workspace-20261117/popover-final-$width-$dark-$stage.jpg',
          );
          await file.parent.create(recursive: true);
          await file.writeAsBytes(
            img.encodeJpg(img.decodePng(bytes)!, quality: 86),
          );
          frame.dispose();
        });
        Future<void> popover(String stage) async {
          expect(find.byType(InheritedToolbarPopover), findsOneWidget);
          expect(find.byType(Dialog), findsNothing);
          final route = ModalRoute.of(
            tester.element(find.byType(InheritedToolbarPopover)),
          );
          expect(route!.barrierColor, isNull);
          await shot(stage);
          expect(tester.takeException(), isNull);
        }

        Future<void> frames(String stage, {required bool entering}) async {
          await tester.pump();
          final count = entering ? 13 : 9;
          for (var i = 0; i < count; i++) {
            await tester.pump(const Duration(milliseconds: 16));
            final content = find.byType(NoteDialog);
            if (content.evaluate().isNotEmpty) {
              final rect = tester.getRect(content.last);
              expect(rect.left, greaterThanOrEqualTo(11.99));
              expect(rect.right, lessThanOrEqualTo(width - 11.99));
              expect(rect.top, greaterThanOrEqualTo(55.99));
              expect(rect.bottom, lessThanOrEqualTo(954.01));
            }
            if (i == 3 || i == 6) await shot('$stage-frame-${(i + 1) * 16}');
            expect(tester.takeException(), isNull);
          }
        }

        editor.selectIds([picture.id]);
        await tester.pumpAndSettle();
        final properties = find.byTooltip('对象属性');
        await tester.ensureVisible(properties);
        await tester.tap(properties);
        await frames('object-enter', entering: true);
        await tester.pumpAndSettle();
        await popover('object');
        final border = find.byKey(const ValueKey('image-border-enabled'));
        await tester.ensureVisible(border);
        await tester.tap(border);
        await tester.pumpAndSettle();
        expect(editor.page.objects.single.imageBorder, isTrue);
        await shot('object-border');
        expect(find.text('应用'), findsNothing);
        final close = find.byTooltip('关闭对象属性');
        await tester.ensureVisible(close);
        await tester.tap(close);
        await frames('object-exit', entering: false);
        await tester.pumpAndSettle();
        expect(editor.page.objects.single.imageBorder, isTrue);
        editor.undo();
        expect(editor.page.objects.single.imageBorder, isFalse);
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.byTooltip('再次裁剪图片'));
        await tester.tap(find.byTooltip('再次裁剪图片'));
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 150)),
        );
        await tester.pumpAndSettle();
        await popover('crop');
        await tester.ensureVisible(find.text('取消'));
        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();
        editor.clearSelection();
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.byTooltip('更多工具'));
        await tester.tap(find.byTooltip('更多工具'));
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byTooltip('笔记与页面'),
            matching: find.byIcon(LucideIcons.squareMenu),
          ),
          findsOneWidget,
        );
        await tester.ensureVisible(find.byTooltip('插入文字'));
        await tester.tap(find.byTooltip('插入文字'));
        await tester.pumpAndSettle();
        await popover('text');
        final field = find.byKey(const ValueKey('text-content'));
        final panel = find.byKey(const ValueKey('toolbar-property-bar'));
        await tester.enterText(field, '中文选择测试');
        final controller = tester.widget<TextField>(field).controller!;
        const range = TextSelection(baseOffset: 0, extentOffset: 4);
        controller.selection = range;
        final initialHeight = tester.getSize(panel).height;
        tester.view.viewInsets = const FakeViewPadding(bottom: 390);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        final movingHeight = tester.getSize(panel).height;
        await tester.pumpAndSettle();
        final endHeight = tester.getSize(panel).height;
        expect(tester.getBottomRight(panel).dy, lessThanOrEqualTo(610));
        if (initialHeight > endHeight + 1) {
          expect(movingHeight, greaterThan(endHeight));
          expect(movingHeight, lessThanOrEqualTo(initialHeight));
        }
        expect(controller.selection, range);
        expect(tester.testTextInput.isVisible, isTrue);
        await shot('text-keyboard');
        await tester.ensureVisible(find.byTooltip('粗体'));
        await tester.tap(find.byTooltip('粗体'));
        await tester.pumpAndSettle();
        expect(controller.selection, range);
        expect(tester.testTextInput.isVisible, isTrue);
        tester.view.resetViewInsets();
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('插入文字'));
        await tester.pumpAndSettle();
        expect(field, findsNothing);
        await tester.tap(find.byTooltip('插入文字'));
        await tester.pumpAndSettle();
        expect(tester.widget<TextField>(field).controller!.text, '中文选择测试');
        expect(tester.widget<TextField>(field).controller!.selection, range);
        await tester.ensureVisible(find.text('取消'));
        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.byTooltip('文件'));
        await tester.tap(find.byTooltip('文件'));
        await tester.pumpAndSettle();
        await popover('files');
        await tester.tap(find.text('导出 PDF / 图片'));
        // Preview rendering and image decoding complete in the real I/O zone.
        // Do not settle the indeterminate spinner in the fake async zone.
        await tester.pump();
        final preview = find.byType(ExportPreview);
        for (var attempt = 0; attempt < 150; attempt++) {
          await tester.pump(const Duration(milliseconds: 20));
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          final loading = find.descendant(
            of: preview,
            matching: find.byType(CircularProgressIndicator),
          );
          if (preview.evaluate().isNotEmpty && loading.evaluate().isEmpty) {
            break;
          }
        }
        expect(preview, findsOneWidget);
        expect(
          find.descendant(of: preview, matching: find.byType(Image)),
          findsOneWidget,
        );
        expect(find.byTooltip('重试预览'), findsNothing);
        await tester.pumpAndSettle();
        await popover('export');
        expect(find.text('分享'), findsOneWidget);
        expect(find.text('保存文件'), findsOneWidget);
        expect(find.text('导出后分享'), findsNothing);
        await tester.ensureVisible(find.text('取消'));
        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();
        expect(find.byType(InheritedToolbarPopover), findsNothing);
        await tester.ensureVisible(find.byTooltip('调笔'));
        await tester.tap(find.byTooltip('调笔'));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.byTooltip('常用笔刷'));
        await tester.tap(find.byTooltip('常用笔刷'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('管理常用笔刷'));
        await tester.pumpAndSettle();
        await popover('presets');
        await tester.tapAt(Offset(width - 15, 980));
        await tester.pumpAndSettle();
        expect(find.byType(InheritedToolbarPopover), findsNothing);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        media.dispose();
        await repo.close();
      });
    }
  }
}
