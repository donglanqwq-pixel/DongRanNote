import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/data/library_repository.dart';

Future<LibraryRepository> _openFolders() async {
  final store = MemoryKeyValueStore();
  final folders = [
    const NoteFolder(id: 'b', name: 'ALPHA'),
    const NoteFolder(id: 'a', name: 'Alpha'),
    const NoteFolder(id: 'c', name: 'Beta'),
    const NoteFolder(id: 'nested', name: '中文', parentId: 'c'),
    NoteFolder(id: 'old', name: 'Alpha', deletedAt: DateTime.utc(2026, 1, 1)),
    NoteFolder(id: 'new-b', name: 'BETA', deletedAt: DateTime.utc(2026, 1, 2)),
    NoteFolder(id: 'new-a', name: 'Beta', deletedAt: DateTime.utc(2026, 1, 2)),
  ];
  store.records['catalog'] = encodeJson({
    'version': 1,
    'folders': folders.map((f) => f.toJson()).toList(),
    'notebooks': [],
    'assets': [],
    'settings': {},
    'recent': {},
  });
  return LibraryRepository.openCatalog(store: store);
}

void main() {
  test(
    'folder search trims case-insensitive queries and respects directory scope',
    () async {
      final repo = await _openFolders();
      addTearDown(repo.close);
      expect(repo.queryFolders().map((f) => f.id), ['a', 'b', 'c']);
      expect(repo.queryFolders(query: '  aLpH  ').map((f) => f.id), ['a', 'b']);
      expect(repo.queryFolders(parentId: 'c').map((f) => f.id), ['nested']);
      expect(repo.queryFolders(query: '中文').map((f) => f.id), isEmpty);
      expect(
        repo.queryFolders(query: '中文', allFolders: true).map((f) => f.id),
        ['nested'],
      );
      expect(repo.queryFolders(query: 'absent', allFolders: true), isEmpty);
      final result = repo.queryFolders();
      expect(result.first, same(repo.folder('a')));
      result.clear();
      expect(repo.queryFolders(), hasLength(3));
    },
  );

  test(
    'trash folders sort by name or newest deletion with stable ID ties',
    () async {
      final repo = await _openFolders();
      addTearDown(repo.close);
      expect(repo.queryFolders(trash: true).map((f) => f.id), [
        'old',
        'new-a',
        'new-b',
      ]);
      expect(
        repo
            .queryFolders(trash: true, recentlyDeletedFirst: true)
            .map((f) => f.id),
        ['new-a', 'new-b', 'old'],
      );
      expect(
        repo
            .queryFolders(
              query: 'alpha',
              trash: true,
              recentlyDeletedFirst: true,
            )
            .map((f) => f.id),
        ['old'],
      );
    },
  );
}
