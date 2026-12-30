import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/page_block_store.dart';

Future<Map<String, LibraryExchangeChange>> changed(
  LibraryRepository repo,
  Map<String, String> base,
) async {
  final inventory = await repo.exchangeInventory();
  return {
    for (final e in inventory.versions.entries)
      if (base[e.key] != e.value)
        e.key: (
          previous: base[e.key],
          version: e.value,
          bytes: await repo.readExchangeObject(e.key, e.value),
        ),
  };
}

Future<LibraryRepository> open(MemoryKeyValueStore raw) async =>
    LibraryRepository.openCatalog(store: await PageBlockStore.open(raw));

class _InventoryReads extends MemoryKeyValueStore {
  int catalogReads = 0;
  Future<void> Function()? beforeLedger;
  @override
  Future<Uint8List?> read(String key) async {
    if (key == 'catalog') catalogReads++;
    if (key == 'exchange/v1/removed-pages') await beforeLedger?.call();
    return super.read(key);
  }
}

void main() {
  test('peers share one scan; local settings do not invalidate contact with an editor', () async {
    final raw = _InventoryReads();
    final repo = await open(raw);
    addTearDown(repo.close);
    final note = await repo.createNotebook('书写');
    raw.catalogReads = 0;
    final all = await Future.wait(
      List.generate(5, (_) => repo.exchangeInventory()),
    );
    final first = all.first;
    expect(all, everyElement(same(first)));
    expect(raw.catalogReads, 1, reason: 'one scan publishes one read barrier');

    final physical = repo.committedCatalogRevision;
    final revision = repo.committedExchangeRevision;
    await repo.markOpened(note.id);
    await repo.saveSettings({'twoFingerUndo': false});
    expect(repo.committedCatalogRevision, physical + 2);
    expect(repo.committedExchangeRevision, revision);
    expect(await repo.exchangeInventory(), same(first));
    expect(await repo.applyExchange(local: first, changes: const {}), isEmpty);

    await repo.renameNotebook(note.id, '新标题');
    expect(repo.committedExchangeRevision, greaterThan(revision));
    expect(await repo.exchangeInventory(), isNot(same(first)));
    await expectLater(
      repo.applyExchange(local: first, changes: const {}),
      throwsA(isA<StoreConflictException>()),
    );
  });

  test(
    'a save queued between two cold readers replaces their shared snapshot',
    () async {
      final repo = await open(MemoryKeyValueStore());
      addTearDown(repo.close);
      final note = await repo.createNotebook('初稿');
      final first = repo.exchangeInventory();
      final rename = repo.renameNotebook(note.id, '终稿');
      final second = repo.exchangeInventory();
      await rename;
      final inventory = await second;
      expect(await first, same(inventory));
      final key = 'notebook/${note.id}';
      final bytes = await repo.readExchangeObject(
        key,
        inventory.versions[key]!,
      );
      expect(decodeJsonMap(bytes)['title'], '终稿');
    },
  );

  test(
    'a second writer cannot mix old pages with a newer removal ledger',
    () async {
      final raw = _InventoryReads();
      final a = await open(raw);
      await a.createNotebook('old');
      final other = await open(raw);
      raw.beforeLedger = () async {
        await other.createNotebook('new');
      };
      await expectLater(
        a.exchangeInventory(),
        throwsA(isA<StoreConflictException>()),
      );
      await other.close();
      await a.close();
    },
  );

  test('one final read barrier protects a cached object, even across external changes', () async {
    final raw = _InventoryReads();
    final a = await open(raw);
    final note = await a.createNotebook('source');
    final results = await Future.wait([
      a.exchangeInventory(),
      a.exchangeInventory(),
    ]);
    final inventory = results.first;
    expect(results.last, same(inventory));
    final key = 'notebook/${note.id}';
    expect(() => inventory.dependencies[key]!.clear(), throwsUnsupportedError);
    raw.catalogReads = 0;
    final version = inventory.versions[key]!;
    final body = await a.readExchangeObject(key, version);
    expect(decodeJsonMap(body)['title'], 'source');
    expect(raw.catalogReads, 1);
    final other = await open(raw);
    await other.renameNotebook(note.id, 'changed');
    await expectLater(
      a.readExchangeObject(key, version),
      throwsA(isA<StoreConflictException>()),
    );
    await other.close();
    await a.close();
  });

  test(
    'incremental save, durable replay, concurrent edits and recovery',
    () async {
      final a = await open(MemoryKeyValueStore());
      final raw = MemoryKeyValueStore();
      var b = await open(raw);
      final folder = await a.createFolder('课堂');
      final asset = await a.putAsset(
        Uint8List.fromList([4, 3, 2, 1]),
        filename: 'p.png',
      );
      await a.putAsset(Uint8List.fromList([42]), filename: 'private.txt');
      final note = await a.createNotebook(
        '同名',
        folderId: folder.id,
        background: PageBackground(
          kind: BackgroundKind.image,
          assetId: asset.id,
        ),
      );
      await a.saveNotebook(
        note.copyWith(
          pages: [
            ...note.pages,
            NotePage(id: 'second'),
          ],
        ),
      );
      await a.saveNotebookTextDrafts(note.id, {'text': 'private'});
      await b.createNotebook('同名');
      await b.saveSettings({'twoFingerUndo': false});
      final first = await a.exchangeInventory();
      expect(first.assets.keys, [asset.id]);
      expect(first.versions.length, 5);
      final initial = await changed(a, {});
      final replica = await b.exchangeReplicaId();
      const receipt = (scope: 'windows/android', id: 'first-commit');
      final before = await b.exchangeInventory();
      await expectLater(
        b.applyExchange(
          local: before,
          changes: Map.of(initial)..remove('asset/${asset.id}'),
        ),
        throwsFormatException,
      );
      expect(b.catalogEntries, hasLength(1));
      raw.failNextCommit = true;
      await expectLater(
        b.applyExchange(
          local: before,
          changes: initial,
          media: first.assets,
          receipt: receipt,
        ),
        throwsStateError,
      );
      expect(await b.exchangeReceipt(receipt.scope), isNull);
      expect(b.catalogEntries, hasLength(1));
      expect(
        await b.applyExchange(
          local: before,
          changes: initial,
          media: first.assets,
          receipt: receipt,
        ),
        isEmpty,
      );
      await b.close();
      b = await open(raw);
      expect(await b.exchangeReplicaId(), replica);
      expect(await b.exchangeReceipt(receipt.scope), receipt.id);
      expect(await b.exchangeReceipt('another/installation'), isNull);
      final commits = raw.commitCount;
      expect(
        await b.applyExchange(
          local: await b.exchangeInventory(),
          changes: initial,
          media: first.assets,
        ),
        isEmpty,
      );
      expect(raw.commitCount, commits);
      expect(b.catalogEntries, hasLength(2));
      expect(b.settings['twoFingerUndo'], false);
      expect(await b.readNotebookTextDrafts(note.id), isNull);
      expect(await b.readAsset(asset.id), [4, 3, 2, 1]);
      final saved = await a.loadNotebook(note.id);
      await a.saveNotebook(
        saved.copyWith(
          pages: [
            saved.pages.first,
            saved.pages.last.copyWith(label: 'A'),
          ],
        ),
      );
      final delta = await changed(a, first.versions);
      final key = 'page/${note.id}/second';
      expect(delta.keys, [key]);
      await expectLater(
        a.readExchangeObject(key, first.versions[key]!),
        throwsA(isA<StoreConflictException>()),
      );
      final stale = await b.exchangeInventory();
      final local = await b.loadNotebook(note.id);
      await b.saveNotebook(
        local.copyWith(
          pages: [
            local.pages.first,
            local.pages.last.copyWith(label: 'B'),
          ],
        ),
      );
      await expectLater(
        b.applyExchange(local: stale, changes: delta),
        throwsA(isA<StoreConflictException>()),
      );
      expect(
        await b.applyExchange(
          local: await b.exchangeInventory(),
          changes: delta,
        ),
        {key},
      );
      expect((await b.loadNotebook(note.id)).pages.last.label, 'B');
      final afterEdit = raw.commitCount;
      expect(
        await b.applyExchange(
          local: await b.exchangeInventory(),
          changes: initial,
          media: first.assets,
          receipt: receipt,
        ),
        isEmpty,
      );
      expect(raw.commitCount, afterEdit);
      expect((await b.loadNotebook(note.id)).pages.last.label, 'B');
      expect((await a.loadNotebook(note.id)).pages.last.label, 'A');
      expect((await b.checkIntegrity()).isValid, isTrue);
      expect(raw.records.keys.where((e) => e.startsWith('sync/')), isEmpty);
      await b.close();
      await a.close();
    },
  );

  test('a page cannot be dropped by an incomplete manifest', () async {
    final a = await open(MemoryKeyValueStore());
    final b = await open(MemoryKeyValueStore());
    final note = await a.createNotebook('文档');
    await a.saveNotebook(
      note.copyWith(
        pages: [
          ...note.pages,
          NotePage(id: 'more'),
        ],
      ),
    );
    final base = await a.exchangeInventory();
    expect(
      await b.applyExchange(
        local: await b.exchangeInventory(),
        changes: await changed(a, {}),
      ),
      isEmpty,
    );
    await a.saveNotebook(note);
    final delta = await changed(a, base.versions);
    final local = await b.exchangeInventory();
    // A peer snapshot is not proof of this repository's current generation.
    await expectLater(
      b.applyExchange(local: base, changes: delta),
      throwsA(isA<StoreConflictException>()),
    );
    await expectLater(
      b.applyExchange(local: local, changes: delta),
      throwsFormatException,
    );
    expect((await b.loadNotebook(note.id)).pages.length, 2);
    final key = 'page/${note.id}/more';
    expect(
      await b.applyExchange(
        local: local,
        changes: delta,
        removedPages: {key: base.versions[key]!},
      ),
      isEmpty,
    );
    expect((await b.loadNotebook(note.id)).pages.length, 1);
    await b.close();
    await a.close();
  });
}
