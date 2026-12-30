import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/markdown_paper.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/data/note_search.dart';
import 'package:lightweight_notes/ui/note_painter.dart';

import 'support/font_fixtures.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late LibraryRepository repo;
  late MediaService media;

  setUpAll(
    () => (FontLoader(
      'sans-serif',
    )..addFont(loadFontFixture('assets/fonts/NotoSansSC-Regular.ttf'))).load(),
  );

  setUp(() async {
    repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    media = MediaService(repo);
  });
  tearDown(() async {
    media.dispose();
    await repo.close();
  });

  Future<Notebook> importNote(String source) async {
    final result = await media.importDroppedPaper(utf8.encode(source), '讲义.md');
    return Notebook(
      id: newId('note'),
      title: '讲义',
      pages: result.pages,
      chapters: result.chapters,
    );
  }

  Future<Notebook> reflow(Notebook note, Size size, {String? pageId}) =>
      media.markdown.reflow(note, size, pageId: pageId, read: media.bytes);

  Future<String> body(Notebook note) async {
    final text = StringBuffer();
    for (final p in note.pages) {
      final search = await media.markdown.search(
        p,
        () => media.bytes(p.background.assetId!),
      );
      text.write(search.text.replaceAll('\n', ''));
    }
    return text.toString();
  }

  Future<img.Image> render(
    PictureRecorder recorder,
    int width,
    int height,
    String name,
  ) async {
    final picture = recorder.endRecording();
    final frame = await picture.toImage(width, height);
    final rgba = await frame.toByteData(format: ImageByteFormat.rawRgba);
    final image = img.Image.fromBytes(
      width: width,
      height: height,
      bytes: rgba!.buffer,
      numChannels: 4,
    );
    frame.dispose();
    picture.dispose();
    final file = File('artifacts/reports/verification/markdown-flow/$name.jpg');
    await file.parent.create(recursive: true);
    await file.writeAsBytes(img.encodeJpg(image, quality: 86));
    return image;
  }

  // Render the same viewport across paper sizes, including the area outside
  // A5. The mark should disappear from view, then return on the same pixels.
  Future<Set<int>> markOnPageThree(Notebook note, String stage) async {
    final page = note.pages[2];
    await media.loadMarkdown(page);
    final recorder = PictureRecorder();
    final canvas = Canvas(recorder)
      ..drawColor(const Color(0xff38393d), BlendMode.src);
    NotePainter(page: page, media: media).paint(canvas, page.size);
    final image = await render(recorder, 595, 842, 'third-$stage');
    return {
      for (final pixel in image)
        if (pixel.r > pixel.g + 70) pixel.y * 595 + pixel.x,
    };
  }

  test('text expands, collapses and restores; page 3 keeps its ink outside the smaller paper', () async {
    final exercises = List.generate(78, (i) => '复习第$i题。').join('\n\n');
    final source = '# 微积分\n\n$exercises\n\n## 压轴题\n\n这一题留到最后。';
    final book = await importNote(source);
    expect(book.pages.length, 3);
    final ink = NoteObject(
      id: 'ink',
      type: ObjectType.ink,
      color: 0xffcd3247,
      strokeWidth: 6,
      points: const [
        InkPoint(476, 762),
        InkPoint(488, 777),
        InkPoint(520, 732),
        InkPoint(532, 784),
      ],
    );
    final edited = book.copyWith(
      pages: [
        ...book.pages.take(2),
        book.pages[2].copyWith(objects: [ink]),
      ],
    );
    final original = await body(edited);
    final originalInk = await markOnPageThree(edited, 'original');
    expect(originalInk, isNotEmpty);
    final editor = EditorController(edited, automaticBlankPages: 0)..setPage(2);
    addTearDown(editor.dispose);
    Future<void> resize(Size size) async {
      final plan = await reflow(editor.notebook, size);
      editor.applyPaperStyle(
        PaperStyle(width: size.width, height: size.height),
        scope: PaperStyleScope.allPages,
        resizeOnly: true,
        reflowed: plan,
      );
      expect(editor.pageIndex, 2);
      expect(editor.page.id, book.pages[2].id);
      expect(editor.page.objects.single, same(ink));
      expect(editor.notebook.pages.every((p) => p.size == size), isTrue);
      expect(await body(editor.notebook), original);
    }

    await resize(const Size(420, 595));
    expect(editor.notebook.pages.length, greaterThan(3));
    final smaller = editor.notebook;
    expect(await markOnPageThree(smaller, 'small'), isEmpty);
    expect(
      smaller.chapters.single.children.single.pageId,
      smaller.pages.last.id,
    );
    final hits = await NoteSearch(repo, media)
        .notebook(smaller, '最后', shouldContinue: () => true)
        .expand((u) => u.hits)
        .toList();
    expect(hits.single.pageId, smaller.pages.last.id);
    expect(
      (Offset.zero & smaller.pages.last.size).contains(
        hits.single.bounds!.center,
      ),
      isTrue,
    );
    expect(editor.undoCount, 1);
    editor.undo();
    expect(editor.notebook.toJson(), edited.toJson());
    editor.redo();
    expect(editor.notebook.toJson(), smaller.toJson());

    await resize(const Size(1160, 2600));
    final fewer = editor.notebook;
    expect(fewer.pages.length, 3);
    expect(await markOnPageThree(fewer, 'expanded'), originalInk);
    expect(fewer.pages[1].background.markdownRange, emptyMarkdownRange);
    expect(fewer.pages[2].background.markdownRange, emptyMarkdownRange);
    expect(fewer.chapters.single.children.single.pageId, fewer.pages.first.id);
    await repo.saveNotebook(fewer);
    final copy = await repo.importNative(await repo.exportNative(fewer.id));
    expect(
      await repo.readAsset(copy.pages.first.background.assetId!),
      utf8.encode(source),
    );
    final restored = await reflow(copy, markdownSize);
    expect(await markOnPageThree(restored, 'restored'), originalInk);
    expect(await body(restored), original);
    expect(restored.pages.length, 3);
    expect(restored.pages[2].objects.single.points.last.x, 532);
    expect(restored.pages[2].objects.single.points.last.y, 784);
    expect(
      restored.chapters.single.children.single.pageId,
      restored.pages[2].id,
    );
    await resize(markdownSize);
    expect(
      editor.notebook.pages.map((p) => p.toJson()),
      edited.pages.map((p) => p.toJson()),
    );
    expect(
      editor.notebook.chapters.single.toJson(),
      edited.chapters.single.toJson(),
    );
  });

  test('one sheet rewraps in a paragraph across widths; cold frames, title and formula survive', () async {
    final exercises = List.generate(
      640,
      (i) =>
          '第$i题**答案**𠀀'
          r'$x^2$。',
    ).join();
    final source = '# 对照表\n\n$exercises\n\n## 结尾\n\n完';
    final original = await importNote(source);
    final text = await body(original);
    expect(original.pages.length, greaterThan(3));
    final originalFrame = await media.loadMarkdown(original.pages[1]);
    final layouts = media.markdown.formulas.layouts;
    final modified = await reflow(
      original,
      const Size(255, 385),
      pageId: original.pages[1].id,
    );
    expect(modified.pages[0].size, markdownSize);
    expect(modified.pages[1].size, const Size(255, 385));
    expect(modified.pages[2].size, markdownSize);
    expect(modified.pages[1].background.markdownStart, isNotNull);
    expect(modified.pages[2].background.markdownStart, isNotNull);
    expect(await body(modified), text);
    final changedFrame = await media.loadMarkdown(modified.pages[1]);
    expect(changedFrame, isNot(same(originalFrame)));
    expect(media.markdown.formulas.layouts, layouts);
    final cold = Notebook.fromJson(jsonDecode(jsonEncode(modified.toJson())));
    media.dispose();
    media = MediaService(repo);
    expect(await body(cold), text);
    final restored = await reflow(
      cold,
      markdownSize,
      pageId: original.pages[1].id,
    );
    expect(await body(restored), text);
    expect(
      restored.pages.map((p) => p.background.toJson()),
      original.pages.map((p) => p.background.toJson()),
    );
  });

  test(
    'deleting the middle of a paragraph does not restore its source on resize',
    () async {
      final source = List.generate(1900, (i) => '编号$i。').join();
      final original = await importNote(source);
      final excerpt = original.copyWith(
        pages: [original.pages.first, ...original.pages.skip(2)],
      );
      final expected = await body(excerpt);
      expect(expected.length, lessThan(source.length));
      final resized = await reflow(excerpt, const Size(420, 595));
      expect(await body(resized), expected);
      final restored = await reflow(resized, markdownSize);
      expect(await body(restored), expected);
    },
  );

  test(
    'unequal table cells, hard breaks and links flow without repetition',
    () async {
      final longCell = List.generate(360, (i) => '行$i:细节').join();
      final book = await importNote(
        '| 序号 | 内容 |\n| --- | --- |\n| 唯一 | $longCell |\n\n'
        '正文  \n[[地址|原文]]\n\n## 总结',
      );
      final expected = await body(book);
      final smaller = await reflow(
        book,
        const Size(300, 400),
        pageId: book.pages.first.id,
      );
      expect(await body(smaller), expected);
      expect(await body(await reflow(smaller, markdownSize)), expected);
    },
  );

  test(
    'short custom paper keeps tall formulas and all following text',
    () async {
      final book = await importNote(
        '# 公式\n\n'
        r'$$\sqrt{x^2}$$'
        '\n\n'
        r'$x^2$ 与 $\frac{y}{z}$。'
        '\n\n结束',
      );
      final expected = await body(book);
      final resized = await reflow(book, const Size(240, 30));
      expect(resized.pages.length, 4);
      expect(await body(resized), expected);
      final recorder = PictureRecorder();
      final canvas = Canvas(recorder)
        ..drawColor(const Color(0xff38393d), BlendMode.src)
        ..scale(3.0);
      for (final p in resized.pages) {
        await media.loadMarkdown(p);
        canvas.save();
        NotePainter(page: p, media: media).paint(canvas, p.size);
        canvas.restore();
        canvas.translate(0, 34);
      }
      final image = await render(recorder, 720, 396, 'short-equations');
      final inkRows = {
        for (final p in image)
          if (p.r < 140 && p.y % 102 < 90) p.y,
      };
      expect(inkRows.map((y) => y ~/ 102).toSet(), {0, 1, 2, 3});
      expect(inkRows.every((y) => y % 102 > 0 && y % 102 < 89), isTrue);
      expect(await body(await reflow(resized, markdownSize)), expected);
    },
  );

  test(
    'a manually added chapter stays on its page even if a source title matches',
    () async {
      final questions = List.filled(65, '一题。').join('\n\n');
      final book = await importNote('# 复习\n\n$questions\n\n## 重点');
      final editor = EditorController(book);
      addTearDown(editor.dispose);
      final target = book.pages.last;
      editor.deleteChapter(book.chapters.single.children.single.id);
      editor.addChapter(title: '重点', pageId: target.id);
      final saved = Notebook.fromJson(
        jsonDecode(jsonEncode(editor.notebook.toJson())),
      );
      final resized = await reflow(saved, const Size(1160, 2600));
      expect(resized.chapters.last.pageId, target.id);
      expect(resized.pages.last.id, target.id);
      expect(resized.pages.last.background.markdownRange, emptyMarkdownRange);
    },
  );

  test(
    'a separate sheet keeps its notes when Markdown needs extra pages',
    () async {
      final book = await importNote(List.filled(50, '课堂练习。').join('\n\n'));
      final ink = NoteObject(
        id: 'solution',
        type: ObjectType.ink,
        points: const [InkPoint(280, 177), InkPoint(312, 244)],
      );
      final separate = NotePage(id: 'answer', objects: [ink], label: '手写解答');
      final mixed = book.copyWith(pages: [...book.pages, separate]);
      final smaller = await reflow(
        mixed,
        const Size(300, 320),
        pageId: book.pages.first.id,
      );
      expect(smaller.pages.length, greaterThan(mixed.pages.length));
      expect(smaller.pages.last, same(separate));
      expect(smaller.pages.last.objects.single, same(ink));
      expect(smaller.pages[1].size, markdownSize);
      expect(smaller.pages[2].size, markdownSize);
      final restored = await reflow(
        smaller,
        markdownSize,
        pageId: book.pages.first.id,
      );
      expect(
        restored.pages.map((p) => p.toJson()),
        mixed.pages.map((p) => p.toJson()),
      );
    },
  );

  test('a single resized sheet adds continuation paper in its original size and appearance', () async {
    final book = await importNote(List.filled(20, '课堂练习。').join('\n\n'));
    expect(book.pages.length, 1);
    final ink = NoteObject(
      id: 'margin-note',
      type: ObjectType.ink,
      points: const [InkPoint(480, 700)],
    );
    final page = book.pages.single.copyWith(
      objects: [ink],
      background: book.pages.single.background.copyWith(
        color: 0xff384655,
        theme: PaperTheme.dark,
      ),
    );
    final original = book.copyWith(pages: [page]);
    final resized = await reflow(
      original,
      const Size(220, 180),
      pageId: page.id,
    );
    expect(resized.pages.length, greaterThan(1));
    expect(resized.pages.first.id, page.id);
    expect(resized.pages.first.objects.single, same(ink));
    expect(resized.pages.first.size, const Size(220, 180));
    for (final continuation in resized.pages.skip(1)) {
      expect(continuation.size, markdownSize);
      expect(continuation.background.color, page.background.color);
      expect(continuation.background.theme, PaperTheme.dark);
    }
    expect(await body(resized), await body(original));
  });

  test('extra sheets inherit the last original sheet rather than the resized sheet', () async {
    final book = await importNote(List.filled(100, '课堂练习。').join('\n\n'));
    final sized = await reflow(book, const Size(440, 650));
    final original = sized.copyWith(
      pages: [
        ...sized.pages.take(sized.pages.length - 1),
        sized.pages.last.copyWith(
          background: sized.pages.last.background.copyWith(
            color: 0xff384655,
            theme: PaperTheme.dark,
          ),
        ),
      ],
    );
    final resized = await reflow(
      original,
      const Size(120, 120),
      pageId: original.pages.first.id,
    );
    expect(resized.pages.length, greaterThan(original.pages.length));
    for (var i = 1; i < original.pages.length; i++) {
      expect(resized.pages[i].id, original.pages[i].id);
      expect(resized.pages[i].size, original.pages[i].size);
    }
    for (final continuation in resized.pages.skip(original.pages.length)) {
      expect(continuation.size, original.pages.last.size);
      expect(
        continuation.background.color,
        original.pages.last.background.color,
      );
      expect(continuation.background.theme, PaperTheme.dark);
    }
    expect(await body(resized), await body(original));
  });

  test('reading pagination rewraps a cropped excerpt without changing its source notebook', () async {
    final book = await importNote(List.generate(1900, (i) => '编号$i。').join());
    expect(book.pages.length, greaterThan(3));
    final ink = NoteObject(
      id: 'annotation',
      type: ObjectType.ink,
      points: const [InkPoint(100, 100)],
    );
    final page = book.pages[1].copyWith(
      objects: [ink],
      background: book.pages[1].background.copyWith(theme: PaperTheme.dark),
    );
    final excerpt = book.copyWith(pages: [page]);
    final saved = jsonEncode(excerpt.toJson());
    final expected = await body(excerpt);
    final narrow = await media.markdown.readingPages(
      excerpt,
      const Size(210, 300),
      pageId: page.id,
      read: media.bytes,
    );
    expect(narrow.length, greaterThan(1));
    expect(narrow.first.id, page.id);
    expect(narrow.every((p) => p.size == const Size(210, 300)), isTrue);
    expect(narrow.every((p) => p.objects.isEmpty), isTrue);
    expect(narrow.every((p) => p.background.theme == PaperTheme.dark), isTrue);
    expect(
      narrow.every((p) => p.background.assetId == page.background.assetId),
      isTrue,
    );
    expect(await body(excerpt.copyWith(pages: narrow)), expected);
    final frame = await media.markdown.load(
      narrow.first,
      () => media.bytes(page.background.assetId!),
    );
    expect(frame.search.text, isNotEmpty);
    final wide = await media.markdown.readingPages(
      excerpt,
      const Size(800, 1600),
      pageId: page.id,
      read: media.bytes,
    );
    expect(wide.length, lessThan(narrow.length));
    expect(await body(excerpt.copyWith(pages: wide)), expected);
    expect(jsonEncode(excerpt.toJson()), saved);
    media.dispose();
    media = MediaService(repo);
    expect(await body(excerpt.copyWith(pages: narrow)), expected);
  });

  test('reading pagination stays within the selected continuous source fragment and drops empty annotation sheets', () async {
    final book = await importNote(List.generate(1900, (i) => '编号$i。').join());
    final separate = await importNote('另一份原稿');
    final fragment = book.pages.sublist(2);
    final mixed = book.copyWith(
      pages: [book.pages.first, ...fragment, ...separate.pages],
    );
    final reading = await media.markdown.readingPages(
      mixed,
      const Size(300, 450),
      pageId: fragment.first.id,
      read: media.bytes,
    );
    expect(
      await body(book.copyWith(pages: reading)),
      await body(book.copyWith(pages: fragment)),
    );
    final annotated = book.copyWith(
      pages: [
        ...book.pages.take(book.pages.length - 1),
        book.pages.last.copyWith(label: '保留批注页'),
      ],
    );
    final expanded = await reflow(annotated, const Size(3000, 9000));
    expect(expanded.pages.length, book.pages.length);
    expect(expanded.pages.last.background.markdownRange, emptyMarkdownRange);
    final compact = await media.markdown.readingPages(
      expanded,
      const Size(3000, 9000),
      pageId: expanded.pages.last.id,
      read: media.bytes,
    );
    expect(compact.length, 1);
    expect(await body(book.copyWith(pages: compact)), await body(book));
  });

  test('display actions change only the same source, and preserve the raw ink and markdown', () async {
    final book = await importNote(List.filled(65, '讲义').join('\n\n'));
    final other = await importNote('另一份');
    final pages = [...book.pages, ...other.pages, NotePage(id: 'blank')];
    final editor = EditorController(book.copyWith(pages: pages));
    addTearDown(editor.dispose);
    editor.togglePageTheme();
    expect(editor.page.background.theme, PaperTheme.dark);
    expect(editor.notebook.pages[1].background.theme, PaperTheme.original);
    editor.togglePageTheme(wholeDocument: true);
    expect(
      editor.notebook.pages
          .take(book.pages.length)
          .every((p) => p.background.theme == PaperTheme.light),
      isTrue,
    );
    expect(
      editor.notebook.pages[book.pages.length].background.theme,
      PaperTheme.original,
    );
    expect(editor.undoCount, 2);
    editor.undo();
    expect(editor.page.background.theme, PaperTheme.dark);
    expect(editor.notebook.pages[1].background.theme, PaperTheme.original);
    editor.applyPaperStyle(
      PaperStyle(color: 0xff384655, theme: PaperTheme.dark),
      scope: PaperStyleScope.currentPage,
      appearanceOnly: true,
    );
    expect(editor.page.background.color, 0xff384655);
    expect(
      editor.page.background.markdownRange,
      book.pages.first.background.markdownRange,
    );
    expect(editor.page.background.assetId, book.pages.first.background.assetId);
  });
}
