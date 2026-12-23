import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdf/widgets.dart' as pdf;
import 'package:pdf/pdf.dart' as pdf_core;
import 'package:pdfrx/pdfrx.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';
import 'package:lightweight_notes/ui/note_dialog.dart';
import 'package:lightweight_notes/ui/note_search_results.dart';
import 'package:lightweight_notes/ui/search_highlight.dart';

import 'support/font_fixtures.dart';

const renderOnly = bool.fromEnvironment('RENDER_ONLY');

Future<void> finishSearch(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 250));
  // Search reads committed pages on real async workers. Give those workers
  // wall-clock time instead of only advancing the widget test's fake clock.
  for (
    var i = 0;
    i < 100 && find.byType(LinearProgressIndicator).evaluate().isNotEmpty;
    i++
  ) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
  expect(find.byType(LinearProgressIndicator), findsNothing);
  await tester.pumpAndSettle();
}

Notebook fixture() => Notebook(
  id: 'search-chapter-fixture',
  title: 'Calculus notebook',
  pages: [
    NotePage(
      id: 'formula-page',
      label: 'Formula',
      objects: [
        NoteObject(
          id: 'formula-text',
          type: ObjectType.text,
          text: 'Green formula\nGreen theorem connects a boundary integral\nto an area integral.',
          position: const Offset(60, 110),
          width: 480,
          height: 180,
          fontSize: 24,
        ),
      ],
    ),
    NotePage(
      id: 'example-page',
      label: 'Example',
      objects: [
        NoteObject(
          id: 'example-text',
          type: ObjectType.text,
          text: 'Green example\nEvaluate the integral around a unit circle.\nGreen answer: 2 pi.',
          position: const Offset(60, 160),
          width: 480,
          height: 180,
          fontSize: 24,
        ),
      ],
    ),
  ],
  chapters: [
    NoteChapter(
      id: 'basics',
      title: '基础与公式',
      pageId: 'formula-page',
      children: [
        NoteChapter(id: 'example', title: '例题与推导', pageId: 'example-page'),
      ],
    ),
  ],
);

void main() {
  registerSearchChapterTests();
}

