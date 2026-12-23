import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/page_block_store.dart';
import 'package:lightweight_notes/data/page_blocks.dart';

class DelayedManifestStore extends MemoryKeyValueStore {
  bool delay = false;
  final entered = Completer<void>();
  final resume = Completer<void>();
  @override
  Future<Uint8List?> read(String key) async {
    final value = await super.read(key);
    if (delay && key.startsWith('${PageBlockCodec.prefix}page/')) {
      delay = false;
      entered.complete();
      await resume.future;
    }
    return value;
  }
}

NotePage page({String label = ''}) => NotePage(
  id: 'p',
  label: label,
  objects: [
    NoteObject(
      id: 'o',
      type: ObjectType.ink,
      points: List.generate(4096, (i) => InkPoint(i.toDouble(), 2)),
    ),
  ],
);
Notebook notebook(NotePage p) =>
    Notebook(id: 'n', title: 'fixture', pages: [p]);

void main() {
  test('review: deleting one head sample should retain untouched sample blocks', () {
    const codec = PageBlockCodec();
    final original = page();
    final before = codec.encode(original);
    final old = original.objects.single;
    final after = codec.encode(
      original.copyWith(objects: [old.copyWith(points: old.points.sublist(1))]),
      previous: before.state,
    );
    final newChunks = after.records.entries
        .where(
          (e) =>
              e.key.contains('/points/') && !before.records.containsKey(e.key),
        )
        .toList();
    print(
      'original_chunks=${before.encodedPointChunks}; newly_written_chunks=${newChunks.length}; newly_written_point_bytes=${newChunks.fold<int>(0, (n, e) => n + e.value.length)}',
    );
    expect(
      newChunks.fold<int>(0, (n, e) => n + e.value.length),
      lessThanOrEqualTo(2 * 512 * 48),
      reason: 'one local head deletion must not rewrite the untouched tail',
    );
  });

  test('review: explicit verified backup replacement can restore a corrupted live sample block', () async {
    final raw = MemoryKeyValueStore();
    final repo = await LibraryRepository.open(
      store: await PageBlockStore.open(raw),
    );
    await repo.saveNotebook(notebook(page()));
    final backup = await repo.exportBackup();
    final pointKey = raw.records.keys.firstWhere((k) => k.contains('/points/'));
    raw.records[pointKey]![0] ^= 1;
    expect((await repo.checkIntegrity()).isValid, isFalse);
    await repo.restoreBackup(backup, replace: true);
    expect((await repo.checkIntegrity()).isValid, isTrue);
  });

  test('review: a completed typed write cannot be replaced in cache by an earlier read', () async {
    final raw = DelayedManifestStore();
    final seed = await LibraryRepository.open(
      store: await PageBlockStore.open(raw),
    );
    await seed.saveNotebook(notebook(page(label: 'old')));
    final store = await PageBlockStore.open(raw);
    raw.delay = true;
    final pendingRead = store.readPage('page/n/p');
    await raw.entered.future;
    await store.commitPages({'page/n/p': page(label: 'new')});
    raw.resume.complete();
    await pendingRead;
    expect((await store.readPage('page/n/p'))!.label, 'new');
    final durable = NotePage.fromJson(
      decodeJsonMap((await store.read('page/n/p'))!),
    );
    expect(durable.label, 'new');
  });
}
