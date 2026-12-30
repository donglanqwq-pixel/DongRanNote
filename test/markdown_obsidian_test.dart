import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/continuous_layout.dart';
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/core/interaction.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/viewport.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/markdown_paper.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/data/note_search.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';
import 'package:lightweight_notes/ui/note_painter.dart';

import 'support/font_fixtures.dart';

const _properties = '''---
title: 线性代数课堂笔记
course: 线性代数
week: 6
textbook: 高等代数教材
archived: false
date: 2026-12-28
tags:
  - 矩阵运算
  - 课堂复习
---
''';

const _mathCallout = r'''> [!success] 消元成功
> 中文提示与行内公式 $Ax=b$ 一起保留。
>
> $$
> \begin{aligned}
> x+y&=3\\
> 2x-y&=0
> \end{aligned}
> $$
>
> $$
> A=\begin{pmatrix}1&1\\2&-1\end{pmatrix}
> $$
>
> 最后一行：矩阵结论可继续搜索。
''';

String _compact(String text) => text.replaceAll(RegExp(r'\s+'), '');

String _crossPageSource() =>
    '$_properties\n# 连续分页\n\n'
    '${List.generate(18, (i) => '正文P${i.toString().padLeft(3, '0')}。').join('  \n')}\n\n'
    '> [!success] 连续引用\n> '
    '${List.generate(24, (i) => '引用Q${i.toString().padLeft(3, '0')}：保持完整中文行。').join('  \n> ')}'
    '\n\n末尾唯一。';

bool get _captureEnabled =>
    Platform.environment['MARKDOWN_OBSIDIAN_RENDER_DIR']?.isNotEmpty ?? false;

