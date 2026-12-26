import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';

Map<String, dynamic> _metadata() => {
  'schemaVersion': documentSchemaVersion,
  'id': 'note',
  'title': 'Catalog entry',
  'kind': NotebookKind.material.name,
  'scratchpadMode': true,
  'folderId': 'folder',
  'createdAt': '2026-01-02T03:04:05+08:00',
  'updatedAt': '2026-02-03T04:05:06+08:00',
  'deletedAt': '2026-03-04T05:06:07+08:00',
  'pinned': true,
  'favorite': true,
  'newPageStyle': PaperStyle(kind: BackgroundKind.grid).toJson(),
  'pageIds': ['first', 'second'],
  'chapters': [
    {
      'id': 'chapter',
      'title': 'First',
      'pageId': 'first',
      'manual': true,
      'children': [
        {'id': 'child', 'title': 'Second', 'pageId': 'second'},
      ],
    },
  ],
};

NotebookCatalogEntry _reopen(NotebookCatalogEntry entry) =>
    NotebookCatalogEntry(
      decodeJsonMap(encodeJson(entry.toMetadata())),
      entry.visiblePageCount,
    );

void main() {
  test('metadata round trip preserves display, sorting and outline fields', () {
    final entry = NotebookCatalogEntry(_metadata(), 1);
    final reopened = _reopen(entry);
    expect(reopened.toMetadata(), entry.toMetadata());
    expect(reopened.visiblePageCount, 1);
    expect(reopened.kind, NotebookKind.material);
    expect(reopened.createdAt.isUtc, isTrue);
    expect(reopened.updatedAt.isUtc, isTrue);
    expect(reopened.deletedAt!.isUtc, isTrue);
    expect(reopened.pageIds, ['first', 'second']);
    expect(reopened.chapters.single.manual, isTrue);
    expect(reopened.chapters.single.children.single.pageId, 'second');
  });

  test(
    'metadata edits reuse validated immutable content without losing fields',
    () {
      final source = NotebookCatalogEntry(_metadata(), 1);
      final nextUpdate = DateTime.parse('2026-04-05T06:07:08+08:00');
      final edited = source.copyWith(
        title: 'Renamed',
        kind: NotebookKind.note,
        scratchpadMode: false,
        folderId: null,
        updatedAt: nextUpdate,
        pinned: false,
        favorite: false,
        deletedAt: null,
      );
      expect(edited.title, 'Renamed');
      expect(edited.kind, NotebookKind.note);
      expect(edited.scratchpadMode, isFalse);
      expect(edited.folderId, isNull);
      expect(edited.updatedAt, nextUpdate.toUtc());
      expect(edited.updatedAt.isUtc, isTrue);
      expect(edited.pinned, isFalse);
      expect(edited.favorite, isFalse);
      expect(edited.deletedAt, isNull);
      expect(edited.id, source.id);
      expect(edited.createdAt, source.createdAt);
      expect(edited.visiblePageCount, source.visiblePageCount);
      expect(identical(edited.pageIds, source.pageIds), isTrue);
      expect(identical(edited.chapters, source.chapters), isTrue);
      expect(identical(edited.newPageStyle, source.newPageStyle), isTrue);
      expect(_reopen(edited).toMetadata(), edited.toMetadata());
      expect(source.folderId, 'folder');
      expect(source.pinned, isTrue);
    },
  );

  test(
    'omitted copy fields and explicit nullable fields retain their meaning',
    () {
      final source = NotebookCatalogEntry(_metadata(), 1);
      expect(source.copyWith().toMetadata(), source.toMetadata());
      final deletedAt = DateTime.parse('2026-06-07T08:09:10+08:00');
      final edited = source.copyWith(folderId: 'other', deletedAt: deletedAt);
      expect(edited.folderId, 'other');
      expect(edited.deletedAt, deletedAt.toUtc());
      expect(edited.deletedAt!.isUtc, isTrue);
      expect(() => source.copyWith(folderId: 42), throwsA(isA<TypeError>()));
      expect(() => source.copyWith(deletedAt: 42), throwsA(isA<TypeError>()));
    },
  );

  test(
    'missing chapters and explicit empty chapters survive copy and reopen',
    () {
      final absent = _metadata()..remove('chapters');
      final cleared = _metadata()..['chapters'] = [];
      for (final metadata in [absent, cleared]) {
        final entry = NotebookCatalogEntry(metadata, 1);
        final edited = entry.copyWith(title: 'Renamed');
        final reopened = _reopen(edited);
        expect(reopened.chapters, isEmpty);
        expect(reopened.chaptersCleared, metadata.containsKey('chapters'));
        expect(
          reopened.toMetadata().containsKey('chapters'),
          metadata.containsKey('chapters'),
        );
      }
    },
  );

  test('duplicate, empty and malformed page identities remain rejected', () {
    for (final pages in [
      <String>[],
      ['first', 'first'],
    ]) {
      final metadata = _metadata()
        ..remove('chapters')
        ..['pageIds'] = pages;
      expect(() => NotebookCatalogEntry(metadata, 0), throwsFormatException);
    }
    expect(
      () => NotebookCatalogEntry(_metadata()..['pageIds'] = ['first', 42], 1),
      throwsA(isA<TypeError>()),
    );
    for (final count in [-1, 3]) {
      expect(
        () => NotebookCatalogEntry(_metadata(), count),
        throwsFormatException,
      );
    }
    expect(
      () => NotebookCatalogEntry(_metadata()..['schemaVersion'] = -1, 1),
      throwsFormatException,
    );
  });

  test(
    'outline never silently filters invalid references or duplicate ids',
    () {
      final missingPage = _metadata()..['pageIds'] = ['first'];
      expect(() => NotebookCatalogEntry(missingPage, 1), throwsFormatException);
      final duplicateChapter = _metadata();
      final root = (duplicateChapter['chapters'] as List).single as Map;
      ((root['children'] as List).single as Map)['id'] = 'chapter';
      expect(
        () => NotebookCatalogEntry(duplicateChapter, 1),
        throwsFormatException,
      );
    },
  );

  test('input and exported metadata cannot mutate shared content', () {
    final metadata = _metadata();
    final entry = NotebookCatalogEntry(metadata, 1);
    final edited = entry.copyWith(title: 'Renamed');
    (metadata['pageIds'] as List).clear();
    final root = (metadata['chapters'] as List).single as Map;
    root['title'] = 'Changed outside';
    (root['children'] as List).clear();
    (metadata['newPageStyle'] as Map)['width'] = 1;
    final exported = entry.toMetadata();
    ((exported['chapters'] as List).single as Map)['title'] = 'Changed export';
    expect(() => (exported['pageIds'] as List).clear(), throwsUnsupportedError);
    expect(() => entry.chapters.clear(), throwsUnsupportedError);
    expect(
      () => entry.chapters.single.children.clear(),
      throwsUnsupportedError,
    );
    for (final item in [entry, edited]) {
      expect(item.pageIds, ['first', 'second']);
      expect(item.chapters.single.title, 'First');
      expect(item.chapters.single.children.single.title, 'Second');
      expect(item.newPageStyle!.width, 595);
    }
  });

  test(
    'cold metadata edits retain query fields and chapters after reopening',
    () async {
      final store = MemoryKeyValueStore();
      var repo = await LibraryRepository.open(store: store);
      for (final (id, title, day) in [('a', 'Alpha', 1), ('b', 'Beta', 2)]) {
        await repo.saveNotebook(
          Notebook(
            id: id,
            title: title,
            kind: NotebookKind.material,
            createdAt: DateTime.utc(2026, 1, day),
            updatedAt: DateTime.utc(2026, 1, day),
            pages: [NotePage(id: '$id-page')],
            chapters: [
              NoteChapter(id: '$id-chapter', title: title, pageId: '$id-page'),
            ],
          ),
        );
      }
      await repo.close();
      repo = await LibraryRepository.openCatalog(store: store);
      try {
        expect(repo.notebooks, isEmpty);
        expect(
          repo
              .queryCatalog(kind: null, sort: LibrarySort.created)
              .map((entry) => entry.id),
          ['b', 'a'],
        );
        expect(
          repo
              .queryCatalog(kind: null, sort: LibrarySort.title)
              .map((entry) => entry.id),
          ['a', 'b'],
        );
        await repo.renameNotebook('a', 'Zulu');
        await repo.setFavorite('a', true);
        await repo.setPinned('b', true);
        expect(
          repo
              .queryCatalog(kind: null, sort: LibrarySort.title)
              .map((entry) => entry.id),
          ['b', 'a'],
        );
        expect(
          repo
              .queryCatalog(kind: null, favoritesOnly: true)
              .map((entry) => entry.id),
          ['a'],
        );
        expect(repo.queryCatalog(kind: null, query: 'zulu').single.id, 'a');
        await repo.trashNotebooks(['b']);
        expect(repo.queryCatalog(kind: null).single.id, 'a');
        expect(repo.queryCatalog(trash: true).single.id, 'b');
        expect(repo.notebooks, isEmpty);
      } finally {
        await repo.close();
      }
      repo = await LibraryRepository.openCatalog(store: store);
      try {
        final a = repo.catalogEntry('a')!;
        final b = repo.catalogEntry('b')!;
        expect(a.title, 'Zulu');
        expect(a.favorite, isTrue);
        expect(a.kind, NotebookKind.material);
        expect(a.createdAt, DateTime.utc(2026, 1, 1));
        expect(a.chapters.single.pageId, 'a-page');
        expect(b.pinned, isTrue);
        expect(b.deletedAt, isNotNull);
        expect(b.chapters.single.pageId, 'b-page');
        await repo.restoreNotebooks(['b']);
        expect(repo.catalogEntry('b')!.deletedAt, isNull);
        expect(repo.queryCatalog(kind: null).first.id, 'b');
        expect(repo.notebooks, isEmpty);
      } finally {
        await repo.close();
      }
    },
  );
}
