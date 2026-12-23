import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/experiments/chunked_key_value_store.dart';
import 'package:lightweight_notes/platform/storage_io.dart';

Object? logical(Object? value) {
  if (value is Map) {
    return {
      for (final e in value.entries)
        if (e.key != 'id' && e.key != 'assetId') e.key: logical(e.value),
    };
  }
  if (value is List) return value.map(logical).toList();
  return value;
}

void main() {
  late Directory dir;
  setUp(() async {
    await Directory('build').create(recursive: true);
    dir = await Directory('build').createTemp('chunk-repository-');
  });
  tearDown(() async => dir.delete(recursive: true));
  Future<Notebook> seed() async {
    final repo = await LibraryRepository.open(
      store: await FileKeyValueStore.open(dir),
    );
    final asset = await repo.putAsset(
      Uint8List.fromList([1, 3, 7, 9]),
      filename: 'synthetic.png',
      mimeType: 'image/png',
    );
    final note = Notebook(
      id: 'chunk_note',
      title: '合成笔记',
      pages: [
        NotePage(
          id: 'p1',
          objects: [
            NoteObject(
              id: 'ink',
              type: ObjectType.ink,
              // A settled stroke has already passed the compaction check.
              inkCompacted: true,
              points: [
                for (var i = 0; i < 200; i++)
                  InkPoint(
                    i + .125,
                    i * .375,
                    pressure: .333333333,
                    time: i + .25,
                  ),
              ],
            ),
            NoteObject(id: 'image', type: ObjectType.image, assetId: asset.id),
          ],
        ),
        NotePage(
          id: 'p2',
          objects: [NoteObject(id: 'text', type: ObjectType.text, text: '未改页')],
        ),
      ],
    );
    await repo.saveNotebook(note);
    await repo.close();
    return note;
  }

  Future<LibraryRepository> openChunk() async => LibraryRepository.open(
    store: await ChunkedKeyValueStore.open(
      await FileKeyValueStore.open(dir),
      enableExperimentalWrites: true,
      chunkBytes: 64,
    ),
  );

  test('real repository edits chunked pages, preserves raw page, archives logical bytes', () async {
    final original = await seed();
    final raw = await FileKeyValueStore.open(dir);
    final untouched = await raw.read('page/chunk_note/p2');
    await raw.close();
    final repo = await openChunk();
    final current = repo.notebook(original.id)!;
    final edited = current.copyWith(
      pages: [current.pages[0].copyWith(width: 901), current.pages[1]],
    );
    await repo.saveNotebook(edited);
    expect((await repo.checkIntegrity()).errors, isEmpty);
    final physical = await FileKeyValueStore.open(dir);
    // Pointer identity determines changed pages; the unedited logical page remains valid.
    expect(await repo.store.read('page/chunk_note/p2'), untouched);
    expect(await physical.read('page/chunk_note/p2'), untouched);
    await expectLater(
      LibraryRepository.open(store: physical),
      throwsFormatException,
    );
    await physical.close();
    final bytes = await repo.exportNative(edited.id);
    final restored = await LibraryRepository.open(store: MemoryKeyValueStore());
    final imported = await restored.importNative(bytes);
    // Native import deliberately remaps identity fields, not geometry or content.
    expect(
      logical(imported.pages.map((p) => p.toJson()).toList()),
      logical(edited.pages.map((p) => p.toJson()).toList()),
    );
    expect(
      await restored.readAsset(imported.pages.first.objects.last.assetId!),
      Uint8List.fromList([1, 3, 7, 9]),
    );
    await repo.close();
    final reopened = await openChunk();
    expect(reopened.notebook(edited.id)!.toJson(), edited.toJson());
    await reopened.close();
    await restored.close();
  });

  test(
    'two real repositories cannot overwrite winning chunk transaction',
    () async {
      final note = await seed();
      final first = await openChunk();
      final stale = await openChunk();
      final winner = first
          .notebook(note.id)!
          .copyWith(
            title: 'winner',
            pages: [note.pages.first.copyWith(width: 1001), note.pages.last],
          );
      await first.saveNotebook(winner);
      await expectLater(
        stale.saveNotebook(note.copyWith(title: 'stale')),
        throwsA(isA<StoreConflictException>()),
      );
      final reopened = await openChunk();
      expect(reopened.notebook(note.id)!.toJson(), winner.toJson());
      final recovery = await stale.exportNotebookSnapshot(
        note.copyWith(title: 'unsaved rescue'),
      );
      final dest = await LibraryRepository.open(store: MemoryKeyValueStore());
      expect((await dest.importNative(recovery)).title, 'unsaved rescue');
      await reopened.close();
      await first.close();
      // The failed save remains a close blocker; keep the temporary failed instance untouched.
      await stale.store.close();
      await dest.close();
    },
  );

  test(
    'failed multi-page publication leaves old raw repository readable',
    () async {
      final note = await seed();
      final repo = await openChunk();
      await Directory('${dir.path}/index.json.pending').create();
      await expectLater(
        repo.saveNotebook(
          note.copyWith(
            pages: [for (final p in note.pages) p.copyWith(width: 999)],
          ),
        ),
        throwsA(isA<FileSystemException>()),
      );
      final old = await LibraryRepository.open(
        store: await FileKeyValueStore.open(dir),
      );
      expect(old.notebook(note.id)!.toJson(), note.toJson());
      await old.close();
      await repo.store.close();
    },
  );
}