Future<void> _writePng(ui.Image image, String name) async {
  try {
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    final file = File('build/markdown-obsidian/$name.png');
    await file.parent.create(recursive: true);
    await file.writeAsBytes(png!.buffer.asUint8List());
  } finally {
    image.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late LibraryRepository repo;
  late MediaService media;

  setUpAll(() async {
    await (FontLoader('packages/lucide_icons_flutter/Lucide')..addFont(
          File('third_party/lucide_icons_flutter/assets/lucide.ttf')
              .readAsBytes()
              .then(ByteData.sublistView),
        ))
        .load();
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
  setUp(() async {
    repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    media = MediaService(repo);
  });
  tearDown(() async {
    media.dispose();
    await repo.close();
  });

  Future<Notebook> importNote(String source) async {
    final imported = await media.importDroppedPaper(
      utf8.encode(source),
      '课堂导出.md',
    );
    return Notebook(
      id: newId('obsidian'),
      title: '课堂导出',
      pages: imported.pages,
      chapters: imported.chapters,
    );
  }

  Future<List<MarkdownFrame>> frames(Notebook book) async => [
    for (final page in book.pages) await media.loadMarkdown(page),
  ];

  Future<String> text(Notebook book) async =>
      (await frames(book)).map((frame) => frame.search.text).join();

  // Real production painter, with adjacent paper edges in a single image.
  // A nonempty MARKDOWN_OBSIDIAN_RENDER_DIR enables build/markdown-obsidian/.
  Future<void> capture(Notebook book, String name) async {
    if (!_captureEnabled) return;
    await frames(book);
    final layout = ContinuousPageLayout(book.pages);
    for (final dark in [false, true]) {
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder)..scale(1.5);
      for (var index = 0; index < book.pages.length; index++) {
        final original = book.pages[index];
        final page = original.copyWith(
          background: original.background.copyWith(
            theme: dark ? PaperTheme.dark : PaperTheme.original,
          ),
        );
        canvas.save();
        final offset = layout.offsetOf(index);
        canvas.translate(offset.dx, offset.dy);
        NotePainter(page: page, media: media).paintBackground(canvas);
        canvas.restore();
      }
      final picture = recorder.endRecording();
      final image = await picture.toImage(
        (layout.size.width * 1.5).ceil(),
        (layout.size.height * 1.5).ceil(),
      );
      await _writePng(image, '$name-${dark ? 'dark' : 'light'}');
      picture.dispose();
    }
  }

  test(
    'default callout label leaves code and ordinary quotes unchanged',
    () async {
      final book = await importNote(r'''> [!success]
> 默认提示内容。

> [!warning]
> 请检查。

> [!tip]
> 提示正文。

> 普通引用原文。

> [!success]- **折叠自定义标题**
> 折叠标记不丢正文。

> [!tip]+ 展开自定义标题
> 展开标记保留正文。

`[!success]` 与 `$$x$$` 保留为代码。

```text
> [!success]
> $$x$$
```
''');
      final content = await text(book);
      for (final label in ['Success', 'Warning', 'Tip']) {
        expect(content, contains(label));
      }
      expect(content, isNot(contains('成功')));
      expect(content, contains('默认提示内容。'));
      expect(content, contains('普通引用原文。'));
      for (final value in ['折叠自定义标题', '折叠标记不丢正文。', '展开自定义标题', '展开标记保留正文。']) {
        expect(RegExp(RegExp.escape(value)).allMatches(content), hasLength(1));
      }
      expect(content, isNot(contains('[!success]-')));
      expect(content, isNot(contains('[!tip]+')));
      expect(content, isNot(contains('**')));
      expect(
        RegExp(RegExp.escape('[!success]')).allMatches(content),
        hasLength(2),
      );
      expect(RegExp(RegExp.escape(r'$$x$$')).allMatches(content), hasLength(2));
      expect(media.markdown.formulas.recordings, 0);
      await capture(book, 'callout-code');
    },
  );

  test(
    'invalid YAML and a leading horizontal rule retain their source text',
    () async {
      for (final sample in [
        (
          source: '---\ntitle: [未闭合列表\n---\n\n无效属性之后的正文。',
          values: ['title: [未闭合列表', '无效属性之后的正文。'],
        ),
        (
          source: '---\n\n开头普通正文。\n\n---\n\n分隔线之后的正文。',
          values: ['开头普通正文。', '分隔线之后的正文。'],
        ),
      ]) {
        final book = await importNote(sample.source);
        final content = await text(book);
        expect(content, isNot(contains('笔记属性')));
        for (final value in sample.values) {
          expect(
            RegExp(RegExp.escape(value)).allMatches(content),
            hasLength(1),
          );
        }
        expect(
          await repo.readAsset(book.pages.first.background.assetId!),
          orderedEquals(utf8.encode(sample.source)),
        );
      }
    },
  );

  test(
    'Obsidian properties and quoted math survive archive and cold read',
    () async {
      final source = '$_properties\n# 矩阵与方程组\n\n$_mathCallout';
      final book = await importNote(source);
      expect(book.pages.every((p) => p.background.markdownContinuous), isTrue);
      final before = await text(book);
      for (final value in [
        '线性代数课堂笔记',
        '线性代数',
        '高等代数教材',
        'false',
        '2026-12-28',
        '矩阵运算',
        '课堂复习',
        '消元成功',
        '中文提示与行内公式',
        '矩阵结论可继续搜索',
      ]) {
        expect(_compact(before), contains(value));
      }
      expect(before, isNot(contains('[!success]')));
      expect(before, isNot(contains(r'$$')));
      expect(media.markdown.formulas.recordings, greaterThanOrEqualTo(3));
      final headings = book.chapters.single;
      expect(headings.title, '矩阵与方程组');
      expect(headings.pageId, book.pages.first.id);
      await repo.saveNotebook(book);
      final archive = await repo.exportNative(book.id);
      if (_captureEnabled) {
        final output = Directory('build/markdown-obsidian');
        await output.create(recursive: true);
        await File('${output.path}/课堂 导出.dlnote').writeAsBytes(archive);
        await File('${output.path}/课堂 备份.dlbackup')
            .writeAsBytes(await repo.exportBackup());
      }
      final restored = await repo.importNative(archive);
      expect(
        await repo.readAsset(restored.pages.first.background.assetId!),
        orderedEquals(utf8.encode(source)),
      );
      expect(
        restored.pages.every((p) => p.background.markdownContinuous),
        isTrue,
      );
      media.dispose();
      media = MediaService(repo);
      expect(await text(restored), before);
      final hits = await NoteSearch(repo, media)
          .notebook(restored, '矩阵结论可继续搜索', shouldContinue: () => true)
          .expand((update) => update.hits)
          .toList();
      expect(hits, hasLength(1));
      expect(hits.single.bounds, isNotNull);
      await capture(restored, 'properties-math');
    },
  );

  test(
    'a quote shorter than one sheet uses remaining lines and continues once',
    () async {
      final prefix = List.generate(
        18,
        (i) => '正文P${i.toString().padLeft(3, '0')}。',
      );
      final quote = List.generate(
        24,
        (i) => '引用Q${i.toString().padLeft(3, '0')}：保持完整中文行。',
      );
      final quoteSource = '> [!success] 连续引用\n> ${quote.join('  \n> ')}';
      final quoteAlone = await importNote(quoteSource);
      expect(quoteAlone.pages, hasLength(1), reason: '引用自身确实不足一页');
      final book = await importNote(_crossPageSource());
      expect(book.pages, hasLength(2));
      final layout = ContinuousPageLayout(book.pages);
      expect(layout.joinsNext(0), isTrue);
      expect(layout.bounds[0].bottom, layout.bounds[1].top);
      final seam = layout.bounds[0].bottom;
      expect(layout.pageAt(ui.Offset(100, seam)), 1);
      final split = layout.splitInk([InkPoint(100, seam), InkPoint(200, seam)]);
      expect(split.keys, [1], reason: '零缝横线只归属下一页');
      final mixed = ContinuousPageLayout([
        ...book.pages,
        NotePage(id: 'separate'),
        book.pages.first.copyWith(id: 'another-source-start'),
      ]);
      expect(mixed.joinsNext(0), isTrue);
      expect(mixed.joinsNext(1), isFalse);
      expect(mixed.joinsNext(2), isFalse);
      expect(mixed.bounds[2].top - mixed.bounds[1].bottom, mixed.gap);
      expect(mixed.bounds[3].top - mixed.bounds[2].bottom, mixed.gap);
      final rendered = await frames(book);
      expect(rendered.first.search.text, contains(quote.first));
      expect(rendered.last.search.text, contains(quote.last));
      final a = book.pages.first.background.markdownRange!;
      final b = book.pages.last.background.markdownRange!;
      expect(a.lastBlock, b.firstBlock, reason: '引用必须在剩余空间开始，而非整块移到下页');
      expect(a.endLine, b.firstLine, reason: '下一页从紧接的完整行开始');
      final combined = _compact(await text(book));
      for (final value in [...prefix, ...quote, '连续引用', '末尾唯一。']) {
        expect(RegExp(RegExp.escape(value)).allMatches(combined), hasLength(1));
      }
      for (var i = 0; i < rendered.length; i++) {
        final sheet = ui.Offset.zero & book.pages[i].size;
        for (final rect in rendered[i].search.characterBounds.where(
          (b) => !b.isEmpty,
        )) {
          expect(rect.top, greaterThanOrEqualTo(-.01));
          expect(rect.bottom, lessThanOrEqualTo(sheet.bottom + .01));
          expect(rect.left, greaterThanOrEqualTo(-.01));
          expect(rect.right, lessThanOrEqualTo(sheet.right + .01));
        }
      }
      await capture(book, 'quote-seam');
      final narrow = await media.markdown.reflow(
        book,
        const ui.Size(300, 420),
        read: media.bytes,
      );
      expect(_compact(await text(narrow)), combined);
      final restored = await media.markdown.reflow(
        narrow,
        markdownSize,
        read: media.bytes,
      );
      expect(_compact(await text(restored)), combined);
      expect(
        restored.pages.map((p) => p.background.toJson()),
        book.pages.map((p) => p.background.toJson()),
      );
    },
  );

  test(
    'legacy backgrounds keep their opt-out through archive and reflow',
    () async {
      final imported = await importNote('旧页正文。\n\n> 旧引用。\n\n结束。');
      final json =
          jsonDecode(jsonEncode(imported.toJson())) as Map<String, dynamic>;
      for (final page in json['pages'] as List) {
        (page['background'] as Map).remove('markdownContinuous');
      }
      final old = Notebook.fromJson(json);
      expect(old.pages.first.background.markdownContinuous, isFalse);
      final originalJson = old.pages.first.toJson();
      final originalText = await text(old);
      await repo.saveNotebook(old);
      final copy = await repo.importNative(await repo.exportNative(old.id));
      expect(copy.pages.first.background.markdownContinuous, isFalse);
      expect(await text(copy), originalText);
      final sameSize = await media.markdown.reflow(
        old,
        markdownSize,
        read: media.bytes,
      );
      expect(sameSize.pages.first.toJson(), originalJson);
    },
  );

  testWidgets(
    'real NoteCanvas keeps imported paper usable at narrow and wide large-text sizes',
    (tester) async {
      final book = (await tester.runAsync(
        () => importNote(_crossPageSource()),
      ))!;
      await tester.runAsync(() => frames(book));
      final layout = ContinuousPageLayout(book.pages);
      expect(layout.joinsNext(0), isTrue);
      for (final size in [const ui.Size(320, 640), const ui.Size(1000, 800)]) {
        // Material's opening route slides the canvas and toolbar together.
        final entrance = size.width < 600 ? 100.0 : 0.0;
        final editor = EditorController(book, automaticBlankPages: 0);
        final viewport = ViewportController();
        final key = GlobalKey<NoteCanvasState>();
        final captureKey = GlobalKey();
        final coordinator = InteractionCoordinator(
          viewport: viewport,
          onAction: (action) => key.currentState?.handleAction(action),
          isSelectedHit: (point) =>
              key.currentState?.selectedHit(point) ?? false,
        );
        final original = jsonEncode(editor.notebook.toJson());
        void expectPageBelowToolbar(int index) {
          final canvasBox = tester.renderObject<RenderBox>(
            find.byType(NoteCanvas),
          );
          final pageTop = canvasBox.localToGlobal(
            viewport.documentToScreen(layout.offsetOf(index)),
          );
          expect(
            pageTop.dy - entrance,
            greaterThanOrEqualTo(122),
            reason: '适宽后当前页须位于工具栏底部 114 与 8 像素间距之后',
          );
        }

        try {
          await tester.binding.setSurfaceSize(size);
          await tester.pumpWidget(
            MaterialApp(
              home: MediaQuery(
                data: MediaQueryData(
                  size: size,
                  padding: const EdgeInsets.only(top: 50),
                  textScaler: TextScaler.linear(2),
                ),
                child: Transform.translate(
                  offset: ui.Offset(0, entrance),
                  child: Scaffold(
                    body: RepaintBoundary(
                      key: captureKey,
                      child: NoteCanvas(
                        key: key,
                        editor: editor,
                        media: media,
                        viewport: viewport,
                        coordinator: coordinator,
                        brush: const BrushPreset(),
                        settings: const {},
                        recognizer: null,
                        magnifierObstacles: () => [
                          ui.Rect.fromLTWH(10, entrance + 58, 280, 56),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pump();
          await tester.pumpAndSettle();
          expect(editor.pageIndex, 0);
          expectPageBelowToolbar(0);
          for (var attempt = 0; attempt < 2; attempt++) {
            key.currentState!.fit();
            await tester.pumpAndSettle();
            expect(editor.pageIndex, 0);
            expectPageBelowToolbar(0);
          }
          expect(tester.takeException(), isNull);
          expect(
            viewport.scale,
            closeTo(size.width / book.pages.first.width, .001),
          );
          final scale = viewport.scale;
          viewport.setTransform(
            scale: scale,
            rotation: 0,
            translation: ui.Offset(
              0,
              size.height / 2 - layout.bounds[1].top * scale,
            ),
          );
          await tester.pump();
          await tester.pumpAndSettle();
          expect(
            viewport.documentToScreen(layout.offsetOf(1)).dy,
            closeTo(size.height / 2, .01),
          );
          if (_captureEnabled) {
            final boundary =
                captureKey.currentContext!.findRenderObject()!
                    as RenderRepaintBoundary;
            await tester.runAsync(() async {
              await _writePng(
                await boundary.toImage(),
                'canvas-seam-${size.width.toInt()}',
              );
            });
          }
          viewport.pan(const ui.Offset(0, -40));
          await tester.pumpAndSettle();
          final center = viewport.screenToDocument(size.center(ui.Offset.zero));
          expect(layout.pageAt(center), 1);
          expect(editor.pageIndex, 1);
          key.currentState!.fit();
          await tester.pumpAndSettle();
          expect(editor.pageIndex, 1, reason: '适宽保留当前第二页');
          expectPageBelowToolbar(1);
          expect(viewport.translation.dy.isFinite, isTrue);
          expect(jsonEncode(editor.notebook.toJson()), original);
          expect(tester.getSize(find.byType(NoteCanvas)), size);
        } finally {
          key.currentState?.cancel();
          await tester.pumpWidget(const SizedBox());
          await tester.binding.setSurfaceSize(null);
          coordinator.dispose();
          viewport.dispose();
          editor.dispose();
        }
      }
    },
  );
}
