import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/export_service.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/data/note_search.dart';
import 'package:lightweight_notes/ui/note_painter.dart';

import 'support/font_fixtures.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await loadTestFonts([FixtureFont.genericSans]);
  });
  test('Markdown keeps the source and hierarchy across archive, renders math only on demand', () async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    addTearDown(repo.close);
    final media = MediaService(repo);
    addTearDown(media.dispose);
    final sample = r'''# 函数、数列极限与连续性 · 解析
[[目录]] · [[01_函数、数列极限与连续性_题目]]

## 判断题

### 01-1-01
错。$f(x)=\sin x,g(x)=\sin(\sqrt2 x)$ 的周期不成有理比，和无正周期。

[[01_函数、数列极限与连续性_题目#01-1-01|返回题目]]

### 01-1-02
错。$a_n=(-1)^n$。两子数列同限才足以推出整体收敛。

### 01-1-03
对。$|a_nb_n|\le M|a_n|\to0$。

#### 极限与求和
$$
\lim_{n\to\infty}\frac{1}{n}\sum_{i=1}^n i^2
$$

##### 解法
###### 推导
''';
    final repetitions = List.filled(1000, r'数列 $a_n=(-1)^n$。').join('\n\n');
    final body = '$sample$repetitions\n\n## 计算题\n\n最后一道题。';
    final bytes = utf8.encode(body);
    final result = await media.importDroppedPaper(bytes, '原稿.md');
    final cache = media.markdown.formulas;
    expect(result.pages.length, greaterThan(16));
    expect(cache.recordings, 0);
    final book = Notebook(
      id: 'sample',
      title: '推导',
      pages: result.pages,
      chapters: result.chapters,
    );
    await repo.saveNotebook(book);
    final copy = await repo.importNative(await repo.exportNative(book.id));
    expect(
      await repo.readAsset(copy.pages.first.background.assetId!),
      orderedEquals(bytes),
    );
    expect(
      copy.pages.every(
        (p) => !p.isBlank && p.background.kind == BackgroundKind.markdown,
      ),
      isTrue,
    );
    final sections = copy.chapters.single.children;
    expect(sections.map((h) => h.title), ['判断题', '计算题']);
    expect(sections.first.children.map((h) => h.title), [
      '01-1-01',
      '01-1-02',
      '01-1-03',
    ]);
    expect(
      sections
          .first
          .children
          .last
          .children
          .single
          .children
          .single
          .children
          .single
          .title,
      '推导',
    );
    expect(sections.last.pageId, copy.pages.last.id);
    final frames = await Future.wait([
      media.loadMarkdown(book.pages.first),
      media.loadMarkdown(book.pages.first),
    ]);
    expect(frames.first, same(frames.last));
    expect(cache.recordings, 4);
    expect(
      cache.layouts,
      0,
      reason: 'original isolate measurements are reused',
    );
    for (final p in book.pages.skip(1)) {
      await media.loadMarkdown(p);
    }
    expect(cache.layouts, 0);
    expect(cache.recordings, 4);
    expect(media.markdown.cached(book.pages.first), isNull);
    final frame = await media.loadMarkdown(book.pages.first);
    expect(frame.search.text, isNot(contains(r'$')));
    expect(cache.recordings, 4);
    final cold = MediaService(repo);
    addTearDown(cold.dispose);
    final hits = await NoteSearch(repo, cold)
        .notebook(copy, '最后一道题', shouldContinue: () => true)
        .expand((u) => u.hits)
        .toList();
    expect(hits.single.pageId, copy.pages.last.id);
    expect(cold.markdown.formulas.recordings, 0);
    expect(cold.markdown.formulas.layouts, 4);
    final first = copy.pages.first;
    await cold.preparePage(first);
    expect(cold.markdown.formulas.layouts, 4);
    expect(cold.markdown.formulas.recordings, 4);
    await Directory('artifacts/reports/verification').create(recursive: true);
    for (final dark in [false, true]) {
      final page = first.copyWith(
        background: first.background.copyWith(
          theme: dark ? PaperTheme.dark : PaperTheme.original,
        ),
      );
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder)..scale(2);
      NotePainter(page: page, media: cold).paintBackground(canvas);
      final picture = recorder.endRecording();
      final image = await picture.toImage(1190, 1000);
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      picture.dispose();
      await File('artifacts/reports/verification/markdown-math-$dark.jpg').writeAsBytes(
        img.encodeJpg(img.decodePng(png!.buffer.asUint8List())!, quality: 92),
      );
    }
    expect(cold.markdown.formulas.recordings, 4);
    final exported = await ExportService(media)
        .export(copy, const ExportOptions(pageIndices: [0], scale: 1));
    expect(exported.pageCount, 1);
    expect(exported.bytes.length, greaterThan(2000));
  });

  test(
    '480 distinct formulas respect eviction and pinned vector pages',
    () async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      addTearDown(repo.close);
      final media = MediaService(repo);
      addTearDown(media.dispose);
      final source = List.generate(
        480,
        (i) =>
            r'$x_'
            '{$i}'
            r'=\frac{1}{n}$',
      ).join('\n\n');
      final imported = await media.importDroppedPaper(
        utf8.encode(source),
        '公式.md',
      );
      final first = imported.pages.first;
      final cache = media.markdown.formulas;
      expect(cache.pack().length, 480);
      expect(cache.pictureCount, 0);
      await media.preparePage(first);
      final pinned = media.markdown.cached(first)!;
      for (final page in imported.pages.skip(1)) {
        await media.preparePage(page, pin: false);
      }
      expect(cache.recordings, 480);
      expect(cache.pictureCount, 384);
      expect(cache.layoutWeight, lessThanOrEqualTo(24000));
      expect(cache.layouts, 0, reason: 'painting must not evict upcoming layouts');
      expect(media.markdown.cached(first), same(pinned));
      final layouts = cache.layouts;
      await media.loadMarkdown(first);
      await media.loadMarkdown(imported.pages.last);
      expect(cache.layouts, layouts);
      expect(cache.recordings, 480);
    },
  );

  test('cold long math paragraph stops at the page and resumes without reflow', () async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    addTearDown(repo.close);
    final library = MediaService(repo);
    final viewer = MediaService(repo);
    final cold = MediaService(repo);
    addTearDown(viewer.dispose);
    addTearDown(cold.dispose);
    final body = List.generate(540, (i) =>
      '第$i题：' r'$x_{' '$i' r'}=\frac{1}{n}$' ' **结果**。').join('  \n');
    final paper = await library.importDroppedPaper(utf8.encode(body), 'math.md');
    final pages = paper.pages;
    expect(pages.length, greaterThan(8));
    viewer.markdown.reuseSource(library.markdown, pages.first.background);
    library.dispose();
    await viewer.markdown.load(pages.first, () => throw StateError('read twice'));
    await cold.loadMarkdown(pages.first);
    expect(cold.markdown.formulas.layouts, lessThan(50));
    for (final i in [0, 2, 1, for (var i = 3; i < pages.length; i++) i, 0]) {
      final reference = (await viewer.loadMarkdown(pages[i])).search;
      final actual = (await cold.loadMarkdown(pages[i])).search;
      expect(actual.text, reference.text);
      expect(actual.characterBounds, reference.characterBounds);
    }
    expect(viewer.markdown.formulas.layouts, 0);
    expect(cold.markdown.formulas.layouts, 540);
  });
}
