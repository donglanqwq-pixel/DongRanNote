import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:pdf/pdf.dart' as pdf;
import 'package:pdfrx/pdfrx.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/markdown_formula.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/note_screenshot.dart';
import 'package:lightweight_notes/ui/editor_screen.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';

import 'support/font_fixtures.dart';

Future<void> _settle(WidgetTester tester) async {
  // Native PDF rasterisation and repository saves need real async turns;
  // pumpAndSettle alone advances only the widget test's fake clock.
  for (var i = 0; i < 24; i++) {
    await tester.pump(const Duration(milliseconds: 25));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
  }
  await tester.pump();
}

Future<void> _capture(
  WidgetTester tester,
  GlobalKey capture,
  String name,
) async {
  await tester.runAsync(() async {
    final frame =
        await (capture.currentContext!.findRenderObject()
                as RenderRepaintBoundary)
            .toImage();
    final data = (await frame.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    final image = img.Image.fromBytes(
      width: frame.width,
      height: frame.height,
      bytes: data.buffer,
      numChannels: 4,
    );
    final path = File('artifacts/reports/verification/markdown-flow/$name.jpg');
    await path.parent.create(recursive: true);
    await path.writeAsBytes(img.encodeJpg(image, quality: 88));
    frame.dispose();
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Uint8List pdfBytes;
  setUpAll(() async {
    final folder = Directory('build/test_pdf_cache');
    await folder.create(recursive: true);
    Pdfrx.cacheDirectoryPath = folder.absolute.path;
    Pdfrx.pdfiumModulePath = File('build/native_assets/windows/pdfium.dll')
        .absolute
        .path;
    await pdfrxFlutterInitialize();
    final doc = pdf.PdfDocument();
    for (var i = 0; i < 3; i++) {
      final canvas = pdf.PdfPage(
        doc,
        pageFormat: const pdf.PdfPageFormat(400, 560),
      ).getGraphics();
      canvas.setFillColor(pdf.PdfColors.white);
      canvas.drawRect(0, 0, 400, 560);
      canvas.fillPath();
    }
    pdfBytes = await doc.save();
    // The math engine caches a process-wide font-registration Future. Create
    // it outside individual widget tests' short-lived fake timer zones.
    final fonts = FormulaCache();
    await fonts.preload({('a_n=(-1)^n', false)});
    fonts.dispose();
    for (final family in ['NotoSansSC', 'sans-serif']) {
      await (FontLoader(family)
            ..addFont(loadFontFixture('assets/fonts/NotoSansSC-Regular.ttf')))
          .load();
    }
    await (FontLoader('packages/lucide_icons_flutter/Lucide')..addFont(
          loadFontFixture('packages/lucide_icons_flutter/assets/lucide.ttf'),
        ))
        .load();
  });
  for (final spec in [
    (width: 1024.0, height: 768.0, dark: true, text: 1.0),
    (width: 768.0, height: 1024.0, dark: false, text: 1.0),
    (width: 390.0, height: 900.0, dark: true, text: 1.6),
    (width: 390.0, height: 900.0, dark: false, text: 1.6),
  ]) {
    for (final markdown in [false, true]) {
      final kind = markdown ? 'markdown' : 'pdf';
      final label = markdown ? '文稿亮暗' : 'PDF 亮暗';
      final name =
          '$kind-${spec.width.toInt()}-${spec.dark ? 'dark' : 'light'}';
      testWidgets('scope menu $name', (tester) async {
        tester.view.physicalSize = Size(spec.width, spec.height);
        tester.view.devicePixelRatio = 1;
        tester.view.padding = const FakeViewPadding(top: 24, bottom: 20);
        tester.view.viewPadding = const FakeViewPadding(top: 24, bottom: 20);
        tester.platformDispatcher.textScaleFactorTestValue = spec.text;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final repo = await tester.runAsync(
          () => LibraryRepository.open(store: MemoryKeyValueStore()),
        );
        final note = await tester.runAsync(() async {
          final created = await repo!.createNotebook('$kind 亮暗验收');
          if (markdown) {
            final service = MediaService(repo);
            final exercises = List.generate(
              38,
              (i) =>
                  '## 练习 ${i + 1}\n\n'
                  r'数列 $a_n=(-1)^n$ 的两个子列。',
            ).join('\n\n');
            final source = '# 数列与极限\n\n从特殊到一般 · [[例题]]\n\n$exercises';
            final imported = await service.importDroppedPaper(
              utf8.encode(source),
              '数列.md',
            );
            service.dispose();
            return created.copyWith(
              pages: [
                ...imported.pages,
                NotePage(id: 'paper'),
              ],
              chapters: imported.chapters,
            );
          }
          final asset = await repo.putAsset(
            pdfBytes,
            filename: 'scope.pdf',
            mimeType: 'application/pdf',
          );
          return created.copyWith(
            pages: [
              for (var i = 0; i < 3; i++)
                NotePage(
                  id: 'pdf-$i',
                  width: 400,
                  height: 560,
                  background: PageBackground(
                    kind: BackgroundKind.pdf,
                    assetId: asset.id,
                    sourcePage: i,
                    pdfBrightnessInverted: i == 1,
                  ),
                ),
              NotePage(id: 'paper'),
            ],
          );
        });
        await tester.runAsync(() => repo!.saveNotebook(note!));
        final capture = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: capture,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildNoteTheme(Brightness.light),
              darkTheme: buildNoteTheme(Brightness.dark),
              themeMode: spec.dark ? ThemeMode.dark : ThemeMode.light,
              builder: (context, child) => NoteScreenshotHost(child: child!),
              home: EditorScreen(repository: repo!, notebook: note!),
            ),
          ),
        );
        await _settle(tester);
        final canvas = tester.widget<NoteCanvas>(find.byType(NoteCanvas));
        if (markdown) {
          expect(
            canvas.media.markdown.cached(canvas.editor.page),
            isNotNull,
            reason:
                'Imported text must be visible before opening page controls: ${canvas.media.errors}',
          );
        }
        await tester.ensureVisible(find.byTooltip('更多工具'));
        await tester.tap(find.byTooltip('更多工具'));
        await _settle(tester);
        await tester.ensureVisible(find.byTooltip('笔记与页面'));
        await tester.tap(find.byTooltip('笔记与页面'));
        await _settle(tester);
        await tester.ensureVisible(find.byTooltip(label));
        await tester.tap(find.byTooltip(label));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 90));
        if (markdown) await _capture(tester, capture, '$name-enter');
        await _settle(tester);
        for (final label in ['翻转本页', '翻转所有页']) {
          expect(find.text(label), findsOneWidget);
          final rect = tester.getRect(find.text(label));
          expect(rect.left, greaterThanOrEqualTo(0));
          expect(rect.right, lessThanOrEqualTo(spec.width));
        }
        expect(find.textContaining(' · 反转'), findsNothing);
        await _capture(tester, capture, '$name-open');
        final editor = tester
            .widget<NoteCanvas>(find.byType(NoteCanvas))
            .editor;
        final undo = editor.undoCount;
        await tester.tap(find.text('翻转所有页'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        if (markdown) await _capture(tester, capture, '$name-exit');
        await _settle(tester);
        final source = editor.notebook.pages.take(note.pages.length - 1);
        expect(source.length, greaterThan(1));
        expect(
          source.every(
            (p) => markdown
                ? p.background.theme == PaperTheme.dark
                : p.background.pdfBrightnessInverted,
          ),
          isTrue,
        );
        expect(
          editor.notebook.pages[note.pages.length - 1].background.kind,
          BackgroundKind.blank,
        );
        expect(editor.undoCount, undo + 1);
        expect(
          find.byKey(const ValueKey('editor-utility-panel')),
          findsOneWidget,
        );
        await tester.tap(find.byTooltip(label));
        await _settle(tester);
        await tester.tap(find.text('翻转本页'));
        await _settle(tester);
        expect(editor.undoCount, undo + 2);
        if (markdown) {
          expect(editor.page.background.theme, PaperTheme.light);
          expect(editor.notebook.pages[1].background.theme, PaperTheme.dark);
        } else {
          expect(editor.page.background.pdfBrightnessInverted, isFalse);
          expect(
            editor.notebook.pages[1].background.pdfBrightnessInverted,
            isTrue,
          );
        }
        editor.undo();
        editor.undo();
        await _settle(tester);
        expect(
          editor.notebook.pages[0].background.toJson(),
          note.pages[0].background.toJson(),
        );
        expect(
          editor.notebook.pages[1].background.toJson(),
          note.pages[1].background.toJson(),
        );
        if (markdown) {
          await tester.ensureVisible(find.byTooltip('纸张样式'));
          await tester.tap(find.byTooltip('纸张样式'));
          await _settle(tester);
          await tester.ensureVisible(find.byTooltip('应用到'));
          await tester.tap(find.byTooltip('应用到'));
          await _settle(tester);
          await tester.tap(find.text('整本笔记'));
          await _settle(tester);
          final preset = find.byKey(const ValueKey('paper-size-A5'));
          await tester.ensureVisible(preset);
          await tester.tap(preset);
          await _settle(tester);
          expect(find.text('替换页面底稿？'), findsNothing);
          expect(editor.page.size, const Size(420, 595));
          expect(canvas.viewport.scale, closeTo(spec.width / 420, .001));
          expect(
            editor.page.background.assetId,
            note.pages.first.background.assetId,
          );
          expect(
            editor.notebook.pages.length,
            greaterThan(note.pages.length + 2),
          );
          await _capture(tester, capture, '$name-size');
          final ink = find.byKey(const ValueKey('paper-color-12'));
          await tester.ensureVisible(ink);
          await tester.tap(ink);
          await _settle(tester);
          expect(editor.page.background.theme, PaperTheme.dark);
          expect(editor.page.background.kind, BackgroundKind.markdown);
          expect(editor.page.background.markdownRange, isNotNull);
          await tester.ensureVisible(find.byTooltip('笔记与页面'));
          await tester.tap(find.byTooltip('笔记与页面'));
          await _settle(tester);
          expect(
            canvas.media.markdown.cached(editor.page),
            isNotNull,
            reason: 'The resized page must render: ${canvas.media.errors}',
          );
          await _capture(tester, capture, '$name-page');
        }
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await _settle(tester);
        await tester.runAsync(repo.close);
      });
    }
  }
}
