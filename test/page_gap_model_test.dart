import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/continuous_layout.dart';
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';

NotePage _markdown(String id, int number, {String asset = 'source'}) =>
    NotePage(
      id: id,
      width: 200,
      height: 100,
      background: PageBackground(
        kind: BackgroundKind.markdown,
        assetId: asset,
        sourcePage: number,
        markdownContinuous: true,
        markdownRange: (firstBlock: 0, firstLine: 0, lastBlock: 0, endLine: 1),
      ),
    );

Notebook _note({double? gap}) => Notebook(
  id: 'gap-note',
  title: '间距',
  pageGap: gap,
  pages: [
    NotePage(id: 'first', width: 200, height: 100),
    _markdown('markdown-1', 0),
    _markdown('markdown-2', 1),
    _markdown('other-source', 2, asset: 'another'),
    NotePage(id: 'last', width: 200, height: 100),
  ],
);

void main() {
  test('automatic spacing joins only consecutive continuous Markdown', () {
    final layout = ContinuousPageLayout.forNotebook(_note());
    expect(layout.bounds.map((r) => r.top), [0, 124, 224, 348, 472]);
    expect(layout.joinsNext(0), isFalse);
    expect(layout.joinsNext(1), isTrue);
    expect(layout.joinsNext(2), isFalse);
    expect(layout.pageAt(const Offset(50, 110)), isNull);
  });

  for (final gap in [0.0, 12.5, 24.0, 120.0]) {
    test('manual $gap pt applies to every neighboring pair', () {
      final layout = ContinuousPageLayout.forNotebook(_note(gap: gap));
      expect(layout.bounds.map((r) => r.top), [
        for (var i = 0; i < 5; i++) i * (100 + gap),
      ]);
      expect(layout.size.height, 500 + 4 * gap);
      expect(layout.joinsNext(1), gap == 0);
      expect(
        layout.toPage(2, layout.toDocument(2, const Offset(8, 9))),
        const Offset(8, 9),
      );
    });
  }

  test(
    'manual zero assigns seam hit and horizontal ink only to lower page',
    () {
      final layout = ContinuousPageLayout.forNotebook(_note(gap: 0));
      expect(layout.pageAt(const Offset(50, 100)), 1);
      final seam = layout.splitInk(const [
        InkPoint(20, 100),
        InkPoint(80, 100),
      ]);
      expect(seam.keys, [1]);
      expect(seam[1]!.single.map((p) => p.y), [0, 0]);
      final crossing = layout.splitInk(const [
        InkPoint(20, 90),
        InkPoint(20, 110),
      ]);
      expect(crossing.keys, [0, 1]);
      expect(crossing[0]!.single.last.y, 100);
      expect(crossing[1]!.single.first.y, 0);
    },
  );

  test('gap metadata distinguishes automatic, zero and fractional values', () {
    for (final gap in [null, 0.0, 12.5, 120.0]) {
      final note = _note(gap: gap);
      final decoded = Notebook.fromJson(jsonDecode(jsonEncode(note.toJson())));
      expect(decoded.pageGap, gap);
      expect(note.copyWith(title: 'rename').pageGap, gap);
      expect(note.copyWith(pageGap: null).pageGap, isNull);
      expect(note.toJson().containsKey('pageGap'), gap != null);
      final catalog = NotebookCatalogEntry.saved(
        note,
        note.pages.map((p) => p.id).toList(),
        note.pages.length,
      );
      expect(catalog.copyWith(title: 'catalog rename').pageGap, gap);
      final cold = NotebookCatalogEntry(
        catalog.toMetadata(),
        note.pages.length,
      );
      expect(cold.pageGap, gap);
      expect(cold.withLoadedPages(note.pages).pageGap, gap);
    }
    expect(
      Notebook.fromJson(_note().toJson()..remove('pageGap')).pageGap,
      isNull,
    );
  });

  test('gap validation rejects corrupt values on construction and import', () {
    for (final invalid in [-1.0, 120.1, double.nan, double.infinity]) {
      expect(() => _note(gap: invalid), throwsFormatException);
    }
    for (final invalid in [
      -1,
      121,
      double.nan,
      double.infinity,
      '12',
      true,
      [],
    ]) {
      final data = _note().toJson()..['pageGap'] = invalid;
      expect(() => Notebook.fromJson(data), throwsFormatException);
    }
  });

  test(
    'gap changes invalidate cached placement but content edits reuse it',
    () {
      final editor = EditorController(_note());
      addTearDown(editor.dispose);
      final before = editor.pageLayout;
      editor.setPageGap(24);
      final manual = editor.pageLayout;
      expect(manual.bounds[2].top, 248);
      expect(manual.bounds, isNot(same(before.bounds)));
      editor.addInk(const [
        InkPoint(10, 10),
        InkPoint(20, 20),
      ], const BrushPreset());
      expect(editor.pageLayout.bounds, same(manual.bounds));
      editor.undo();
      editor.undo();
      expect(editor.notebook.pageGap, isNull);
      expect(editor.pageLayout.bounds[2].top, 224);
      editor.redo();
      expect(editor.notebook.pageGap, 24);
      expect(editor.pageLayout.bounds[2].top, 248);
      final count = editor.undoCount;
      editor.setPageGap(24);
      expect(editor.undoCount, count);
    },
  );

  test(
    'gap history preserves page-local ink and safely detaches linked views',
    () {
      final a = NoteObject(
        id: 'a',
        type: ObjectType.shape,
        position: const Offset(20, 80),
        width: 20,
        height: 60,
        crossPageId: 'linked',
        fillColor: 0xff222222,
      );
      final b = a.copyWith(id: 'b', position: const Offset(20, -44));
      final editor = EditorController(
        Notebook(
          id: 'linked-note',
          title: '跨页',
          pages: [
            NotePage(id: 'one', width: 200, height: 100, objects: [a]),
            NotePage(id: 'two', width: 200, height: 100, objects: [b]),
          ],
        ),
      );
      addTearDown(editor.dispose);
      editor.setPage(1);
      editor.setPageGap(0);
      expect(editor.pageLayout.bounds[1].top, 100);
      expect(editor.notebook.pages[0].objects.single.position, a.position);
      expect(editor.notebook.pages[1].objects.single.position, b.position);
      expect(
        editor.notebook.pages
            .expand((p) => p.objects)
            .every((o) => o.crossPageId == null),
        isTrue,
      );
      expect(editor.objectAtAcrossPages(const Offset(30, 108))?.id, 'b');
      editor.undo();
      expect(editor.notebook.pageGap, isNull);
      expect(editor.notebook.pages[0].objects.single, same(a));
      expect(editor.notebook.pages[1].objects.single, same(b));
      editor.redo();
      expect(editor.notebook.pageGap, 0);
      final parts = editor.pageLayout.splitInk(const [
        InkPoint(80, 90),
        InkPoint(80, 110),
      ]);
      editor.addInkAcrossPages(parts, const BrushPreset());
      expect(editor.notebook.pages.map((p) => p.objects.length), [2, 2]);
    },
  );

  test('cross-page transforms use configured gap instead of 24 pt', () {
    final editor = EditorController(
      Notebook(
        id: 'move',
        title: '移动',
        pageGap: 100,
        pages: [
          NotePage(
            id: 'one',
            width: 200,
            height: 100,
            objects: [
              NoteObject(
                id: 'rect',
                type: ObjectType.shape,
                position: const Offset(20, 20),
                width: 20,
                height: 20,
              ),
            ],
          ),
          NotePage(id: 'two', width: 200, height: 100),
        ],
      ),
    );
    addTearDown(editor.dispose);
    editor.selectIds({'rect'});
    editor.beginTransaction();
    editor.moveSelectionAcrossPages(const Offset(0, 200));
    editor.commitTransaction();
    expect(editor.notebook.pages.first.objects, isEmpty);
    expect(
      editor.notebook.pages.last.objects.single.position,
      const Offset(20, 20),
    );
  });

  test(
    'gap changes require complete pages and reject invalid controller input',
    () {
      final partial = EditorController(
        Notebook.blank(),
        notebookComplete: false,
      );
      addTearDown(partial.dispose);
      expect(() => partial.setPageGap(0), throwsStateError);
      final editor = EditorController(_note());
      addTearDown(editor.dispose);
      for (final gap in [-1.0, 121.0, double.nan, double.infinity]) {
        expect(() => editor.setPageGap(gap), throwsArgumentError);
      }
      expect(editor.canUndo, isFalse);
    },
  );

  test(
    'cold catalog, partial opening, native export and backup retain gap',
    () async {
      final store = MemoryKeyValueStore();
      final repository = await LibraryRepository.open(store: store);
      final note = Notebook.blank().copyWith(pageGap: 12.5);
      await repository.saveNotebook(note);
      await repository.close();
      final cold = await LibraryRepository.openCatalog(store: store);
      expect(cold.catalogEntry(note.id)!.pageGap, 12.5);
      await cold.renameNotebook(note.id, '重命名');
      expect(cold.notebooks, isEmpty);
      expect(
        cold.catalogEntry(note.id)!.withLoadedPages(note.pages).pageGap,
        12.5,
      );
      expect((await cold.loadNotebook(note.id)).pageGap, 12.5);
      final native = await cold.exportNative(note.id);
      final backup = await cold.exportBackup();
      await cold.close();
      final destination = await LibraryRepository.open(
        store: MemoryKeyValueStore(),
      );
      addTearDown(destination.close);
      final imported = await destination.importNative(native);
      expect(imported.pageGap, 12.5);
      await destination.restoreBackup(backup, replace: true);
      expect(destination.notebook(note.id)!.pageGap, 12.5);
      final reopened = await LibraryRepository.open(store: store);
      addTearDown(reopened.close);
      expect(reopened.notebook(note.id)!.pageGap, 12.5);
    },
  );
}
