import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/data/library_repository.dart';

Future<LibraryRepository> openCatalog(List<Map<String, dynamic>> notes) async {
  final store = MemoryKeyValueStore();
  store.records['catalog'] = encodeJson({
    'version': 1,
    'folders': [],
    'notebooks': notes.map((n) => n['id']).toList(),
    'assets': [],
    'settings': {},
    'recent': {},
  });
  for (final n in notes) {
    store.records['notebook/${n['id']}'] = encodeJson({
      'createdAt': '2026-01-01T00:00:00.000Z',
      'updatedAt': '2026-01-01T00:00:00.000Z',
      'pageIds': ['p'],
      'visiblePageCount': 1,
      ...n,
    });
  }
  return LibraryRepository.openCatalog(store: store);
}

void main() {
  test(
    'title sorting preserves pin priority, equal-title ties and list ownership',
    () async {
      final repo = await openCatalog([
        {'id': 'z', 'title': 'Alpha'},
        {'id': 'a', 'title': 'ALPHA'},
        {'id': 'pin', 'title': 'Zulu', 'pinned': true},
        {'id': 'fav', 'title': 'Beta', 'favorite': true},
        {'id': 'child', 'title': 'Alpha nested', 'folderId': 'folder'},
        {
          'id': 'trash',
          'title': 'Alpha deleted',
          'deletedAt': '2026-01-02T00:00:00.000Z',
        },
      ]);
      addTearDown(repo.close);
      final result = repo.queryCatalog(sort: LibrarySort.title);
      expect(result.map((n) => n.id), ['pin', 'z', 'a', 'fav']);
      expect(
        result[1],
        same(repo.catalogEntries.firstWhere((n) => n.id == 'z')),
      );
      result.clear();
      expect(repo.queryCatalog(sort: LibrarySort.title), hasLength(4));
      expect(
        repo
            .queryCatalog(sort: LibrarySort.title, query: '  aLpHa ')
            .map((n) => n.id),
        ['z', 'a'],
      );
      expect(
        repo
            .queryCatalog(sort: LibrarySort.title, favoritesOnly: true)
            .map((n) => n.id),
        ['fav'],
      );
      expect(
        repo
            .queryCatalog(sort: LibrarySort.title, folderId: 'folder')
            .map((n) => n.id),
        ['child'],
      );
      expect(
        repo
            .queryCatalog(sort: LibrarySort.title, trash: true)
            .map((n) => n.id),
        ['trash'],
      );
      expect(
        repo
            .queryCatalog(
              sort: LibrarySort.title,
              allFolders: true,
              query: 'nested',
            )
            .map((n) => n.id),
        ['child'],
      );
    },
  );
}
