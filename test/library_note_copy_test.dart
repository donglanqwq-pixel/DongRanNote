import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';

class _CopyStore extends MemoryKeyValueStore {
  final assetReads = <String>[];
  final assetWrites = <String>[];

  @override
  Future<Uint8List?> read(String key) {
    if (key.startsWith('asset/')) assetReads.add(key);
    return super.read(key);
  }

  @override
  Future<void> commit(
    Map<String, Uint8List> writes, {
    Set<String> deletes = const {},
  }) {
    assetWrites.addAll(writes.keys.where((key) => key.startsWith('asset/')));
    return super.commit(writes, deletes: deletes);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'copy remaps a cold book and shares immutable media without I/O',
    () async {
      final store = _CopyStore();
      var repo = await LibraryRepository.open(store: store);
      final folder = await repo.createFolder('Course');
      final asset = await repo.putAsset(
        Uint8List.fromList([1, 2, 3]),
        filename: 'original.pdf',
        mimeType: 'application/pdf',
      );
      final note = Notebook(
        id: 'source',
        title: 'Original',
        folderId: folder.id,
        pinned: true,
        favorite: true,
        newPageStyle: PaperStyle(),
        pages: [
          NotePage(
            id: 'p1',
            label: 'First',
            bookmarked: true,
            background: PageBackground(
              kind: BackgroundKind.pdf,
              assetId: asset.id,
            ),
            objects: [
              NoteObject(
                id: 'o1',
                type: ObjectType.image,
                assetId: asset.id,
                groupId: 'group',
                crossPageId: 'cross',
              ),
            ],
          ),
          NotePage(
            id: 'p2',
            objects: [
              NoteObject(
                id: 'o2',
                type: ObjectType.ink,
                points: const [InkPoint(1, 2), InkPoint(3, 4)],
                groupId: 'group',
                crossPageId: 'cross',
              ),
            ],
          ),
          NotePage(id: 'auto', automaticBlank: true),
        ],
      );
      await repo.saveNotebook(note);
      final before = (await repo.loadNotebook(note.id)).toJson();
      await repo.close();
      repo = await LibraryRepository.openCatalog(store: store);
      store.assetReads.clear();
      store.assetWrites.clear();
      final copy = await repo.copyNotebook(note.id);
      expect(copy.title, 'Original（副本）');
      expect(copy.folderId, folder.id);
      expect(copy.id, isNot(note.id));
      expect(copy.pinned, isFalse);
      expect(copy.favorite, isFalse);
      expect(copy.newPageStyle?.toJson(), note.newPageStyle?.toJson());
      expect(
        copy.pages
            .map((p) => p.id)
            .toSet()
            .intersection(note.pages.map((p) => p.id).toSet()),
        isEmpty,
      );
      expect(copy.pages.first.label, 'First');
      expect(copy.pages.first.bookmarked, isTrue);
      expect(copy.pages.last.automaticBlank, isTrue);
      final a = copy.pages[0].objects.single, b = copy.pages[1].objects.single;
      expect(a.id, isNot('o1'));
      expect(b.id, isNot('o2'));
      expect(a.groupId, isNot('group'));
      expect(a.groupId, b.groupId);
      expect(a.crossPageId, isNot('cross'));
      expect(a.crossPageId, b.crossPageId);
      expect(a.assetId, asset.id);
      expect(copy.pages.first.background.assetId, asset.id);
      expect(store.assetReads, isEmpty);
      expect(store.assetWrites, isEmpty);
      expect((await repo.loadNotebook(note.id)).toJson(), before);
      await repo.saveNotebook(copy.copyWith(title: 'Edited copy'));
      expect(repo.catalogEntry(note.id)!.title, 'Original');
      await repo.close();
      final reopened = await LibraryRepository.openCatalog(store: store);
      expect((await reopened.loadNotebook(copy.id)).title, 'Edited copy');
      await reopened.close();
    },
  );

  test(
    'failed copy commit publishes no partial book and can be retried',
    () async {
      final store = MemoryKeyValueStore();
      final repo = await LibraryRepository.open(store: store);
      final source = await repo.createNotebook('Source');
      final keys = Set.of(await store.keys());
      store.failNextCommit = true;
      await expectLater(repo.copyNotebook(source.id), throwsStateError);
      expect(repo.catalogEntries, hasLength(1));
      expect(Set.of(await store.keys()), keys);
      expect(repo.hasUnsavedChanges, isFalse);
      final copy = await repo.copyNotebook(source.id);
      expect(repo.catalogEntries, hasLength(2));
      expect(copy.id, isNot(source.id));
      await repo.close();
    },
  );

  test('a trashed source cannot be copied', () async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    final source = await repo.createNotebook('Source');
    await repo.trashNotebooks([source.id]);
    await expectLater(repo.copyNotebook(source.id), throwsStateError);
    expect(repo.catalogEntries, hasLength(1));
    await repo.close();
  });
}
