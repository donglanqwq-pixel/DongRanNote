import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';
import 'package:lightweight_notes/ui/toolbar_popover.dart';

import 'support/font_fixtures.dart';
import 'support/export_preview.dart';

Future<LibraryRepository> _host(
  WidgetTester tester, {
  bool narrow = false,
  GlobalKey? capture,
  bool openFiles = true,
}) async {
  tester.view.physicalSize = Size(narrow ? 390 : 1180, 1000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  if (narrow) {
    tester.platformDispatcher.textScaleFactorTestValue = 1.6;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  }
  await tester.runAsync(() async {
    for (final font in {
      'NotoSansSC': 'assets/fonts/NotoSansSC-Regular.ttf',
      'packages/lucide_icons_flutter/Lucide':
          'packages/lucide_icons_flutter/assets/lucide.ttf',
    }.entries) {
      await (FontLoader(font.key)..addFont(loadFontFixture(font.value))).load();
    }
  });
  final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
  if (narrow) {
    await repo.saveSettings({'toolbarDock': 'left', 'theme': 'light'});
  }
  await repo.createNotebook('Review fixes');
  final app = NotesApp(repository: repo);
  await tester.pumpWidget(
    capture == null ? app : RepaintBoundary(key: capture, child: app),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.text('Review fixes'));
  await tester.pumpAndSettle();
  await tester.ensureVisible(find.byTooltip('更多工具'));
  await tester.tap(find.byTooltip('更多工具'));
  await tester.pumpAndSettle();
  if (openFiles) {
    await tester.ensureVisible(find.byTooltip('文件'));
    await tester.tap(find.byTooltip('文件'));
    await tester.pumpAndSettle();
  }
  return repo;
}

Future<void> _finish(WidgetTester tester, LibraryRepository repo) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pumpAndSettle();
  await repo.close();
}

