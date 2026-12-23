import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:idb_shim/idb_client_memory.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/opt_in_indexeddb_snapshot_store.dart';
import 'package:lightweight_notes/experiments/chunked_key_value_store.dart';

Future<Database> database(IdbFactory factory) => factory.open(
  'chunk-composition',
  version: 1,
  onUpgradeNeeded: (event) => event.database.createObjectStore('records'),
);
Future<OptInIndexedDbSnapshotStore> snapshot(IdbFactory factory) async =>
    OptInIndexedDbSnapshotStore.open(await database(factory));
Future<LibraryRepository> chunkRepo(IdbFactory factory) async =>
    LibraryRepository.open(
      store: await ChunkedKeyValueStore.open(
        await snapshot(factory),
        enableExperimentalWrites: true,
        chunkBytes: 64,
      ),
    );
void main() {
  test('actual IndexedDB transaction adapter composes snapshots, chunks and logical archives', () async {
    final factory = newIdbFactoryMemory();
    final initial = await LibraryRepository.open(
      store: await snapshot(factory),
    );
    final asset = await initial.putAsset(
      Uint8List.fromList([2, 4, 6, 8]),
      filename: 'synthetic.pdf',
      mimeType: 'application/pdf',
    );
    final note = Notebook(
      id: 'composed',
      title: 'initial',
      pages: [
        NotePage(
          id: 'first',
          background: PageBackground(
            kind: BackgroundKind.pdf,
            assetId: asset.id,
          ),
          objects: [
            NoteObject(
              id: 'ink',
              type: ObjectType.ink,
              points: [
                for (var i = 0; i < 100; i++)
                  InkPoint(i + .125, i + .875, pressure: .625),
              ],
            ),
          ],
        ),
        NotePage(
          id: 'second',
          objects: [
            NoteObject(id: 'text', type: ObjectType.text, text: 'exact'),
          ],
        ),
      ],
    );
    await initial.saveNotebook(note);
    await initial.close();
    final winner = await chunkRepo(factory);
    final stale = await chunkRepo(factory);
    final edited = winner
        .notebook(note.id)!
        .copyWith(
          title: 'winner',
          pages: [for (final p in note.pages) p.copyWith(width: 777)],
        );
    await winner.saveNotebook(edited);
    await expectLater(
      stale.saveNotebook(note.copyWith(title: 'stale')),
      throwsA(isA<StoreConflictException>()),
    );
    expect((await winner.checkIntegrity()).errors, isEmpty);
    final reopened = await chunkRepo(factory);
    expect(reopened.notebook(note.id)!.toJson(), edited.toJson());
    final archive = await stale.exportNotebookSnapshot(
      note.copyWith(title: 'rescued'),
    );
    final dest = await LibraryRepository.open(store: MemoryKeyValueStore());
    final recovered = await dest.importNative(archive);
    expect(recovered.title, 'rescued');
    expect(
      await dest.readAsset(recovered.pages.first.background.assetId!),
      Uint8List.fromList([2, 4, 6, 8]),
    );
    expect(
      recovered.pages.first.objects.first.points
          .map((p) => p.toJson())
          .toList(),
      note.pages.first.objects.first.points.map((p) => p.toJson()).toList(),
    );
    await winner.close();
    await reopened.close();
    await stale.store.close();
    await dest.close();
  });
}
