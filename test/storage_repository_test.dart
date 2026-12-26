import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';

void main() {
  late MemoryKeyValueStore store;
  late LibraryRepository repository;
  setUp(() async {
    store = MemoryKeyValueStore();
    repository = await LibraryRepository.open(store: store);
  });

  test(
    'nested folders reject cycles and moving to nonexistent folders',
    () async {
      final root = await repository.createFolder('课程');
      final child = await repository.createFolder('数学', parentId: root.id);
      final deep = await repository.createFolder('积分', parentId: child.id);
      final note = await repository.createNotebook('习题', folderId: deep.id);
      await expectLater(
        repository.moveFolder(root.id, deep.id),
        throwsFormatException,
      );
      await expectLater(
        repository.moveNotebooks([note.id], 'missing'),
        throwsFormatException,
      );
      expect(repository.folder(root.id)!.parentId, isNull);
      expect(repository.notebook(note.id)!.folderId, deep.id);
    },
  );

  test(
    'overlapping roots preserve hierarchy and deletion groups after reopening',
    () async {
      final child = await repository.createFolder('章节');
      final parent = await repository.createFolder('课程');
      final sibling = await repository.createFolder('复习', parentId: parent.id);
      await repository.moveFolder(child.id, parent.id);
      final note = await repository.createNotebook('习题', folderId: child.id);
      final selected = [child.id, parent.id, child.id];
      expect(repository.folderSubtreeIds(selected), {
        parent.id,
        child.id,
        sibling.id,
      });
      final before = store.commitCount;
      await repository.moveFolder(child.id, parent.id);
      await repository.renameFolder(child.id, ' 章节 ');
      await repository.moveNotebooks([note.id], child.id);
      await repository.renameNotebook(note.id, '习题');
      await repository.setPinned(note.id, false);
      expect(store.commitCount, before);
      await repository.trashLibraryItems(folderIds: selected);
      final deletedAt = repository.catalogEntry(note.id)!.deletedAt;
      expect(deletedAt, isNotNull);
      await repository.trashNotebooks([note.id]);
      await repository.trashFolder(parent.id);
      expect(store.commitCount, before + 1);
      final cold = await LibraryRepository.openCatalog(store: store);
      addTearDown(cold.close);
      expect(cold.catalogEntry(note.id)!.deletedAt, deletedAt);
      await cold.restoreLibraryItems(folderIds: selected);
      expect(cold.folder(child.id)!.parentId, parent.id);
      expect(cold.folder(sibling.id)!.deletedAt, isNull);
      expect(cold.catalogEntry(note.id)!.deletedAt, isNull);
      expect(cold.catalogEntry(note.id)!.folderId, child.id);
      expect(cold.notebooks, isEmpty);
      expect(store.commitCount, before + 2);
    },
  );

  test('trash subtree restores only the same deletion operation', () async {
    final root = await repository.createFolder('课程');
    final child = await repository.createFolder('数学', parentId: root.id);
    final olderTrash = await repository.createNotebook(
      '已删除',
      folderId: child.id,
    );
    final active = await repository.createNotebook('在读', folderId: child.id);
    await repository.trashNotebooks([olderTrash.id]);
    await Future<void>.delayed(const Duration(milliseconds: 2));
    await repository.trashFolder(root.id);
    expect(repository.notebooks.every((n) => n.deletedAt != null), isTrue);
    await repository.restoreFolder(root.id);
    expect(repository.notebook(active.id)!.deletedAt, isNull);
    expect(repository.notebook(olderTrash.id)!.deletedAt, isNotNull);
    expect(repository.folder(child.id)!.deletedAt, isNull);
  });

  test(
    'failed commit does not publish partial edit and next save still works',
    () async {
      final note = await repository.createNotebook('原内容');
      store.failNextCommit = true;
      await expectLater(
        repository.saveNotebook(note.copyWith(title: '写入失败')),
        throwsStateError,
      );
      expect(repository.notebook(note.id)!.title, '原内容');
      expect(repository.lastError, isNotNull);
      final reopened = await LibraryRepository.open(store: store);
      expect(reopened.notebook(note.id)!.title, '原内容');
      await repository.saveNotebook(note.copyWith(title: '可再次写入'));
      expect(repository.notebook(note.id)!.title, '可再次写入');
    },
  );

  test(
    'committing one changed page does not rewrite other pages or assets',
    () async {
      final asset = await repository.putAsset(
        Uint8List(128000),
        filename: 'original.bin',
      );
      final pages = List.generate(
        80,
        (i) => NotePage(
          id: 'page_$i',
          objects: [
            NoteObject(
              id: 'text_$i',
              type: ObjectType.text,
              text: 'Long page $i ' * 100,
            ),
          ],
        ),
      );
      final note = Notebook(id: 'book', title: '大笔记', pages: pages);
      await repository.saveNotebook(note);
      final previousBytes = store.bytesWritten;
      await repository.saveNotebook(
        note.copyWith(
          pages: [
            pages.first.copyWith(label: 'changed'),
            ...pages.skip(1),
          ],
        ),
      );
      final changeBytes = store.bytesWritten - previousBytes;
      expect(changeBytes, lessThan(10000));
      expect((await repository.readAsset(asset.id))!.length, 128000);
      final reopened = await LibraryRepository.open(store: store);
      expect(reopened.notebook('book')!.pages.length, 80);
      expect(reopened.notebook('book')!.pages.first.label, 'changed');
    },
  );

  test(
    'content identical assets deduplicate and verify original bytes',
    () async {
      final bytes = Uint8List.fromList([1, 2, 3, 4, 5]);
      final a = await repository.putAsset(
        bytes,
        filename: 'first.png',
        mimeType: 'image/png',
      );
      final b = await repository.putAsset(
        bytes,
        filename: 'copy.png',
        mimeType: 'image/png',
      );
      expect(a.id, b.id);
      expect(repository.assets.length, 1);
      expect(await repository.readAsset(a.id), orderedEquals(bytes));
      store.records['asset/${a.id}'] = Uint8List.fromList([6, 7]);
      await expectLater(repository.readAsset(a.id), throwsFormatException);
    },
  );

  test(
    'search, favorites, recents, pinned sorting and folder search persist',
    () async {
      final folder = await repository.createFolder('数学课程');
      final a = await repository.createNotebook('积分', folderId: folder.id);
      final b = await repository.createNotebook('代数', folderId: folder.id);
      await repository.setFavorite(a.id, true);
      await repository.setPinned(b.id, true);
      await repository.markOpened(a.id);
      expect(
        repository.queryNotebooks(query: '积', allFolders: true).single.id,
        a.id,
      );
      expect(
        repository
            .queryNotebooks(allFolders: true, favoritesOnly: true)
            .single
            .id,
        a.id,
      );
      expect(repository.queryNotebooks(allFolders: true).first.id, b.id);
      expect(
        repository.queryFolders(query: '数学', allFolders: true).single.id,
        folder.id,
      );
      final reopened = await LibraryRepository.open(store: store);
      expect(reopened.recent[a.id], isNotNull);
      expect(reopened.notebook(a.id)!.favorite, isTrue);
    },
  );

  test(
    'restoring a note from a deleted folder places it in the root',
    () async {
      final folder = await repository.createFolder('Delete me');
      final note = await repository.createNotebook(
        'Keep me',
        folderId: folder.id,
      );
      await repository.trashFolder(folder.id);
      await repository.restoreNotebooks([note.id]);
      expect(repository.notebook(note.id)!.folderId, isNull);
      await repository.emptyTrash();
      expect(repository.notebook(note.id), isNotNull);
      expect(repository.folder(folder.id), isNull);
    },
  );

  test(
    'malformed typed settings are rejected without corrupting UI state',
    () async {
      await repository.saveSettings({'smartErase': true, 'snapStep': 15});
      await expectLater(
        repository.saveSettings({'smartErase': 'yes'}),
        throwsFormatException,
      );
      await expectLater(
        repository.saveSettings({'snapStep': 17}),
        throwsFormatException,
      );
      await expectLater(
        repository.saveSettings({
          'brushPresets': [42],
        }),
        throwsFormatException,
      );
      expect(repository.settings['smartErase'], isTrue);
      expect(repository.settings['snapStep'], 15);
    },
  );

  test('concurrent save requests commit in submission order', () async {
    final note = await repository.createNotebook('A');
    await Future.wait([
      repository.saveNotebook(note.copyWith(title: 'B')),
      repository.saveNotebook(note.copyWith(title: 'C')),
      repository.saveNotebook(note.copyWith(title: 'D')),
    ]);
    final reopened = await LibraryRepository.open(store: store);
    expect(reopened.notebook(note.id)!.title, 'D');
  });

  test(
    'mixed batch move keeps selected subtrees intact and fails atomically',
    () async {
      final root = await repository.createFolder('Root');
      final child = await repository.createFolder('Child', parentId: root.id);
      final target = await repository.createFolder('Target');
      final nested = await repository.createNotebook(
        'Nested',
        folderId: child.id,
      );
      final loose = await repository.createNotebook('Loose');
      final count = store.commitCount;
      await repository.moveLibraryItems(
        folderIds: [root.id, child.id],
        noteIds: [nested.id, loose.id],
        targetFolderId: target.id,
      );
      expect(store.commitCount, count + 1);
      expect(repository.folder(root.id)!.parentId, target.id);
      expect(repository.folder(child.id)!.parentId, root.id);
      expect(repository.notebook(nested.id)!.folderId, child.id);
      expect(repository.notebook(loose.id)!.folderId, target.id);
      await expectLater(
        repository.moveLibraryItems(
          folderIds: [root.id],
          noteIds: [loose.id],
          targetFolderId: child.id,
        ),
        throwsFormatException,
      );
      expect(store.commitCount, count + 1);
      store.failNextCommit = true;
      await expectLater(
        repository.moveLibraryItems(folderIds: [root.id], noteIds: [loose.id]),
        throwsStateError,
      );
      expect(repository.folder(root.id)!.parentId, target.id);
      expect(repository.notebook(loose.id)!.folderId, target.id);
    },
  );

  test(
    'mixed restore respects old trash unless the child is explicitly selected',
    () async {
      final root = await repository.createFolder('Root');
      final selected = await repository.createFolder(
        'Old selected',
        parentId: root.id,
      );
      final unselected = await repository.createFolder(
        'Old unselected',
        parentId: root.id,
      );
      final a = await repository.createNotebook('A', folderId: selected.id);
      final b = await repository.createNotebook('B', folderId: unselected.id);
      final c = await repository.createNotebook('C', folderId: root.id);
      await repository.trashLibraryItems(
        folderIds: [selected.id, unselected.id],
      );
      await repository.trashLibraryItems(folderIds: [root.id]);
      final count = store.commitCount;
      await repository.restoreLibraryItems(folderIds: [root.id, selected.id]);
      expect(store.commitCount, count + 1);
      expect(repository.folder(selected.id)!.parentId, root.id);
      expect(repository.folder(selected.id)!.deletedAt, isNull);
      expect(repository.notebook(a.id)!.deletedAt, isNull);
      expect(repository.notebook(c.id)!.deletedAt, isNull);
      expect(repository.folder(unselected.id)!.deletedAt, isNotNull);
      expect(repository.notebook(b.id)!.deletedAt, isNotNull);
    },
  );

  test(
    'backup excludes orphans and empty trash only removes exclusive resources',
    () async {
      final shared = await repository.putAsset(
        Uint8List.fromList([1]),
        filename: 'shared',
      );
      final exclusive = await repository.putAsset(
        Uint8List.fromList([2]),
        filename: 'exclusive',
      );
      final pending = await repository.putAsset(
        Uint8List.fromList([3]),
        filename: 'pending',
      );
      Notebook note(String id, List<AssetRecord> resources) => Notebook(
        id: id,
        title: id,
        pages: [
          NotePage(
            id: 'page_$id',
            objects: [
              for (final resource in resources)
                NoteObject(
                  id: 'object_${id}_${resource.id}',
                  type: ObjectType.image,
                  assetId: resource.id,
                ),
            ],
          ),
        ],
      );
      await repository.saveNotebook(note('keep', [shared]));
      await repository.saveNotebook(note('delete', [shared, exclusive]));
      final snapshot = repository.archiveCodec
          .decode(await repository.exportBackup())
          .snapshot;
      expect(snapshot.assets.keys.toSet(), {shared.id, exclusive.id});
      await repository.trashNotebooks(['delete']);
      await repository.emptyTrash();
      expect(await repository.readAsset(exclusive.id), isNull);
      expect(await repository.readAsset(shared.id), isNotNull);
      expect(await repository.readAsset(pending.id), isNotNull);
      expect(
        await repository.collectUnusedAssets(retainedAssetIds: [pending.id]),
        0,
      );
      expect(await repository.collectUnusedAssets(), 1);
      expect(repository.assets.keys, [shared.id]);
    },
  );

  test('restore epoch rejects stale editors and recovered backup retains original resources after GC', () async {
    final originalAsset = await repository.putAsset(
      Uint8List.fromList([5, 6]),
      filename: 'original',
    );
    final original = Notebook(
      id: 'original',
      title: 'Original',
      pages: [
        NotePage(
          id: 'page',
          objects: [
            NoteObject(
              id: 'image',
              type: ObjectType.image,
              assetId: originalAsset.id,
            ),
          ],
        ),
      ],
    );
    await repository.saveNotebook(original);
    final epoch = repository.restoreEpoch;
    final other = await LibraryRepository.open(store: MemoryKeyValueStore());
    await other.createNotebook('Incoming');
    final archive = await other.exportBackup();
    store.failNextCommit = true;
    await expectLater(
      repository.restoreBackup(archive, replace: true),
      throwsStateError,
    );
    expect(repository.restoreEpoch, epoch);
    await repository.restoreBackup(archive, replace: true);
    expect(repository.restoreEpoch, epoch + 1);
    await expectLater(
      repository.saveNotebook(original, expectedRestoreEpoch: epoch),
      throwsStateError,
    );
    expect(repository.notebook(original.id), isNull);
    await repository.collectUnusedAssets();
    await repository.restorePreviousBackup();
    expect(repository.restoreEpoch, epoch + 2);
    expect(repository.notebook(original.id), isNotNull);
    expect(await repository.readAsset(originalAsset.id), orderedEquals([5, 6]));
    final beforeMerge = repository.restoreEpoch;
    await repository.restoreBackup(archive);
    expect(repository.restoreEpoch, beforeMerge);
    await other.close();
  });
}
