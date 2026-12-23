import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:idb_shim/idb_client_memory.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/indexed_db_key_value_store.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/page_block_store.dart';
import 'package:lightweight_notes/data/page_blocks.dart';
import 'package:lightweight_notes/platform/storage_io.dart';

class _FailingStore implements KeyValueStore {
  _FailingStore(this.delegate);
  final KeyValueStore delegate;
  bool fail = false;
  @override
  Future<Uint8List?> read(String key) => delegate.read(key);
  @override
  Future<List<String>> keys() => delegate.keys();
  @override
  Future<void> close() => delegate.close();
  @override
  Future<void> commit(
    Map<String, Uint8List> writes, {
    Set<String> deletes = const {},
  }) async {
    if (fail) {
      fail = false;
      throw StateError('Injected commit failure');
    }
    await delegate.commit(writes, deletes: deletes);
  }
}

void main() {
  for (final native in [true, false]) {
    test(
      '${native ? 'File' : 'IndexedDB'} legacy original capture is atomic and deduplicated',
      () async {
        final parent = await Directory(
          'build/tool-temp/verification/snapshot-store-review',
        ).create(recursive: true);
        final dir = await parent.createTemp(
          native ? 'native-media-' : 'idb-media-',
        );
        final factory = newIdbFactoryMemory();
        Future<KeyValueStore> backend() async => native
            ? FileKeyValueStore.open(dir)
            : IndexedDbKeyValueStore(
                await factory.open(
                  'legacy-media',
                  version: 1,
                  onUpgradeNeeded: (e) =>
                      e.database.createObjectStore('records'),
                ),
              );
        final legacy = await LibraryRepository.open(store: await backend());
        final original = Uint8List.fromList(
          List.generate(2000, (i) => i % 251),
        );
        final asset = await legacy.putAsset(original, filename: 'original.bin');
        await legacy.saveNotebook(
          Notebook(
            id: 'n',
            title: '旧笔记',
            pages: [
              NotePage(
                id: 'p',
                objects: [
                  NoteObject(
                    id: 'o',
                    type: ObjectType.image,
                    assetId: asset.id,
                  ),
                ],
              ),
              NotePage(id: 'q'),
            ],
          ),
        );
        await legacy.close();
        final raw = _FailingStore(await backend());
        final store = await PageBlockStore.open(
          raw,
          snapshots: AutomaticSnapshotPolicy(
            interval: const Duration(minutes: 15),
            maxPerNotebook: 20,
          ),
        );
        final repo = await LibraryRepository.open(store: store);
        expect((await raw.keys()).contains('asset/${asset.id}'), isTrue);
        raw.fail = true;
        await expectLater(repo.renameNotebook('n', '首次快照'), throwsStateError);
        expect(await repo.noteSnapshots('n'), isEmpty);
        expect(await raw.read('asset/${asset.id}'), original);
        expect(
          (await raw.keys()).where((k) => k.startsWith(PageBlockCodec.prefix)),
          isEmpty,
        );
        expect(decodeJsonMap((await raw.read('catalog'))!)['version'], 1);
        await repo.renameNotebook('n', '首次快照');
        final saved = (await repo.noteSnapshots('n')).single;
        expect((await raw.keys()).contains('asset/${asset.id}'), isFalse);
        expect(
          (await raw.keys()).where(
            (k) => k.startsWith('${PageBlockCodec.prefix}asset/'),
          ),
          hasLength(1),
        );
        expect(await repo.readAsset(asset.id), original);
        expect(
          await store.readNoteSnapshotAsset('n', saved.id, asset.id),
          original,
        );
        await repo.close();
        final reopened = await LibraryRepository.open(
          store: await PageBlockStore.open(await backend()),
        );
        expect(await reopened.readAsset(asset.id), original);
        expect(await reopened.noteSnapshots('n'), hasLength(1));
        await reopened.restoreNoteSnapshot('n', saved.id);
        expect(await reopened.readAsset(asset.id), original);
        expect((await reopened.checkIntegrity()).isValid, isTrue);
        await reopened.close();
      },
    );
  }
}