void main() {
  for (final image in [false, true]) {
    for (final shortcut in [false, true]) {
      testWidgets(
        'paste keeps secondary tools and dismisses shape menu image=$image shortcut=$shortcut',
        (tester) async {
          final bytes = Uint8List.fromList(
            img.encodeJpg(img.Image(width: 60, height: 40)),
          );
          const channel = MethodChannel('lightweight_notes/files');
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            channel,
            (call) async => switch (call.method) {
              'getPendingFiles' => [],
              'clipboardContent' =>
                image
                    ? {
                        'image': {'name': 'paste.jpg', 'data': bytes},
                      }
                    : {'text': '粘贴状态检查'},
              _ => null,
            },
          );
          addTearDown(
            () => tester.binding.defaultBinaryMessenger
                .setMockMethodCallHandler(channel, null),
          );
          final capture = GlobalKey();
          final repo = await _host(tester, openFiles: false, capture: capture);
          await tester.tap(find.byTooltip('插入几何图形'));
          await tester.pumpAndSettle();
          expect(find.byType(ToolbarPopoverScope), findsOneWidget);
          final editor = tester
              .widget<NoteCanvas>(find.byType(NoteCanvas))
              .editor;
          final before = editor.page.objects.length;
          if (shortcut) {
            await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
            await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
            await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
          } else {
            await tester.tap(find.byTooltip('粘贴'));
          }
          for (var frame = 0; frame < 30; frame++) {
            await tester.pump(const Duration(milliseconds: 16));
            expect(
              find.byKey(const ValueKey('toolbar-secondary-actions')),
              findsOneWidget,
            );
            expect(find.byTooltip('粘贴'), findsOneWidget);
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 2)),
            );
          }
          await tester.pumpAndSettle();
          expect(editor.page.objects.length, before + 1);
          expect(
            editor.selectedObjects.single.type,
            image ? ObjectType.image : ObjectType.text,
          );
          expect(find.byType(ToolbarPopoverScope), findsNothing);
          expect(find.text('三角形'), findsNothing);
          expect(find.byTooltip('插入几何图形').hitTestable(), findsOneWidget);
          await tester.runAsync(() async {
            final frame =
                await (capture.currentContext!.findRenderObject()
                        as RenderRepaintBoundary)
                    .toImage();
            try {
              final data = (await frame.toByteData(
                format: ui.ImageByteFormat.rawRgba,
              ))!;
              final raster = img.Image.fromBytes(
                width: frame.width,
                height: frame.height,
                bytes: data.buffer,
                numChannels: 4,
              );
              final outputFile = File(
                'artifacts/reports/verification/paste-menu-state-20261125/${image ? 'image' : 'text'}-${shortcut ? 'keyboard' : 'button'}.jpg',
              );
              await outputFile.parent.create(recursive: true);
              await outputFile.writeAsBytes(img.encodeJpg(raster, quality: 86));
            } finally {
              frame.dispose();
            }
          });
          editor.undo();
          await tester.pumpAndSettle();
          expect(editor.page.objects.length, before);
          expect(tester.takeException(), isNull);
          await _finish(tester, repo);
        },
      );
    }
  }
  testWidgets('first-row property switch retains live second-row entry', (
    tester,
  ) async {
    final repo = await _host(tester);
    final gesture = await tester.startGesture(
      tester.getCenter(find.byTooltip('书写笔')),
    );
    await tester.pump(const Duration(milliseconds: 250));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('inline-pen-properties')), findsOneWidget);
    expect(find.byTooltip('文件').hitTestable(), findsOneWidget);
    await tester.tap(find.byTooltip('文件'));
    await tester.pumpAndSettle();
    expect(find.text('导入 PDF'), findsOneWidget);
    expect(find.byType(ToolbarPopoverScope), findsOneWidget);
    expect(tester.takeException(), isNull);
    await _finish(tester, repo);
  });
  testWidgets('Escape closes focused inline menu before second row', (
    tester,
  ) async {
    final repo = await _host(tester);
    final editor = tester.widget<NoteCanvas>(find.byType(NoteCanvas)).editor;
    editor.addObject(NoteObject(id: 'review', type: ObjectType.shape));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('撤销'));
    await tester.pumpAndSettle();
    expect(find.byType(ToolbarPopoverScope), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(find.byTooltip('文件').hitTestable(), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.byType(ToolbarPopoverScope), findsNothing);
    expect(find.byTooltip('文件').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
    await _finish(tester, repo);
  });
  testWidgets('narrow export formats wrap whole labels with full hit targets', (
    tester,
  ) async {
    final capture = GlobalKey();
    final repo = await _host(tester, narrow: true, capture: capture);
    await tester.tap(find.text('导出 PDF / 图片'));
    await settleExportPreview(tester);
    for (final format in ['png', 'jpg', 'pdf']) {
      final chip = find.byKey(ValueKey('export-format-$format'));
      await tester.ensureVisible(chip);
      await tester.tap(chip);
      await settleExportPreview(tester);
      expect(tester.widget<ChoiceChip>(chip).selected, isTrue);
      for (final label in ['PDF', 'PNG', 'JPG']) {
        final paragraph = tester.renderObject<RenderParagraph>(
          find.text(label),
        );
        final boxes = paragraph.getBoxesForSelection(
          TextSelection(baseOffset: 0, extentOffset: label.length),
        );
        expect(boxes, hasLength(1), reason: '$label stays on one line');
        expect(
          boxes.single.right - boxes.single.left,
          lessThanOrEqualTo(paragraph.size.width + .1),
        );
        final size = tester.getSize(
          find.byKey(ValueKey('export-format-${label.toLowerCase()}')),
        );
        expect(size.width, greaterThanOrEqualTo(44));
        expect(size.height, greaterThanOrEqualTo(44));
      }
    }
    await tester.ensureVisible(find.text('导出笔记'));
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      final frame =
          await (capture.currentContext!.findRenderObject()
                  as RenderRepaintBoundary)
              .toImage();
      final bytes = (await frame.toByteData(format: ui.ImageByteFormat.png))!
          .buffer
          .asUint8List();
      final outputFile = File(
        'artifacts/reports/verification/second-row-inline-20261117/390.0-false-export-review-fixed.jpg',
      );
      await outputFile.parent.create(recursive: true);
      await outputFile.writeAsBytes(
        img.encodeJpg(img.decodePng(bytes)!, quality: 86),
      );
      frame.dispose();
    });
    expect(tester.takeException(), isNull);
    await _finish(tester, repo);
  });
}
