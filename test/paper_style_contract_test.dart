import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';

void expectPaper(NotePage page, PaperStyle style) {
  expect(page.width, style.width);
  expect(page.height, style.height);
  expect(page.background.kind, style.kind);
  expect(page.background.color, style.color);
  expect(page.background.assetId, isNull);
}

void main() {
  test('paper templates serialize and replace only paper properties', () {
    final ink = NoteObject(
      id: 'ink',
      type: ObjectType.ink,
      points: const [InkPoint(12, 15), InkPoint(20, 25)],
    );
    final source = NotePage(
      id: 'page',
      width: 300,
      height: 400,
      background: const PageBackground(
        kind: BackgroundKind.pdf,
        assetId: 'pdf',
        color: 0xffabcdef,
      ),
      objects: [ink],
      bookmarked: true,
      label: 'label',
      automaticBlank: true,
    );
    final template = PaperStyle.fromPage(source);
    expect(template.kind, BackgroundKind.blank);
    expect(template.color, source.background.color);
    for (final kind in [
      BackgroundKind.blank,
      BackgroundKind.ruled,
      BackgroundKind.grid,
      BackgroundKind.dots,
    ]) {
      final style = PaperStyle(width: 500, height: 600, kind: kind, color: 0);
      expect(PaperStyle.fromJson(style.toJson()).toJson(), style.toJson());
      final page = style.applyTo(source);
      expectPaper(page, style);
      expect(page.id, source.id);
      expect(page.objects.single, same(ink));
      expect(page.label, source.label);
      expect(page.bookmarked, isTrue);
      expect(page.automaticBlank, isTrue);
      expectPaper(style.createPage(), style);
    }
    expect(
      PaperStyle.fromPage(NotePage(id: 'tiny', width: 1, height: 20)).width,
      1,
    );
    expect(
      () => PaperStyle.fromJson({'width': double.nan}),
      throwsFormatException,
    );
    expect(
      () => PaperStyle.fromJson({'kind': 'unknown'}),
      throwsFormatException,
    );
    final note = Notebook.blank().copyWith(newPageStyle: template);
    expect(note.toJson()['schemaVersion'], 1);
    expect(
      Notebook.fromJson(note.toJson()).newPageStyle!.toJson(),
      template.toJson(),
    );
    expect(note.copyWith(title: 'rename').newPageStyle, same(template));
    expect(note.copyWith(newPageStyle: null).newPageStyle, isNull);
    final legacy = note.toJson()..remove('newPageStyle');
    expect(Notebook.fromJson(legacy).newPageStyle, isNull);
    expect(
      PaperStyle.fromPage(
        source.copyWith(
          background: const PageBackground(kind: BackgroundKind.image),
        ),
      ).kind,
      BackgroundKind.blank,
    );
  });

  test('invalid paper settings are rejected before persistence', () async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    addTearDown(repo.close);
    for (final value in <Object?>[
      null,
      [],
      'blank',
      {'width': 0},
      {'height': 20001},
      {'width': double.nan},
      {'height': double.infinity},
      {'width': '595'},
      {'width': null},
      {'kind': 'pdf'},
      {'kind': 'image'},
      {'kind': 'unknown'},
      {'kind': null},
      {'color': -1},
      {'color': 0x100000000},
      {'color': 1.5},
      {'color': null},
    ]) {
      expect(
        () => validateSettings({'defaultPaperStyle': value}),
        throwsFormatException,
      );
      await expectLater(
        repo.saveSettings({'defaultPaperStyle': value}),
        throwsFormatException,
      );
      expect(repo.settings.containsKey('defaultPaperStyle'), isFalse);
    }
    expect(() => PaperStyle(kind: BackgroundKind.pdf), throwsFormatException);
    expect(() => PaperStyle(width: 0), throwsFormatException);
    expect(() => PaperStyle(color: -1), throwsFormatException);
    expect(PaperStyle(width: 30, height: 20000).width, 30);
  });

  test(
    'creation uses saved defaults with per-field explicit overrides',
    () async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      addTearDown(repo.close);
      final initial = await repo.createNotebook('initial');
      expectPaper(initial.pages.single, PaperStyle());
      final style = PaperStyle(
        width: 400,
        height: 700,
        kind: BackgroundKind.dots,
        color: 0xff123456,
      );
      await repo.saveSettings({'defaultPaperStyle': style.toJson()});
      final note = await repo.createNotebook('default');
      expectPaper(note.pages.single, style);
      expect(note.newPageStyle!.toJson(), style.toJson());
      final overridden = await repo.createNotebook(
        'explicit',
        width: 600,
        background: const PageBackground(
          kind: BackgroundKind.grid,
          color: 0xff987654,
        ),
      );
      expectPaper(
        overridden.pages.single,
        PaperStyle(
          width: 600,
          height: 700,
          kind: BackgroundKind.grid,
          color: 0xff987654,
        ),
      );
      expect(overridden.newPageStyle!.kind, BackgroundKind.grid);
      final media = Notebook.blank(
        width: 300,
        height: 400,
        background: const PageBackground(
          kind: BackgroundKind.pdf,
          assetId: 'original',
          color: 0xff123456,
        ),
      );
      expect(media.pages.single.background.assetId, 'original');
      expect(media.newPageStyle!.kind, BackgroundKind.blank);
      expect(media.newPageStyle!.width, 300);
      expect(media.newPageStyle!.color, 0xff123456);
    },
  );

  test(
    'cold catalog, metadata edits and native exchange preserve template',
    () async {
      final store = MemoryKeyValueStore();
      final repo = await LibraryRepository.open(store: store);
      final style = PaperStyle(
        width: 400,
        height: 500,
        kind: BackgroundKind.ruled,
      );
      expect(
        PaperStyle.fromPage(NotePage(id: 'tiny', width: 1, height: 20)).width,
        1,
      );
      expect(
        () => PaperStyle.fromJson({'width': double.nan}),
        throwsFormatException,
      );
      expect(
        () => PaperStyle.fromJson({'kind': 'unknown'}),
        throwsFormatException,
      );
      final note = Notebook.blank().copyWith(newPageStyle: style);
      await repo.saveNotebook(note);
      await repo.close();
      final cold = await LibraryRepository.openCatalog(store: store);
      expect(cold.notebooks, isEmpty);
      expect(
        cold.catalogEntry(note.id)!.newPageStyle!.toJson(),
        style.toJson(),
      );
      await cold.renameNotebook(note.id, 'renamed');
      await cold.setFavorite(note.id, true);
      await cold.setPinned(note.id, true);
      expect(cold.notebooks, isEmpty);
      expect(
        cold.catalogEntry(note.id)!.toMetadata()['newPageStyle'],
        style.toJson(),
      );
      expect(
        (await cold.loadNotebook(note.id)).newPageStyle!.toJson(),
        style.toJson(),
      );
      final bytes = await cold.exportNative(note.id);
      await cold.close();
      final importedRepo = await LibraryRepository.open(
        store: MemoryKeyValueStore(),
      );
      addTearDown(importedRepo.close);
      final imported = await importedRepo.importNative(bytes);
      expect(imported.newPageStyle!.toJson(), style.toJson());
      expect(imported.schemaVersion, 1);
      final reopened = await LibraryRepository.open(store: store);
      expect(
        reopened.notebook(note.id)!.newPageStyle!.toJson(),
        style.toJson(),
      );
      await reopened.close();
    },
  );

  for (final scope in PaperStyleScope.values) {
    test('$scope is one complete undo/redo operation', () {
      final ink = NoteObject(
        id: 'ink',
        type: ObjectType.ink,
        points: const [InkPoint(9, 7)],
      );
      final oldStyle = PaperStyle();
      final style = PaperStyle(
        width: 400,
        height: 500,
        kind: BackgroundKind.grid,
        color: 0xffcccccc,
      );
      final note = Notebook(
        id: 'note',
        title: 'note',
        newPageStyle: oldStyle,
        pages: [
          NotePage(
            id: 'first',
            objects: [ink],
            label: 'first',
            bookmarked: true,
          ),
        ],
      );
      final editor = EditorController(note, automaticBlankPages: 2);
      addTearDown(editor.dispose);
      final before = editor.notebook.toJson();
      final ids = editor.notebook.pages.map((p) => p.id).toList();
      editor.applyPaperStyle(style, scope: scope);
      expect(editor.undoCount, 1);
      expect(editor.notebook.pages.map((p) => p.id), ids);
      expect(editor.notebook.pages.first.objects.single, same(ink));
      expect(editor.notebook.pages.first.label, 'first');
      expect(editor.notebook.pages.first.bookmarked, isTrue);
      expect(
        editor.notebook.pages.skip(1).every((p) => p.automaticBlank),
        isTrue,
      );
      if (scope == PaperStyleScope.newPages) {
        expectPaper(editor.notebook.pages.first, oldStyle);
        expect(editor.notebook.newPageStyle, same(style));
      } else {
        expectPaper(editor.notebook.pages.first, style);
        expect(editor.notebook.newPageStyle, same(oldStyle));
      }
      for (final page in editor.notebook.pages.skip(1)) {
        expectPaper(
          page,
          scope == PaperStyleScope.currentPage ? oldStyle : style,
        );
      }
      final after = editor.notebook.toJson();
      editor.undo();
      expect(editor.notebook.toJson(), before);
      expect(editor.canUndo, isFalse);
      editor.redo();
      expect(editor.notebook.toJson(), after);
      expect(editor.canRedo, isFalse);
      editor.addPage();
      expectPaper(
        editor.page,
        scope == PaperStyleScope.newPages ? style : oldStyle,
      );
      editor.addPage(
        width: 900,
        height: 600,
        background: const PageBackground(kind: BackgroundKind.ruled),
      );
      expectPaper(
        editor.page,
        PaperStyle(width: 900, height: 600, kind: BackgroundKind.ruled),
      );
    });
  }

  test(
    'current automatic page becomes permanent and replenishes from template',
    () {
      final editor = EditorController(Notebook.blank(), automaticBlankPages: 2);
      addTearDown(editor.dispose);
      editor.setPage(2);
      final id = editor.page.id;
      final before = editor.notebook.toJson();
      final style = PaperStyle(
        width: 400,
        height: 400,
        kind: BackgroundKind.dots,
      );
      editor.applyPaperStyle(style, scope: PaperStyleScope.currentPage);
      expect(editor.page.id, id);
      expect(editor.page.automaticBlank, isFalse);
      expect(editor.notebook.pages.length, 5);
      expectPaper(editor.page, style);
      expectPaper(editor.notebook.pages.last, PaperStyle());
      editor.undo();
      expect(editor.notebook.toJson(), before);
      editor.redo();
      expect(editor.page.id, id);
      expect(editor.page.automaticBlank, isFalse);
    },
  );

  test(
    'legacy notebooks without templates retain existing add/extend behavior',
    () {
      final editor = EditorController(
        Notebook(
          id: 'legacy',
          title: 'legacy',
          pages: [
            NotePage(
              id: 'page',
              width: 300,
              height: 400,
              background: const PageBackground(kind: BackgroundKind.ruled),
            ),
          ],
        ),
        automaticBlankPages: 1,
      );
      addTearDown(editor.dispose);
      expect(editor.notebook.pages.last.background.kind, BackgroundKind.ruled);
      editor.addPage();
      expect(editor.page.width, 300);
      expect(editor.page.height, 400);
      expect(editor.page.background.kind, BackgroundKind.blank);
      expect(editor.notebook.newPageStyle, isNull);
    },
  );

  test('new template refreshes automatic suffix and governs replenishment', () {
    final ink = NoteObject(id: 'ink', type: ObjectType.ink);
    final editor = EditorController(
      Notebook(
        id: 'note',
        title: 'note',
        pages: [
          NotePage(id: 'content', objects: [ink]),
          NotePage(id: 'old-auto', automaticBlank: true),
        ],
      ),
      automaticBlankPages: 2,
    );
    addTearDown(editor.dispose);
    final before = editor.notebook;
    final style = PaperStyle(
      width: 600,
      height: 600,
      kind: BackgroundKind.ruled,
    );
    editor.applyPaperStyle(style, scope: PaperStyleScope.newPages);
    expect(editor.notebook.pages.first, same(before.pages.first));
    expect(
      editor.notebook.pages.map((p) => p.id),
      before.pages.map((p) => p.id),
    );
    for (final page in editor.notebook.pages.skip(1)) {
      expectPaper(page, style);
      expect(page.automaticBlank, isTrue);
    }
    editor.setPage(editor.notebook.pages.length - 1);
    final usedId = editor.page.id;
    editor.addObject(NoteObject(id: 'new-ink', type: ObjectType.ink));
    expect(editor.page.id, usedId);
    expect(editor.page.automaticBlank, isFalse);
    expect(editor.notebook.pages.take(1).single.objects.single, same(ink));
    for (final page in editor.notebook.pages.skip(editor.pageIndex + 1)) {
      expectPaper(page, style);
      expect(page.automaticBlank, isTrue);
    }
    expect(editor.notebook.pages.length - editor.pageIndex - 1, 2);
  });
}
