import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/page_block_store.dart';

Notebook imageNote(
  String noteId,
  String pageId,
  String objectId,
  String assetId,
) => Notebook(
  id: noteId,
  title: 'asset collision fixture',
  pages: [
    NotePage(
      id: pageId,
      objects: [
        NoteObject(id: objectId, type: ObjectType.image, assetId: assetId),
      ],
    ),
  ],
);

void main() {
  test('review: importing an allowed reused asset ID must not overwrite snapshot-only original', () async {
    final raw = MemoryKeyValueStore();
    final store = await PageBlockStore.open(
      raw,
      snapshots: AutomaticSnapshotPolicy(interval: const Duration(minutes: 15)),
      now: () => DateTime.utc(2026, 11, 15, 12),
    );
    final repo = await LibraryRepository.open(store: store);
    final oldBytes = Uint8List.fromList([1, 2, 3]);
    final original = await repo.putAsset(oldBytes, filename: 'original.bin');
    await repo.saveNotebook(imageNote('n', 'p', 'o', original.id));
    final saved = (await repo.noteSnapshots('n')).single;
    await repo.saveNotebook(
      repo.notebook('n')!.copyWith(pages: [NotePage(id: 'p')]),
    );
    await repo.collectUnusedAssets();
    expect(repo.assets.containsKey(original.id), isFalse);
    expect(
      await store.readNoteSnapshotAsset('n', saved.id, original.id),
      oldBytes,
    );

    // Asset IDs are independently validated from asset.sha256 by the supported
    // exchange format. No corrupt archive or backing-store mutation is needed.
    final incomingBytes = Uint8List.fromList([7, 8, 9]);
    final incomingAsset = AssetRecord(
      id: original.id,
      filename: 'incoming.bin',
      mimeType: 'application/octet-stream',
      size: incomingBytes.length,
      sha256: await contentDigest(incomingBytes),
    );
    final archive = repo.archiveCodec.encode(
      LibrarySnapshot(
        notebooks: [imageNote('incoming', 'ip', 'io', incomingAsset.id)],
        folders: [],
        settings: {},
        assets: {incomingAsset.id: incomingAsset},
        assetBytes: {incomingAsset.id: incomingBytes},
      ),
      backup: false,
    );
    await repo.importNative(archive);
    expect(
      await store.readNoteSnapshotAsset('n', saved.id, original.id),
      oldBytes,
      reason: 'successful merge import must preserve the immutable original owned by history',
    );
    await repo.restoreNoteSnapshot('n', saved.id);
    final restoredId = repo.notebook('n')!.pages.single.objects.single.assetId!;
    expect(await repo.readAsset(restoredId), oldBytes);
    expect(await repo.readAsset(original.id), incomingBytes);
  });

  test('review: replacing backup must not overwrite originals owned by retained same-note history', () async {
    final raw = MemoryKeyValueStore();
    final store = await PageBlockStore.open(
      raw,
      snapshots: AutomaticSnapshotPolicy(interval: const Duration(minutes: 15)),
      now: () => DateTime.utc(2026, 11, 15, 12),
    );
    final repo = await LibraryRepository.open(store: store);
    final oldBytes = Uint8List.fromList([1, 2, 3]);
    final original = await repo.putAsset(oldBytes, filename: 'original.bin');
    await repo.saveNotebook(imageNote('n', 'p', 'o', original.id));
    final saved = (await repo.noteSnapshots('n')).single;
    final incomingBytes = Uint8List.fromList([7, 8, 9]);
    final incomingAsset = AssetRecord(
      id: original.id,
      filename: 'replacement.bin',
      mimeType: 'application/octet-stream',
      size: incomingBytes.length,
      sha256: await contentDigest(incomingBytes),
    );
    final backup = repo.archiveCodec.encode(
      LibrarySnapshot(
        notebooks: [imageNote('n', 'p', 'o', original.id)],
        folders: [],
        settings: {},
        assets: {incomingAsset.id: incomingAsset},
        assetBytes: {incomingAsset.id: incomingBytes},
      ),
      backup: true,
    );
    await repo.restoreBackup(backup, replace: true);
    expect(
      (await repo.noteSnapshots('n')).map((s) => s.id),
      contains(saved.id),
    );
    await repo.restoreNoteSnapshot('n', saved.id);
    final protected = (await repo.noteSnapshots('n')).first;
    expect(
      await store.readNoteSnapshotAsset('n', protected.id, original.id),
      incomingBytes,
      reason: 'same object and resource IDs with different content still protect the pre-restore image',
    );
    final restoredId = repo.notebook('n')!.pages.single.objects.single.assetId!;
    expect(await repo.readAsset(restoredId), oldBytes);
    expect(await repo.readAsset(original.id), incomingBytes);
  });
}
