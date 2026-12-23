import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/page_block_store.dart';
import 'package:lightweight_notes/data/page_blocks.dart';

class _ReadCountingStore extends MemoryKeyValueStore
    implements BatchKeyValueReader {
  final reads = <String, int>{};

  @override
  Future<Uint8List?> read(String key) {
    reads.update(key, (count) => count + 1, ifAbsent: () => 1);
    return super.read(key);
  }

  @override
  Future<Map<String, Uint8List?>> readMany(Iterable<String> keys) async => {
    for (final key in keys) key: await read(key),
  };
}

Notebook note(String label, {String pageId = 'p'}) => Notebook(
  id: 'n',
  title: '快照',
  pages: [
    NotePage(
      id: pageId,
      label: label,
      objects: [
        NoteObject(
          id: 'o',
          type: ObjectType.ink,
          points: [
            const InkPoint(
              1.25,
              2.75,
              time: 13,
              pressure: .8,
              tilt: .7,
              orientation: .6,
            ),
          ],
        ),
      ],
    ),
  ],
);

void main() {
  late _ReadCountingStore raw;
  late PageBlockStore store;
  late LibraryRepository repo;
  late DateTime clock;
  setUp(() async {
    raw = _ReadCountingStore();
    clock = DateTime.utc(2026, 11, 15, 12);
    store = await PageBlockStore.open(
      raw,
      snapshots: AutomaticSnapshotPolicy(
        interval: const Duration(minutes: 15),
        maxPerNotebook: 3,
      ),
      now: () => clock,
    );
    repo = await LibraryRepository.open(store: store);
  });

  test('a protection record from an earlier clock sorts by time', () async {
    await repo.saveNotebook(note('first'));
    final first = (await repo.noteSnapshots('n')).single;
    clock = clock.add(const Duration(days: 2));
    await repo.saveNotebook(note('second'));
    final second = (await repo.noteSnapshots('n')).first;
    clock = clock.subtract(const Duration(days: 1));
    await repo.saveNotebook(note('before restore'));
    final restored = await repo.restoreNoteSnapshot('n', first.id);
    expect((await repo.noteSnapshots('n')).map((version) => version.id), [
      second.id,
      restored.previousSnapshotId,
      first.id,
    ]);
    await repo.undoNoteSnapshotRestore(restored);
    expect(repo.notebook('n')!.pages.single.label, 'before restore');
  });

  test(
    'restored pages use their validated root without rereading its graph',
    () async {
      final original = note('old');
      await repo.saveNotebook(original);
      final saved = (await repo.noteSnapshots('n')).single;
      final snapshotKey = '${PageBlockCodec.prefix}snapshot/${saved.id}';
      final snapshot = decodeJsonMap(raw.records[snapshotKey]!);
      final root = (snapshot['pages'] as Map)['page/n/p'] as String;
      final decodedRoot = decodeJsonMap(
        Uint8List.sublistView(raw.records[root]!, 5),
      );
      final objectKey = (decodedRoot['objects'] as List).single as String;
      await repo.saveNotebook(note('current', pageId: 'different'));
      raw.reads.clear();
      await repo.restoreNoteSnapshot('n', saved.id);
      expect(raw.reads[root], 1);
      expect(raw.reads[objectKey], 1);
      final restored = repo.notebook('n')!;
      expect(restored.pages.single.toJson(), original.pages.single.toJson());
      final physical = decodeJsonMap(raw.records['catalog']!);
      expect((physical['pages'] as Map)['page/n/p'], root);
      expect(
        (physical['pages'] as Map).containsKey('page/n/different'),
        isFalse,
      );
      expect(await repo.noteSnapshots('n'), hasLength(2));
      expect((await repo.checkIntegrity()).isValid, isTrue);

      await repo.saveNotebook(
        restored.copyWith(
          pages: [restored.pages.single.copyWith(label: 'incremental edit')],
        ),
      );
      final reopened = await LibraryRepository.open(
        store: await PageBlockStore.open(raw),
      );
      try {
        final page = (await reopened.loadNotebook('n')).pages.single;
        expect(page.label, 'incremental edit');
        expect(
          page.objects.single.toJson(),
          original.pages.single.objects.single.toJson(),
        );
      } finally {
        await reopened.close();
      }
    },
  );

  test(
    'verified page proofs expire with the local catalog generation',
    () async {
      await repo.saveNotebook(note('old'));
      final saved = (await repo.noteSnapshots('n')).single;
      final content = await store.readNoteSnapshot('n', saved.id);
      final snapshot = decodeJsonMap(
        raw.records['${PageBlockCodec.prefix}snapshot/${saved.id}']!,
      );
      final root = (snapshot['pages'] as Map)['page/n/p'] as String;
      await repo.saveNotebook(note('new'));
      final currentMetadata = (await store.read('notebook/n'))!;
      raw.reads.clear();
      await store.commitNoteRestore(
        'n',
        {'page/n/p': content.notebook.pages.single},
        records: {'notebook/n': currentMetadata},
      );
      expect(
        raw.reads[root],
        1,
        reason: 'no reuse proof from an earlier generation',
      );
      expect((await store.readPage('page/n/p'))!.label, 'old');
    },
  );

  test(
    'cached historic models cannot bypass validation of a damaged page root',
    () async {
      await repo.saveNotebook(note('old'));
      final saved = (await repo.noteSnapshots('n')).single;
      final snapshotKey = '${PageBlockCodec.prefix}snapshot/${saved.id}';
      final snapshot = decodeJsonMap(raw.records[snapshotKey]!);
      final root = (snapshot['pages'] as Map)['page/n/p'] as String;
      await repo.saveNotebook(note('current', pageId: 'different'));
      final alreadyRead = await store.readNoteSnapshot('n', saved.id);
      expect(alreadyRead.notebook.pages.single.label, 'old');
      final catalog = Uint8List.fromList(raw.records['catalog']!);
      raw.records[root] = Uint8List.fromList([1, 2, 3]);
      await expectLater(
        repo.restoreNoteSnapshot('n', saved.id),
        throwsFormatException,
      );
      expect(raw.records['catalog'], catalog);
      expect(repo.notebook('n')!.pages.single.label, 'current');
      expect(await repo.noteSnapshots('n'), hasLength(1));
    },
  );

  test(
    'automatic-only cadence, unchanged commits, reopen and block reuse',
    () async {
      var n = note('first');
      await repo.saveNotebook(n);
      final first = (await repo.noteSnapshots('n')).single;
      expect(first.createdAt, clock);
      final pointKeys = raw.records.keys
          .where((k) => k.contains('/points/'))
          .toSet();
      clock = clock.add(const Duration(minutes: 1));
      n = n.copyWith(pages: [n.pages.first.copyWith(label: 'second')]);
      await repo.saveNotebook(n);
      expect(await repo.noteSnapshots('n'), hasLength(1));
      clock = clock.add(const Duration(minutes: 20));
      await repo.saveSettings({'theme': 'dark'});
      expect(
        await repo.noteSnapshots('n'),
        hasLength(1),
        reason: 'idle/settings cannot capture a note',
      );
      await repo.saveNotebook(n);
      expect(await repo.noteSnapshots('n'), hasLength(2));
      expect(
        raw.records.keys.where((k) => k.contains('/points/')).toSet(),
        pointKeys,
      );
      clock = clock.add(const Duration(minutes: 20));
      await repo.saveNotebook(n);
      expect(
        await repo.noteSnapshots('n'),
        hasLength(2),
        reason: 'same content is not captured again',
      );
      final reopened = await LibraryRepository.open(
        store: await PageBlockStore.open(raw),
      );
      expect(await reopened.noteSnapshots('n'), hasLength(2));
      final saved = await (reopened.store as NoteSnapshotStore)
          .readNoteSnapshot('n', first.id);
      expect(saved.notebook.pages.single.label, 'first');
      expect(
        saved.notebook.pages.single.objects.single.points.single.toJson(),
        n.pages.single.objects.single.points.single.toJson(),
      );
    },
  );

  test('failed save cannot advance snapshot clock/history; retention applies atomically', () async {
    await repo.saveNotebook(note('0'));
    for (var i = 1; i <= 3; i++) {
      clock = clock.add(const Duration(minutes: 16));
      if (i == 2) {
        raw.failNextCommit = true;
        await expectLater(repo.saveNotebook(note('$i')), throwsStateError);
        expect(await repo.noteSnapshots('n'), hasLength(2));
      }
      await repo.saveNotebook(note('$i'));
    }
    final history = await repo.noteSnapshots('n');
    expect(history, hasLength(3));
    expect(
      (await store.readNoteSnapshot(
        'n',
        history.last.id,
      )).notebook.pages.single.label,
      '0',
    );
    await store.compact();
    for (final version in history) {
      expect(await store.readNoteSnapshot('n', version.id), isNotNull);
    }
    expect(
      raw.records.keys.where((k) => k.contains('/snapshot/')),
      hasLength(3),
    );
    expect((await repo.checkIntegrity()).isValid, isTrue);
  });

  test('restore protects current state, retains location and invalidates old editors', () async {
    final folder = await repo.createFolder('位置保留');
    await repo.saveNotebook(note('old'));
    final old = (await repo.noteSnapshots('n')).single;
    final latest = note(
      'new',
      pageId: 'another',
    ).copyWith(folderId: folder.id, favorite: true);
    await repo.saveNotebook(latest);
    final epoch = repo.restoreEpoch;
    await repo.restoreNoteSnapshot('n', old.id);
    expect(repo.notebook('n')!.pages.single.label, 'old');
    expect(repo.notebook('n')!.folderId, folder.id);
    expect(repo.notebook('n')!.favorite, isTrue);
    final protected = (await repo.noteSnapshots('n')).first;
    expect(
      (await store.readNoteSnapshot(
        'n',
        protected.id,
      )).notebook.pages.single.label,
      'new',
    );
    await expectLater(
      repo.saveNotebook(latest, expectedRestoreEpoch: epoch),
      throwsStateError,
    );
    expect((await repo.checkIntegrity()).isValid, isTrue);
  });

  test('snapshot-only original survives asset cleanup and restores without duplication', () async {
    final bytes = Uint8List.fromList([1, 3, 5, 7, 9]);
    final asset = await repo.putAsset(bytes, filename: 'source.bin');
    final image = NoteObject(
      id: 'image',
      type: ObjectType.image,
      assetId: asset.id,
    );
    final n = note('image').copyWith(
      pages: [
        NotePage(id: 'p', objects: [image]),
      ],
    );
    await repo.saveNotebook(n);
    final version = (await repo.noteSnapshots('n')).single;
    await repo.saveNotebook(n.copyWith(pages: [NotePage(id: 'p')]));
    expect(await repo.collectUnusedAssets(), 1);
    expect(repo.assets.containsKey(asset.id), isFalse);
    expect(await store.readNoteSnapshotAsset('n', version.id, asset.id), bytes);
    await repo.restoreNoteSnapshot('n', version.id);
    expect(repo.notebook('n')!.pages.single.objects.single.assetId, asset.id);
    expect(await repo.readAsset(asset.id), bytes);
    expect(
      raw.records.keys.where(
        (k) => k.startsWith('${PageBlockCodec.prefix}asset/'),
      ),
      hasLength(1),
    );
  });

  test(
    'failed restore keeps current pages and automatic history unchanged',
    () async {
      await repo.saveNotebook(note('old'));
      final old = (await repo.noteSnapshots('n')).single;
      await repo.saveNotebook(note('new'));
      final before = await repo.noteSnapshots('n');
      raw.failNextCommit = true;
      await expectLater(
        repo.restoreNoteSnapshot('n', old.id),
        throwsStateError,
      );
      expect(repo.notebook('n')!.pages.single.label, 'new');
      expect(
        (await repo.noteSnapshots('n')).map((s) => s.id),
        before.map((s) => s.id),
      );
      await repo.restoreNoteSnapshot('n', old.id);
      expect(repo.notebook('n')!.pages.single.label, 'old');
    },
  );

  test(
    'permanent removal releases its history, ordinary trash retains it',
    () async {
      await repo.saveNotebook(note('old'));
      await repo.trashNotebooks(['n']);
      expect(await repo.noteSnapshots('n'), hasLength(1));
      await repo.emptyTrash();
      expect(await repo.noteSnapshots('n'), isEmpty);
      expect(
        raw.records.keys.where((k) => k.startsWith(PageBlockCodec.prefix)),
        isEmpty,
      );
    },
  );
}
