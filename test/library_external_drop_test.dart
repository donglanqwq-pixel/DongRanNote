import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;
import 'package:lightweight_notes/data/note_search.dart';
import 'package:lightweight_notes/ui/note_painter.dart';
import 'package:val_latex_flutter/val_latex_flutter.dart' as tex;
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/ui/editor_screen.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdf/widgets.dart' as pdf;
import 'package:pdfrx/pdfrx.dart';

import 'support/font_fixtures.dart';
import 'support/drop_channel.dart';
import 'support/editor_navigation.dart';
import 'support/host_pdfium.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await tex.MathPainter.preloadFont(tex.MathFont.latinModern);
    for (final font in {
      'sans-serif': 'NotoSansSC',
      'monospace': 'NotoSansMono',
    }.entries) {
      await (FontLoader(
            font.key,
          )..addFont(loadFontFixture('assets/fonts/${font.value}-Regular.ttf')))
          .load();
    }
  });
  testWidgets('mixed library drop imports in place and single PDF opens', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final channel = DropTestChannel(tester.binding);
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    final folder = await repo.createFolder('资料');
    final png = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
    );
    final archive = const SafeArchiveCodec().encode(
      LibrarySnapshot(
        notebooks: [
          Notebook(
            id: 'portable',
            title: '可编辑资料',
            pages: [NotePage(id: 'page')],
          ),
        ],
        folders: [],
        settings: {},
        assets: {},
        assetBytes: {},
      ),
      backup: false,
    );
    final document = pdf.Document();
    document.addPage(pdf.Page(build: (_) => pdf.SizedBox()));
    final pdfBytes = await document.save();
    final media = MediaService(repo);
    await tester.runAsync(() async {
      final cache = await Directory('build/test_pdf_cache')
          .create(recursive: true);
      Pdfrx.cacheDirectoryPath = cache.absolute.path;
      useHostPdfium();
      await media.initializePdf();
    });
    media.dispose();
    await tester.pumpWidget(NotesApp(repository: repo));
    await tester.pumpAndSettle();
    expect(channel.documents, true);
    final libraryReceiver = channel.receiver;
    await tester.tap(find.byKey(ValueKey('folder-card-${folder.id}')));
    await tester.pumpAndSettle();
    var position = {'x': 480.0, 'y': 260.0};

    Future<void> drop(List<Map<String, Object>> items) async {
      expect(await channel.call('dropBegin', position), true);
      Object? result;
      final complete = channel
          .call('dropBatch', [
            for (final item in items) {...position, ...item},
          ])
          .then((value) => result = value);
      for (var i = 0; i < 800 && result == null; i++) {
        await tester.pump(const Duration(milliseconds: 20));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
      }
      expect(result, true);
      await complete;
      await tester.pumpAndSettle();
    }

    await drop([
      {'document': true, 'name': '可编辑资料.dlnote', 'bytes': archive},
      {
        'document': true,
        'name': '资料.MD',
        'bytes': utf8.encode('# 标题\n\n一段文字。'),
      },
      {'name': '原图.png', 'bytes': png},
      {'text': '冬日里的笔记'},
    ]);
    expect(find.byType(EditorScreen), findsNothing);
    expect(find.textContaining('已导入 4 本笔记。'), findsOneWidget);
    expect(
      repo.notebooks.map((note) => note.title),
      containsAll(['可编辑资料', '原图', '拖入文字']),
    );
    expect(repo.notebooks.every((note) => note.folderId == folder.id), true);
    final paper = repo.notebooks
        .singleWhere((note) => note.title == '资料')
        .pages
        .single;
    expect(paper.background.kind, BackgroundKind.markdown);
    expect(paper.objects, isEmpty);
    expect(
      repo.notebooks.singleWhere((n) => n.title == '资料').chapters.single.title,
      '标题',
    );
    final image = repo.notebooks.singleWhere((note) => note.title == '原图');
    final background = image.pages.first.background;
    expect(background.kind, BackgroundKind.image);
    expect(await repo.readAsset(background.assetId!), orderedEquals(png));
    expect(
      repo.notebooks
          .singleWhere((note) => note.title == '拖入文字')
          .pages
          .first
          .objects
          .single
          .text,
      '冬日里的笔记',
    );

    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    await drop([
      {'text': 'partial one'},
      {'text': 'partial two'},
      {
        'name': 'fake.png',
        'bytes': Uint8List.fromList([1, 2, 3]),
      },
    ]);
    expect(find.byType(EditorScreen), findsNothing);
    expect(find.textContaining('已导入 2 本笔记。'), findsOneWidget);
    expect(find.textContaining('部分内容未导入'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    await drop([
      {'document': true, 'name': '讲义.pdf', 'bytes': pdfBytes},
      {
        'name': 'fake.png',
        'bytes': Uint8List.fromList([1, 2, 3]),
      },
    ]);
    expect(
      repo.catalogEntries.map((entry) => entry.title),
      contains('讲义'),
      reason: find
          .byType(Text)
          .evaluate()
          .map((e) => (e.widget as Text).data)
          .whereType<String>()
          .where((s) => s.contains('失败'))
          .join(),
    );
    for (
      var i = 0;
      i < 150 && find.byType(EditorScreen).evaluate().isEmpty;
      i++
    ) {
      await tester.pump(const Duration(milliseconds: 20));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
    }
    await tester.pumpAndSettle();
    expect(find.byType(EditorScreen), findsOneWidget);
    final opened = tester
        .widget<EditorScreen>(find.byType(EditorScreen))
        .notebook;
    expect(opened.title, '讲义');
    expect(find.textContaining('部分内容未导入'), findsOneWidget);
    expect(find.textContaining('仅支持 PNG'), findsOneWidget);
    expect(opened.pages.first.background.kind, BackgroundKind.pdf);
    expect(channel.documents, false);
    expect(channel.pdf, true);
    expect(
      await channel.call('dropBegin', position, from: libraryReceiver),
      false,
    );
    final surface = find.byType(NoteCanvas);
    final canvas = tester.state<NoteCanvasState>(surface);
    final inside =
        tester.getTopLeft(surface) +
        canvas.pageToScreen(const Offset(180, 180));
    position = {'x': inside.dx, 'y': inside.dy};
    final editor = tester.widget<NoteCanvas>(surface).editor;
    final initial = editor.notebook.pages.map((page) => page.id).toList();
    await drop([
      {'document': true, 'name': '补充.pdf', 'bytes': pdfBytes},
      {'text': '批注放在原页'},
    ]);
    expect(editor.notebook.pages[0].id, initial[0]);
    expect(editor.notebook.pages[1].background.kind, BackgroundKind.pdf);
    expect(editor.notebook.pages[0].objects.single.text, '批注放在原页');
    editor.undo();
    expect(editor.notebook.pages.map((page) => page.id), initial);
    expect(editor.notebook.pages[0].objects, isEmpty);
    final originalChapters = editor.notebook.chapters;
    final markdown = utf8.encode('''# 实验记录 · 落体运动
## 测试条件

**实验目的**：比较不同高度的落地时间，计算平均速度。

- 高度：1.25 m
- 记录：三次测量，取平均值

> 计时前先校准传感器，保持释放位置一致。

错。${r'$f(x)=\sin x,g(x)=\sin(\sqrt2 x)$'} 的周期不成有理比，和无正周期。

${r'$a_n=(-1)^n$。对。$|a_nb_n|\le M|a_n|\to0$。[[题目#01-1-03|返回题目]]'}

${r'$$\lim_{n\to\infty}\frac{1}{n}\sum_{i=1}^n i^2$$'}

| 次数 | 时间 (s) | 备注 |
| --- | --- | --- |
| 1 | 0.51 | 正常 |
| 2 | 0.50 | 正常 |
|   | 0.52 | 复测 |

~~~python
average = sum(times) / len(times)
~~~

${List.filled(56, r'观察与分析：记录偏差来源。$a_n=(-1)^n$').join('\n\n')}
### 记录小结
最后一次复测。
''');
    await drop([
      {'document': true, 'name': '实验.markdown', 'bytes': markdown},
    ]);
    final pages = editor.notebook.pages
        .skip(1)
        .take(editor.notebook.pages.length - initial.length)
        .toList();
    expect(pages.length, greaterThan(1));
    expect(
      pages.every(
        (p) =>
            p.background.kind == BackgroundKind.markdown && p.objects.isEmpty,
      ),
      isTrue,
    );
    final asset = pages.first.background.assetId!;
    expect(pages.last.background.assetId, asset);
    expect(pages.last.background.sourcePage, pages.length - 1);
    final raw = await tester.runAsync(() => repo.readAsset(asset));
    expect(raw, orderedEquals(markdown));
    expect(repo.assets[asset]!.mimeType, 'text/markdown');
    final restored = NotePage.fromJson(pages.first.toJson());
    expect(
      restored.background.markdownRange,
      pages.first.background.markdownRange,
    );
    await tester.runAsync(() async {
      final render = MediaService(repo);
      try {
        await render.preparePage(restored);
        final frame = render.markdown.cached(restored)!;
        final recorder = ui.PictureRecorder();
        final canvas = ui.Canvas(recorder)..scale(1.5);
        NotePainter(page: restored, media: render).paintBackground(canvas);
        final picture = recorder.endRecording();
        final bg = await picture.toImage(893, 1263);
        final data = await bg.toByteData(format: ui.ImageByteFormat.png);
        final pixels = img.decodePng(data!.buffer.asUint8List())!;
        bg.dispose();
        picture.dispose();
        await Directory('artifacts/reports/verification')
            .create(recursive: true);
        await File('artifacts/reports/verification/markdown-native.jpg')
            .writeAsBytes(img.encodeJpg(pixels, quality: 92));
        final text = frame.search;
        final start = text.text.indexOf('计算平均速度');
        expect(start, greaterThanOrEqualTo(0), reason: text.text);
        expect(text.characterBounds[start].isEmpty, isFalse);
        expect(text.text, contains('sum(times)'));
        expect(text.text, contains('返回题目'));
        expect(text.text, isNot(contains('[[')));
        expect(text.characterBounds.length, text.text.length);
        final cache = render.markdown.formulas;
        expect(cache.recordings, 4, reason: text.text);
        final matches = await NoteSearch(repo, render)
            .notebook(editor.notebook, '最后一次复测', shouldContinue: () => true)
            .expand((u) => u.hits)
            .toList();
        expect(matches.single.pageId, pages.last.id);
        expect(matches.single.polygons, isNotEmpty);
        await render.loadMarkdown(pages.last);
        expect(cache.layouts, 4);
        expect(cache.recordings, 4);
        expect(await render.loadMarkdown(pages.first), same(frame));
      } finally {
        render.dispose();
      }
    });
    final chapter = editor.notebook.chapters.single;
    expect(chapter.title, '实验记录 · 落体运动');
    expect(chapter.children.single.title, '测试条件');
    expect(chapter.children.single.children.single.title, '记录小结');
    expect(chapter.children.single.children.single.pageId, pages.last.id);
    editor.undo();
    expect(editor.notebook.chapters, originalChapters);
    expect(editor.notebook.pages.map((page) => page.id), initial);
    await tapReturnToLibrary(tester);
    await tester.pumpAndSettle();
    expect(channel.documents, true);
    expect(channel.receiver, libraryReceiver);
    expect(find.byType(EditorScreen), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    await repo.close();
  });
}
