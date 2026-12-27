import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/page_block_store.dart';

class _PausedPageStore extends MemoryKeyValueStore {
  final entered = Completer<void>(), released = Completer<void>();
  bool pause = false;
  String pauseKey = 'page/note/page-1';

  @override
  Future<Uint8List?> read(String key) async {
    if (pause && key == pauseKey) {
      pause = false;
      entered.complete();
      await released.future;
    }
    return super.read(key);
  }
}

Notebook _note({String? folderId, String? assetId}) => Notebook(
  id: 'note',
  title: '同步读取',
  folderId: folderId,
  pages: [
    NotePage(
      id: 'page-1',
      objects: [
        NoteObject(
          id: 'ink',
          type: ObjectType.ink,
          crossPageId: 'logical-ink',
          points: [
            const InkPoint(12, 14, time: 1, pressure: .7, tilt: .2),
            const InkPoint(18, 21, time: 2, pressure: .9, orientation: .4),
          ],
        ),
        if (assetId != null)
          NoteObject(id: 'image', type: ObjectType.image, assetId: assetId),
      ],
    ),
    NotePage(id: 'page-2', label: '第二页'),
    NotePage(id: 'page-3', automaticBlank: true),
  ],
);

void main() {
  test(
    'cold production store reads complete saved model without writes',
    () async {
      final raw = MemoryKeyValueStore();
      var repo = await LibraryRepository.open(
        store: await PageBlockStore.open(raw),
      );
      final root = await repo.createFolder('课程');
      final child = await repo.createFolder('线代', parentId: root.id);
      final asset = await repo.putAsset(
        Uint8List.fromList([1, 2, 3]),
        filename: '图.png',
      );
      await repo.putAsset(Uint8List.fromList([9]), filename: '无关.png');
      final original = _note(folderId: child.id, assetId: asset.id);
      await repo.saveNotebook(original);
      await repo.close();
      repo = await LibraryRepository.openCatalog(
        store: await PageBlockStore.open(raw),
      );
      addTearDown(repo.close);
      expect(repo.notebook(original.id), isNull);
      repo.lastError = '此前保存失败';
      final writes = raw.commitCount;
      final saved = repo.lastSaved;
      final read = (await repo.readCommittedSyncNote(
        'note',
        shouldContinue: () => true,
      ))!;
      expect(read.notebook.toJson(), original.toJson());
      expect(read.folders.map((f) => f.id), [root.id, child.id]);
      expect(read.assets.keys, [asset.id]);
      expect(read.notebook.pages.map((p) => p.id), [
        'page-1',
        'page-2',
        'page-3',
      ]);
      expect(read.notebook.pages.last.automaticBlank, isTrue);
      expect(repo.notebook(original.id), isNull);
      expect(raw.commitCount, writes);
      expect(repo.lastSaved, saved);
      expect(repo.lastError, '此前保存失败');
      expect(repo.isSaving, isFalse);
      expect(() => read.assets.clear(), throwsUnsupportedError);
      expect(() => read.folders.clear(), throwsUnsupportedError);
    },
  );

  test(
    'attachments are verified, scoped and independent of caller buffers',
    () async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      addTearDown(repo.close);
      final asset = await repo.putAsset(
        Uint8List.fromList([1, 2, 3]),
        filename: '图.png',
      );
      await repo.saveNotebook(_note(assetId: asset.id));
      final read = (await repo.readCommittedSyncNote(
        'note',
        shouldContinue: () => true,
      ))!;
      final bytes = (await repo.readSyncAttachment(
        read,
        asset.id,
        shouldContinue: () => true,
      ))!;
      expect(bytes, [1, 2, 3]);
      bytes[0] = 7;
      expect(
        await repo.readSyncAttachment(
          read,
          asset.id,
          shouldContinue: () => true,
        ),
        [1, 2, 3],
      );
      await expectLater(
        repo.readSyncAttachment(read, 'other', shouldContinue: () => true),
        throwsArgumentError,
      );
    },
  );

  test(
    'save invalidates attachment acquisition from the old checkpoint',
    () async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      addTearDown(repo.close);
      final asset = await repo.putAsset(
        Uint8List.fromList([1]),
        filename: '图.png',
      );
      await repo.saveNotebook(_note(assetId: asset.id));
      final read = (await repo.readCommittedSyncNote(
        'note',
        shouldContinue: () => true,
      ))!;
      await repo.renameNotebook('note', '新标题');
      expect(
        await repo.readSyncAttachment(
          read,
          asset.id,
          shouldContinue: () => true,
        ),
        isNull,
      );
      expect(read.notebook.title, '同步读取');
    },
  );

  test(
    'a save during a cold read discards the mixed-generation candidate',
    () async {
      final raw = _PausedPageStore();
      final writer = await LibraryRepository.open(store: raw);
      await writer.saveNotebook(_note());
      await writer.close();
      final repo = await LibraryRepository.openCatalog(store: raw);
      addTearDown(repo.close);
      raw.pause = true;
      final pending = repo.readCommittedSyncNote(
        'note',
        shouldContinue: () => true,
      );
      await raw.entered.future;
      await repo.renameNotebook('note', '读取中修改');
      raw.released.complete();
      expect(await pending, isNull);
      expect(repo.catalogEntry('note')!.title, '读取中修改');
    },
  );

  test('external commits cannot publish a mixed-generation read', () async {
    final raw = _PausedPageStore();
    final writer = await LibraryRepository.open(store: raw);
    addTearDown(writer.close);
    await writer.saveNotebook(_note());
    final reader = await LibraryRepository.openCatalog(store: raw);
    addTearDown(reader.close);
    raw.pause = true;
    final pending = reader.readCommittedSyncNote(
      'note',
      shouldContinue: () => true,
    );
    final rejected = expectLater(
      pending,
      throwsA(isA<StoreConflictException>()),
    );
    await raw.entered.future;
    await writer.renameNotebook('note', '另一个实例修改');
    raw.released.complete();
    await rejected;
    expect(reader.notebook('note'), isNull);
  });

  test('replacement restore invalidates an earlier attachment read', () async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    addTearDown(repo.close);
    final asset = await repo.putAsset(
      Uint8List.fromList([1]),
      filename: '图.png',
    );
    await repo.saveNotebook(_note(assetId: asset.id));
    final backup = await repo.exportBackup();
    final read = (await repo.readCommittedSyncNote(
      'note',
      shouldContinue: () => true,
    ))!;
    await repo.restoreBackup(backup, replace: true);
    expect(repo.restoreEpoch, greaterThan(read.restoreEpoch));
    expect(
      await repo.readSyncAttachment(read, asset.id, shouldContinue: () => true),
      isNull,
    );
  });

  test(
    'cancellation and missing notebooks do not create empty snapshots',
    () async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      addTearDown(repo.close);
      expect(
        await repo.readCommittedSyncNote(
          'missing',
          shouldContinue: () => false,
        ),
        isNull,
      );
      await expectLater(
        repo.readCommittedSyncNote('missing', shouldContinue: () => true),
        throwsFormatException,
      );
    },
  );

  test('checkpoint cannot be reused against another repository', () async {
    final first = await LibraryRepository.open(store: MemoryKeyValueStore());
    final second = await LibraryRepository.open(store: MemoryKeyValueStore());
    addTearDown(first.close);
    addTearDown(second.close);
    final asset = await first.putAsset(
      Uint8List.fromList([1]),
      filename: '图.png',
    );
    await first.saveNotebook(_note(assetId: asset.id));
    final read = (await first.readCommittedSyncNote(
      'note',
      shouldContinue: () => true,
    ))!;
    await expectLater(
      second.readSyncAttachment(read, asset.id, shouldContinue: () => true),
      throwsArgumentError,
    );
  });

  test('corrupt or missing attachment bytes are rejected', () async {
    final raw = MemoryKeyValueStore();
    final repo = await LibraryRepository.open(store: raw);
    addTearDown(repo.close);
    final asset = await repo.putAsset(
      Uint8List.fromList([1, 2]),
      filename: '图.png',
    );
    await repo.saveNotebook(_note(assetId: asset.id));
    final read = (await repo.readCommittedSyncNote(
      'note',
      shouldContinue: () => true,
    ))!;
    raw.records['asset/${asset.id}'] = Uint8List.fromList([3, 4]);
    await expectLater(
      repo.readSyncAttachment(read, asset.id, shouldContinue: () => true),
      throwsFormatException,
    );
    raw.records.remove('asset/${asset.id}');
    await expectLater(
      repo.readSyncAttachment(read, asset.id, shouldContinue: () => true),
      throwsFormatException,
    );
  });

  test(
    'large attachment projection retains fully validated owned content',
    () async {
      final raw = MemoryKeyValueStore();
      final repo = await LibraryRepository.open(store: raw);
      addTearDown(repo.close);
      final bytes = Uint8List.fromList(
        List.generate(64 * 1024, (i) => i % 251),
      );
      final asset = await repo.putAsset(bytes, filename: '大图.png');
      await repo.saveNotebook(_note(assetId: asset.id));
      final read = (await repo.readCommittedSyncNote(
        'note',
        shouldContinue: () => true,
      ))!;
      final writes = raw.commitCount;
      final projection = (await repo.readSyncProjection(
        read,
        shouldContinue: () => true,
      ))!;
      expect(projection.noteId, 'note');
      expect(projection.attachments[asset.id], bytes);
      expect(
        projection.toSnapshot().notebooks.single.toJson(),
        read.notebook.toJson(),
      );
      expect(raw.commitCount, writes);
      expect(
        () => projection.attachments[asset.id]![0] = 0,
        throwsUnsupportedError,
      );
    },
  );

  test(
    'same-length corrupt attachment cannot leave projection validation',
    () async {
      final raw = MemoryKeyValueStore();
      final repo = await LibraryRepository.open(store: raw);
      addTearDown(repo.close);
      final asset = await repo.putAsset(
        Uint8List(64 * 1024),
        filename: '坏图.png',
      );
      await repo.saveNotebook(_note(assetId: asset.id));
      final read = (await repo.readCommittedSyncNote(
        'note',
        shouldContinue: () => true,
      ))!;
      raw.records['asset/${asset.id}'] = Uint8List(64 * 1024)..[0] = 1;
      await expectLater(
        repo.readSyncProjection(read, shouldContinue: () => true),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            contains('同步读取'),
          ),
        ),
      );
      await expectLater(
        repo.readSyncAttachment(read, asset.id, shouldContinue: () => true),
        throwsFormatException,
      );
    },
  );

  test('cancellation during projection attachment acquisition returns no candidate', () async {
    final raw = _PausedPageStore();
    final repo = await LibraryRepository.open(store: raw);
    addTearDown(repo.close);
    final asset = await repo.putAsset(Uint8List(64 * 1024), filename: '图.png');
    await repo.saveNotebook(_note(assetId: asset.id));
    final read = (await repo.readCommittedSyncNote(
      'note',
      shouldContinue: () => true,
    ))!;
    var continueReading = true;
    raw.pauseKey = 'asset/${asset.id}';
    raw.pause = true;
    final pending = repo.readSyncProjection(
      read,
      shouldContinue: () => continueReading,
    );
    await raw.entered.future;
    continueReading = false;
    raw.released.complete();
    expect(await pending, isNull);
    expect(
      await repo.readSyncProjection(read, shouldContinue: () => false),
      isNull,
    );
    expect(
      await repo.readSyncProjection(read, shouldContinue: () => true),
      isNotNull,
    );
  });

  test(
    'a save during projection acquisition discards its old checkpoint',
    () async {
      final raw = _PausedPageStore();
      final repo = await LibraryRepository.open(store: raw);
      addTearDown(repo.close);
      final asset = await repo.putAsset(
        Uint8List(64 * 1024),
        filename: '图.png',
      );
      await repo.saveNotebook(_note(assetId: asset.id));
      final read = (await repo.readCommittedSyncNote(
        'note',
        shouldContinue: () => true,
      ))!;
      raw.pauseKey = 'asset/${asset.id}';
      raw.pause = true;
      final pending = repo.readSyncProjection(read, shouldContinue: () => true);
      await raw.entered.future;
      await repo.renameNotebook('note', '新标题');
      raw.released.complete();
      expect(await pending, isNull);
      expect(repo.catalogEntry('note')!.title, '新标题');
    },
  );
}
