import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/page_block_store.dart';

class _ObservedStore extends MemoryKeyValueStore
    implements BatchKeyValueReader {
  void Function(String key)? onRead;
  @override
  Future<Uint8List?> read(String key) {
    onRead?.call(key);
    return super.read(key);
  }

  @override
  Future<Map<String, Uint8List?>> readMany(Iterable<String> keys) async => {
    for (final key in keys) key: await read(key),
  };
}

void main() {
  test(
    'cold full restore never retains the superseded notebook model',
    () async {
      final raw = _ObservedStore();
      final now = DateTime.utc(2026, 11, 20);
      Future<PageBlockStore> openStore() => PageBlockStore.open(
        raw,
        snapshots: AutomaticSnapshotPolicy(
          interval: const Duration(minutes: 15),
          maxPerNotebook: 20,
        ),
        now: () => now,
      );
      final original = await LibraryRepository.open(store: await openStore());
      final folder = await original.createFolder('课堂');
      await original.saveNotebook(
        Notebook(
          id: 'n',
          title: '历史',
          pages: [NotePage(id: 'old')],
        ),
      );
      final historical = (await original.noteSnapshots('n')).single;
      final current = Notebook(
        id: 'n',
        title: '当前',
        folderId: folder.id,
        favorite: true,
        pinned: true,
        pages: [
          for (var page = 0; page < 24; page++)
            NotePage(
              id: 'current-$page',
              objects: [
                for (var stroke = 0; stroke < 300; stroke++)
                  NoteObject(
                    id: 'ink-$page-$stroke',
                    type: ObjectType.ink,
                    points: [
                      InkPoint(stroke.toDouble(), page.toDouble()),
                      InkPoint(stroke + 1.0, page + 2.0),
                    ],
                  ),
              ],
            ),
        ],
      );
      await original.saveNotebook(current);
      await original.close();
      final store = await openStore();
      final cold = await LibraryRepository.openCatalog(store: store);
      expect(cold.notebooks, isEmpty);
      var retainedOldPages = 0;
      raw.onRead = (_) {
        final loaded = cold.notebook('n');
        if (loaded?.title == '当前' && loaded!.pages.length > retainedOldPages) {
          retainedOldPages = loaded.pages.length;
        }
      };
      final result = await cold.restoreNoteSnapshot('n', historical.id);
      raw.onRead = null;
      expect(
        retainedOldPages,
        0,
        reason: 'protect old roots without retaining all old page models',
      );
      final restored = cold.notebook('n')!;
      expect(restored.title, '历史');
      expect(restored.pages.single.id, 'old');
      expect(restored.folderId, folder.id);
      expect(restored.favorite, isTrue);
      expect(restored.pinned, isTrue);
      final physical = decodeJsonMap(raw.records['catalog']!);
      expect(
        (physical['pages'] as Map).keys.where(
          (key) => (key as String).startsWith('page/n/'),
        ),
        ['page/n/old'],
      );
      await cold.undoNoteSnapshotRestore(result);
      expect(
        cold.notebook('n')!.pages.map((page) => page.id),
        current.pages.map((page) => page.id),
      );
      expect(cold.notebook('n')!.pages.last.objects, hasLength(300));
      expect((await cold.checkIntegrity()).isValid, isTrue);
      await cold.close();
    },
  );
}