void registerSearchChapterTests({
  String evidenceRoot = 'artifacts/reports/verification/search-chapters',
  bool nativeDesktop = false,
  bool nativeMobile = false,
  int? existingPdfWidth,
}) {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    if (nativeDesktop || nativeMobile) return;
    if (existingPdfWidth != null) {
      await Directory('build/test_pdf_cache').create(recursive: true);
      Pdfrx.cacheDirectoryPath = Directory('build/test_pdf_cache').absolute.path;
      final pdfium = File('build/native_assets/windows/pdfium.dll');
      if (pdfium.existsSync()) Pdfrx.pdfiumModulePath = pdfium.absolute.path;
      await pdfrxFlutterInitialize();
    }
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

  if (existingPdfWidth == null) {
    test('create native fixture with real PDF and nested chapters', () async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final doc = pdf.Document();
      doc.addPage(
        pdf.Page(
          build: (_) => pdf.Column(
            children: [
              pdf.Text(
                'Green PDF reference',
                style: pdf.TextStyle(fontSize: 26),
              ),
              pdf.SizedBox(height: 24),
              pdf.Text(
                'Green theorem: integral around C equals double integral over D.',
              ),
            ],
          ),
        ),
      );
      final asset = await repo.putAsset(
        await doc.save(),
        filename: 'green-reference.pdf',
        mimeType: 'application/pdf',
      );
      final book = fixture();
      await repo.saveNotebook(
        book.copyWith(
          pages: [
            ...book.pages,
            NotePage(
              id: 'pdf-page',
              label: 'PDF reference',
              background: PageBackground(
                kind: BackgroundKind.pdf,
                assetId: asset.id,
              ),
            ),
          ],
          chapters: [
            ...book.chapters,
            NoteChapter(
              id: 'reference',
              title: 'PDF reference',
              pageId: 'pdf-page',
            ),
          ],
        ),
      );
      final bytes = await repo.exportNative(book.id);
      await Directory(evidenceRoot).create(recursive: true);
      await File('$evidenceRoot/fixture.dlnote').writeAsBytes(bytes);
      final imported = await repo.importNative(bytes);
      expect(imported.pages, hasLength(3));
      expect(imported.pages.last.background.kind, BackgroundKind.pdf);
      expect(imported.chapters.first.children, hasLength(1));
      await repo.close();
    });

    testWidgets(
      'clipped text remains searchable and anchors without fake glyphs',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        tester.view.padding = const FakeViewPadding(top: 24, bottom: 20);
        tester.platformDispatcher.textScaleFactorTestValue = 1.6;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
        await repo.saveSettings({'theme': 'light'});
        final object = NoteObject(
          id: 'clipped-text',
          type: ObjectType.text,
          text: 'First line\nNeedle',
          position: const Offset(100, 240),
          width: 240,
          height: 20,
          fontSize: 18,
        );
        await repo.saveNotebook(
          Notebook(
            id: 'clipped-note',
            title: 'Clipped text notebook',
            pages: [
              NotePage(id: 'intro', label: 'Intro'),
              NotePage(
                id: 'clipped-page',
                label: 'Clipped text',
                objects: [object],
              ),
            ],
          ),
        );
        final boundary = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: NotesApp(repository: repo),
          ),
        );
        await tester.pumpAndSettle();
        Future<void> shot(String stage) async {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 100)),
          );
          await tester.pumpAndSettle();
          await tester.runAsync(() async {
            final frame =
                await (boundary.currentContext!.findRenderObject()
                        as RenderRepaintBoundary)
                    .toImage();
            final bytes = (await frame.toByteData(
              format: ui.ImageByteFormat.png,
            ))!.buffer.asUint8List();
            final file = File(
              '$evidenceRoot/clipped-text-390x844-light-$stage.png',
            );
            await file.parent.create(recursive: true);
            await file.writeAsBytes(bytes);
            frame.dispose();
          });
        }

        await tester.tap(find.byTooltip('搜索'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField), 'Needle');
        await finishSearch(tester);
        expect(find.text('1 处匹配'), findsOneWidget);
        expect(find.byKey(const ValueKey('search-hit-0')), findsOneWidget);
        expect(find.byKey(const ValueKey('search-hit-1')), findsNothing);
        await shot('results');
        await tester.tap(find.byKey(const ValueKey('search-hit-0')));
        await tester.pumpAndSettle();
        final canvas = tester.widget<NoteCanvas>(find.byType(NoteCanvas));
        expect(canvas.editor.page.id, 'clipped-page');
        final hit = canvas.searchHit!;
        expect(hit.objectId, object.id);
        expect(hit.polygons, isEmpty);
        final objectBounds = Rect.fromLTWH(
          object.position.dx,
          object.position.dy,
          object.width,
          object.height,
        );
        expect(hit.anchorBounds, objectBounds);
        expect(hit.bounds, objectBounds);
        final painter =
            tester
                    .widget<CustomPaint>(
                      find.byKey(const ValueKey('search-highlight')),
                    )
                    .painter!
                as SearchHighlightPainter;
        expect(painter.hit.polygons, isEmpty);
        final state = tester.state<NoteCanvasState>(find.byType(NoteCanvas));
        final projectedCenter = state.pageToScreen(objectBounds.center);
        final viewportCenter = state.viewportSize.center(Offset.zero);
        expect((projectedCenter - viewportCenter).distance, lessThan(.01));
        await shot('located');
        expect(tester.takeException(), isNull);
        await tester.runAsync(
          () => File('$evidenceRoot/clipped-text-result.txt').writeAsString(
            'query=Needle\nmatchCount=1\npageId=${canvas.editor.page.id}\nobjectId=${hit.objectId}\npolygonCount=${hit.polygons.length}\nanchorBounds=${hit.anchorBounds}\nprojectedCenter=$projectedCenter\nviewportCenter=$viewportCenter\ncenterError=${(projectedCenter - viewportCenter).distance}\n',
          ),
        );
        await tester.pumpWidget(const SizedBox());
        await repo.close();
      },
    );
  }

  // Native PDF evidence variants have separate file entry points so each gets
  // its own test isolate, while this registration keeps their UI path shared.
  for (final size in [
    if (existingPdfWidth == 1024) const Size(1024, 768),
    if (existingPdfWidth == 390) const Size(390, 844),
  ]) {
    if (nativeDesktop && size.width != 1024) continue;
    if (nativeMobile && size.width != 390) continue;
    testWidgets('existing PDF recovers chapters through UI ${size.width.toInt()}', (
      tester,
    ) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      tester.view.padding = const FakeViewPadding(top: 24, bottom: 20);
      tester.platformDispatcher.textScaleFactorTestValue = size.width < 500
          ? 1.6
          : 1;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      await repo.saveSettings({'theme': 'light'});
      final document = pdf_core.PdfDocument();
      final first = pdf_core.PdfPage(document);
      final second = pdf_core.PdfPage(document);
      final parent = pdf_core.PdfOutline(
        document,
        title: 'Chapter one',
        dest: first,
      );
      parent.add(
        pdf_core.PdfOutline(document, title: 'Nested section', dest: second),
      );
      document.outline.add(parent);
      final asset = await repo.putAsset(
        await document.save(),
        filename: 'existing-outline.pdf',
        mimeType: 'application/pdf',
      );
      await repo.saveNotebook(
        Notebook(
          id: 'existing-pdf',
          title: 'Existing PDF notebook',
          pages: [
            for (var i = 0; i < 2; i++)
              NotePage(
                id: 'existing-pdf-$i',
                background: PageBackground(
                  kind: BackgroundKind.pdf,
                  assetId: asset.id,
                  sourcePage: i,
                ),
              ),
          ],
        ),
      );
      final boundary = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: NotesApp(repository: repo),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> tap(Finder target) async {
        await tester.ensureVisible(target);
        await tester.pumpAndSettle();
        await tester.tap(target);
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
        await tester.pumpAndSettle();
      }

      await tap(find.byKey(const ValueKey('note-card-existing-pdf')));
      final editor = tester.widget<NoteCanvas>(find.byType(NoteCanvas)).editor;
      String pdfSources() => editor.notebook.pages
          .where((page) => page.background.kind == BackgroundKind.pdf)
          .map(
            (page) =>
                '${page.id}:${page.background.assetId}:${page.background.sourcePage}',
          )
          .join(',');
      final originalSources = pdfSources();
      final changes = <String>[];
      var previous = editor.notebook;
      void recordChanges() {
        if (!identical(previous, editor.notebook)) {
          previous = editor.notebook;
          changes.add(
            'pages=${previous.pages.length}, chapters=${previous.chapters.length}',
          );
        }
      }

      editor.addListener(recordChanges);
      addTearDown(() => editor.removeListener(recordChanges));
      expect(editor.notebook.chapters, isEmpty);
      await tap(find.byTooltip('更多工具'));
      await tap(find.byTooltip('笔记与页面'));
      changes.add('expand');
      await tap(find.byTooltip('章节目录'));
      for (var i = 0; i < 100 && editor.notebook.chapters.isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 40)),
        );
        await tester.pump(const Duration(milliseconds: 40));
      }
      await tester.pumpAndSettle();
      expect(
        editor.notebook.chapters,
        isNotEmpty,
        reason:
            'complete=${editor.notebookComplete}, transaction=${editor.hasTransaction}, '
            'cleared=${editor.notebook.chaptersCleared}, '
            'changes=$changes, '
            'sourcesBefore=$originalSources, sourcesAfter=${pdfSources()}, '
            'expanded=${find.byKey(const ValueKey('add-chapter')).hitTestable().evaluate().isNotEmpty}, '
            'media=${tester.widget<NoteCanvas>(find.byType(NoteCanvas)).media.errors}, '
            'visible=${find.byType(Text).evaluate().map((e) => (e.widget as Text).data).toList()}',
      );
      final chapter = editor.notebook.chapters.single;
      expect(chapter.title, 'Chapter one');
      expect(chapter.pageId, 'existing-pdf-0');
      expect(chapter.children.single.title, 'Nested section');
      expect(chapter.children.single.pageId, 'existing-pdf-1');
      expect(find.text('Chapter one'), findsOneWidget);
      expect(find.text('Nested section'), findsOneWidget);
      await tap(
        find.byKey(ValueKey('chapter-open-${chapter.children.single.id}')),
      );
      expect(editor.page.id, 'existing-pdf-1');
      await Scrollable.ensureVisible(
        tester.element(find.byKey(ValueKey('chapter-open-${chapter.id}'))),
        alignment: .3,
      );
      final media = tester.widget<NoteCanvas>(find.byType(NoteCanvas)).media;
      for (
        var i = 0;
        i < 100 && media.background(editor.page, fallback: true) == null;
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 40)),
        );
        await tester.pump(const Duration(milliseconds: 40));
      }
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        final frame =
            await (boundary.currentContext!.findRenderObject()
                    as RenderRepaintBoundary)
                .toImage();
        final bytes = (await frame.toByteData(format: ui.ImageByteFormat.png))!
            .buffer
            .asUint8List();
        final file = File(
          '$evidenceRoot/existing-pdf-${size.width.toInt()}-chapters.png',
        );
        await file.parent.create(recursive: true);
        await file.writeAsBytes(bytes);
        frame.dispose();
      });
      await tap(find.byTooltip('收起 Chapter one'));
      expect(
        find
            .byKey(ValueKey('chapter-open-${chapter.children.single.id}'))
            .hitTestable(),
        findsNothing,
      );
      await tap(find.byTooltip('展开 Chapter one'));
      expect(
        find
            .byKey(ValueKey('chapter-open-${chapter.children.single.id}'))
            .hitTestable(),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await repo.close();
    });
  }

  if (existingPdfWidth != null) return;

  for (final variant in [
    (const Size(1024, 768), false, 1.0),
    (const Size(768, 1024), true, 1.0),
    (const Size(390, 844), false, 1.6),
    (const Size(390, 844), true, 1.6),
  ]) {
    if (nativeDesktop && variant.$1.width != 1024) continue;
    if (nativeMobile && variant.$1.width != 390) continue;
    final size = variant.$1;
    final dark = variant.$2;
    final tag =
        '${size.width.toInt()}x${size.height.toInt()}-${dark ? 'dark' : 'light'}';
    testWidgets('library search, exact highlight and chapters $tag', (
      tester,
    ) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      tester.view.padding = const FakeViewPadding(top: 24, bottom: 20);
      tester.platformDispatcher.textScaleFactorTestValue = variant.$3;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      await repo.saveSettings({'theme': dark ? 'dark' : 'light'});
      await repo.saveNotebook(fixture());
      final boundary = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: NotesApp(repository: repo),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> shot(String stage) async {
        // Let asynchronous retained-paper preparation publish its first frame.
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
        await tester.pumpAndSettle();
        await tester.runAsync(() async {
          final frame =
              await (boundary.currentContext!.findRenderObject()
                      as RenderRepaintBoundary)
                  .toImage();
          final bytes = (await frame.toByteData(
            format: ui.ImageByteFormat.png,
          ))!.buffer.asUint8List();
          await File('$evidenceRoot/$tag-$stage.png').writeAsBytes(bytes);
          frame.dispose();
        });
      }

      Future<void> tap(Finder target) async {
        await tester.ensureVisible(target);
        await tester.pumpAndSettle();
        await tester.tap(target);
        await tester.pump();
        if (find.byType(NoteSearchResults).evaluate().isNotEmpty) {
          await finishSearch(tester);
        } else {
          await tester.pumpAndSettle();
        }
      }

      await tap(find.byTooltip('搜索'));
      await tester.enterText(find.byType(TextField), 'Green');
      await finishSearch(tester);
      expect(find.byKey(const ValueKey('search-hit-0')), findsOneWidget);
      expect(find.text('4 处匹配'), findsOneWidget);
      expect(find.text('0 项'), findsNothing);
      await shot('results');
      await tap(find.byKey(const ValueKey('search-hit-0')));
      final editor = tester.widget<NoteCanvas>(find.byType(NoteCanvas)).editor;
      expect(editor.page.id, 'formula-page');
      final highlight = find.byKey(const ValueKey('search-highlight'));
      expect(highlight, findsOneWidget);
      SearchHighlightPainter painter() =>
          tester.widget<CustomPaint>(highlight).painter!
              as SearchHighlightPainter;
      final first = painter().hit;
      expect(first.polygons, isNotEmpty);
      expect(first.bounds!.width, lessThan(160));
      await shot('highlight');
      if (!renderOnly) {
        await tap(find.byTooltip('下一个匹配'));
        expect(painter().hit.start, isNot(first.start));
        await tap(find.byTooltip('下一个匹配'));
        expect(editor.page.id, 'example-page');
        await tap(find.byTooltip('上一个匹配'));
        expect(editor.page.id, 'formula-page');
      }
      await tap(find.byTooltip('关闭搜索定位'));
      expect(highlight, findsNothing);
      await tap(find.byTooltip('更多工具'));
      await tap(find.byTooltip('笔记与页面'));
      await tap(find.byTooltip('章节目录'));
      expect(
        find.byKey(const ValueKey('chapter-open-example')),
        findsOneWidget,
      );
      await shot('chapters');
      if (renderOnly) {
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await repo.close();
        return;
      }
      await tap(find.byKey(const ValueKey('chapter-open-example')));
      expect(editor.page.id, 'example-page');
      await tap(find.byTooltip('收起 基础与公式'));
      expect(
        find.byKey(const ValueKey('chapter-open-example')).hitTestable(),
        findsNothing,
      );
      await tap(find.byTooltip('展开 基础与公式'));
      if (size.width == 1024) {
        await tap(find.byKey(const ValueKey('add-chapter')));
        await tester.enterText(
          find.descendant(
            of: find.byType(NoteDialog),
            matching: find.byType(TextField),
          ),
          'New chapter',
        );
        await tap(find.text('确定'));
        final added = editor.notebook.chapters.last;
        expect(added.title, 'New chapter');
        await tap(find.byKey(ValueKey('chapter-menu-${added.id}')));
        await tap(find.text('重命名'));
        await tester.enterText(
          find.descendant(
            of: find.byType(NoteDialog),
            matching: find.byType(TextField),
          ),
          'Renamed chapter',
        );
        await tap(find.text('确定'));
        expect(editor.notebook.chapters.last.title, 'Renamed chapter');
        await tap(find.byKey(ValueKey('chapter-menu-${added.id}')));
        await tap(find.text('移动到'));
        await tap(find.text('基础与公式').last);
        expect(editor.notebook.chapters.first.children.last.id, added.id);
        await tap(find.byKey(ValueKey('chapter-menu-${added.id}')));
        await tap(find.text('删除章节'));
        expect(editor.notebook.chapters.first.children, hasLength(1));
      }
      await tap(find.byTooltip('关闭笔记与页面'));
      // Re-enter content search through its public UI, then mutate through the
      // normal text insertion command. The old snapshot highlight must vanish.
      await tap(find.byTooltip('返回笔记库'));
      await tester.tap(find.byKey(const ValueKey('search-hit-0')));
      await tester.pumpAndSettle();
      expect(highlight, findsWidgets);
      await tap(find.byTooltip('更多工具'));
      await tap(find.byTooltip('插入文字'));
      await tester.enterText(
        find.byKey(const ValueKey('text-content')),
        'Edited content',
      );
      await tap(find.text('完成'));
      expect(highlight, findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await repo.close();
    });
  }
}
