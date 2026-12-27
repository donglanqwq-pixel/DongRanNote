import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/page_block_store.dart';

Notebook fixture() => Notebook(
  id: 'n',
  title: 'Book',
  pages: [
    NotePage(id: 'a'),
    NotePage(id: 'b'),
    NotePage(id: 'c'),
  ],
  chapters: [
    NoteChapter(
      id: 'one',
      title: 'One',
      pageId: 'a',
      children: [
        NoteChapter(
          id: 'two',
          title: 'Two',
          pageId: 'b',
          children: [NoteChapter(id: 'three', title: 'Three', pageId: 'c')],
        ),
      ],
    ),
  ],
);
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('opening preserves nested chapter targets in excess automatic tail', () {
    final imported = Notebook.fromJson(
      Notebook(
        id: 'tail',
        title: 'Imported',
        pages: [
          NotePage(id: 'first'),
          NotePage(id: 'tail1', automaticBlank: true),
          NotePage(id: 'target', automaticBlank: true),
        ],
        chapters: [
          NoteChapter(
            id: 'parent',
            title: 'Parent',
            pageId: 'first',
            children: [
              NoteChapter(id: 'child', title: 'Child', pageId: 'target'),
            ],
          ),
        ],
      ).toJson(),
    );
    final editor = EditorController(imported, automaticBlankPages: 1);
    addTearDown(editor.dispose);
    final target = editor.notebook.pages.singleWhere(
      (page) => page.id == 'target',
    );
    expect(target.automaticBlank, isFalse);
    expect(editor.notebook.pages.last.automaticBlank, isTrue);
    expect(editor.notebook.chapters.single.children.single.pageId, target.id);
    editor.renameChapter('child', 'Renamed');
    editor.undo();
    expect(editor.notebook.pages.any((page) => page.id == target.id), isTrue);
  });
  test('stable page links, promotion, move and undo', () {
    final editor = EditorController(fixture());
    addTearDown(editor.dispose);
    editor.reorderPage(0, 2);
    expect(editor.notebook.chapters.first.pageId, 'a');
    editor.deletePages({'a', 'b'});
    expect(editor.notebook.chapters.single.id, 'three');
    editor.undo();
    expect(editor.notebook.chapters.single.children.single.id, 'two');
    editor.deleteChapter('one');
    expect(editor.notebook.chapters.single.id, 'two');
    expect(editor.notebook.pages, hasLength(3));
    editor.undo();
    expect(
      () => editor.moveChapter('one', parentId: 'three'),
      throwsArgumentError,
    );
    editor.moveChapter('three');
    expect(editor.notebook.chapters, hasLength(2));
    editor.renameChapter('three', 'Renamed');
    expect(editor.notebook.chapters.last.title, 'Renamed');
    final id = editor.addChapter(title: 'New', pageId: 'b', parentId: 'three');
    expect(editor.notebook.chapters.last.children.single.id, id);
  });
  test('JSON legacy, duplicate and missing targets rejected; cold metadata keeps other targets', () {
    final json = fixture().toJson();
    expect(Notebook.fromJson(json).chapters.first.children.single.pageId, 'b');
    expect(
      Notebook.fromMetadata(
        {
          ...json,
          'pageIds': ['a', 'b', 'c'],
        },
        [NotePage(id: 'a')],
      ).chapters,
      isNotEmpty,
    );
    expect(Notebook.fromJson({...json, 'chapters': null}).chapters, isEmpty);
    expect(
      () => Notebook.fromJson({
        ...json,
        'pages': [NotePage(id: 'a').toJson()],
        'pageIds': ['a', 'b', 'c'],
      }),
      throwsFormatException,
    );
    expect(
      () => Notebook.fromJson({
        ...json,
        'chapters': [...json['chapters'], ...json['chapters']],
      }),
      throwsFormatException,
    );
    Object tree = {'id': 'x', 'title': 'X', 'pageId': 'a'};
    for (var i = 0; i < 70; i++) {
      tree = {
        'id': 'depth$i',
        'title': 'X',
        'pageId': 'a',
        'children': [tree],
      };
    }
    expect(
      () => Notebook.fromJson({
        ...json,
        'chapters': [tree],
      }),
      throwsFormatException,
    );
  });
  test('opening reuses validated chapters and checks supplied pages', () async {
    final store = MemoryKeyValueStore();
    final writer = await LibraryRepository.open(store: store);
    final book = fixture();
    await writer.saveNotebook(book);
    await writer.close();
    final repo = await LibraryRepository.openCatalog(store: store);
    addTearDown(repo.close);
    final opening = await repo.openNotebookPage('n', initialPageId: 'b');
    expect(opening.notebook.chapters.first, same(opening.entry.chapters.first));
    final pages = {for (final page in book.pages) page.id: page};
    await expectLater(
      repo.finishNotebookOpening(opening, {...pages, 'a': pages['b']!}),
      throwsFormatException,
    );
    final complete = await repo.finishNotebookOpening(opening, pages);
    expect(complete.chapters.first, same(opening.entry.chapters.first));
    expect(complete.toJson(), book.toJson());
  });

  test(
    'cold open, import, copy, backup and snapshot preserve/remap outline',
    () async {
      final raw = MemoryKeyValueStore();
      final store = await PageBlockStore.open(
        raw,
        snapshots: AutomaticSnapshotPolicy(
          interval: const Duration(minutes: 15),
          maxPerNotebook: 3,
        ),
      );
      var repo = await LibraryRepository.open(store: store);
      await repo.saveNotebook(fixture());
      final snapshot = (await repo.noteSnapshots('n')).single;
      repo = await LibraryRepository.openCatalog(
        store: await PageBlockStore.open(raw),
      );
      final opening = await repo.openNotebookPage('n', initialPageId: 'b');
      expect(opening.notebook.pages.single.id, 'b');
      expect(opening.notebook.chapters.first.pageId, 'a');
      await expectLater(
        repo.openNotebookPage('n', initialPageId: 'missing'),
        throwsArgumentError,
      );
      final copy = await repo.copyNotebook('n');
      expect(copy.chapters.first.id, isNot('one'));
      expect(copy.chapters.first.pageId, copy.pages.first.id);
      expect(copy.chapters.first.children.single.pageId, copy.pages[1].id);
      final imported = await repo.importNative(await repo.exportNative('n'));
      expect(imported.chapters.first.id, isNot('one'));
      expect(
        imported.chapters.first.children.single.pageId,
        imported.pages[1].id,
      );
      final backup = await repo.exportBackup();
      final other = await LibraryRepository.open(store: MemoryKeyValueStore());
      addTearDown(other.close);
      await other.restoreBackup(backup, replace: true);
      expect((await other.loadNotebook('n')).chapters.first.id, 'one');
      await repo.saveNotebook(fixture().copyWith(chapters: []));
      await repo.restoreNoteSnapshot('n', snapshot.id);
      expect(
        (await repo.loadNotebook('n')).chapters.first.children.single.id,
        'two',
      );
      await repo.close();
    },
  );
}
