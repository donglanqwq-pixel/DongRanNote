import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/page_block_store.dart';
import 'package:lightweight_notes/data/page_blocks.dart';

class _Reads extends MemoryKeyValueStore implements BatchKeyValueReader {
  final reads = <String>[];
  String? blocked;
  Completer<void>? entered, release;
  @override
  Future<Uint8List?> read(String key) async {
    reads.add(key);
    if (key == blocked) {
      entered!.complete();
      await release!.future;
    }
    return super.read(key);
  }

  @override
  Future<Map<String, Uint8List?>> readMany(Iterable<String> keys) async => {
    for (final key in keys) key: await read(key),
  };
}

class _CatalogBarrierStore extends MemoryKeyValueStore {
  bool holdCatalog = false;
  final entered = Completer<void>();
  final release = Completer<void>();
  @override
  Future<Uint8List?> read(String key) async {
    final bytes = await super.read(key);
    if (key == 'catalog' && holdCatalog) {
      holdCatalog = false;
      entered.complete();
      await release.future;
    }
    return bytes;
  }
}

NotePage _page(String id, {String? asset}) => NotePage(
  id: id,
  label: id,
  objects: [
    NoteObject(
      id: 'object-$id',
      groupId: 'shared',
      type: asset == null ? ObjectType.ink : ObjectType.image,
      assetId: asset,
      points: asset == null ? [const InkPoint(1, 2)] : const [],
    ),
  ],
);
Notebook _note(List<NotePage> pages, {String id = 'n'}) =>
    Notebook(id: id, title: '历史标题', pages: pages);

void main() {
  late _Reads raw;
  late PageBlockStore store;
  late LibraryRepository repo;
  late DateTime clock;
  setUp(() async {
    raw = _Reads();
    clock = DateTime.utc(2026, 11, 20);
    store = await PageBlockStore.open(
      raw,
      snapshots: AutomaticSnapshotPolicy(
        interval: const Duration(minutes: 15),
        maxPerNotebook: 20,
      ),
      now: () => clock,
    );
    repo = await LibraryRepository.open(store: store);
  });

  test('one verified index serves a selection and its originals', () async {
    final asset = await repo.putAsset(
      Uint8List.fromList([1, 2, 3]),
      filename: 'original',
    );
    await repo.saveNotebook(
      _note([_page('a', asset: asset.id), _page('b'), _page('c')]),
    );
    final version = (await repo.noteSnapshots('n')).single;
    await repo.saveNotebook(_note([_page('c')]));
    raw.reads.clear();
    await repo.recoverNoteSnapshotPages('n', version.id, {'a', 'b'});
    final key = '${PageBlockCodec.prefix}snapshot/${version.id}';
    expect(raw.reads.where((read) => read == key), hasLength(1));
    final pages = repo.notebook('n')!.pages;
    expect(pages.map((p) => p.id), ['a', 'b', 'c']);
    expect(pages.first.objects.single.assetId, asset.id);
  });

  test('sample reuse expires on commit and failed copy stays atomic', () async {
    await repo.saveNotebook(_note([_page('p')]));
    final version = (await repo.noteSnapshots('n')).single;
    final historical = await repo.noteSnapshotPage('n', version.id, 'p');
    NotePage remap(String id) => historical.copyWith(
      id: id,
      objects: [historical.objects.single.copyWith(id: 'object-$id')],
    );
    raw.reads.clear();
    await repo.saveNotebook(
      Notebook(id: 'first', title: 'copy', pages: [remap('a')]),
    );
    expect(raw.reads.where((k) => k.contains('/points/')), isEmpty);
    // The previous commit invalidates historical point provenance. A model
    // still held by the caller must now take the ordinary encode/repair path.
    raw.reads.clear();
    await repo.saveNotebook(
      Notebook(id: 'second', title: 'copy', pages: [remap('b')]),
    );
    expect(raw.reads.where((k) => k.contains('/points/')), isNotEmpty);
    final catalog = Uint8List.fromList(raw.records['catalog']!);
    raw.failNextCommit = true;
    await expectLater(repo.copyNoteSnapshot('n', version.id), throwsStateError);
    expect(raw.records['catalog'], catalog);
    expect(repo.catalogEntries.length, 3);
    final copy = await repo.copyNoteSnapshot('n', version.id);
    expect(
      copy.pages.single.objects.single.points.single.toJson(),
      historical.objects.single.points.single.toJson(),
    );
    expect((await repo.checkIntegrity()).isValid, isTrue);
  });

  test('preview reads an unchanged visible header once, full copy skips preview headers', () async {
    await repo.saveNotebook(
      _note([_page('content'), NotePage(id: 'tail', automaticBlank: true)]),
    );
    final version = (await repo.noteSnapshots('n')).single;
    final physical = decodeJsonMap(raw.records['catalog']!);
    final contentRoot = (physical['pages'] as Map)['page/n/content'] as String;
    raw.reads.clear();
    final preview = await repo.noteSnapshotPreview('n', version.id);
    expect(preview.pageIds, ['content']);
    expect(raw.reads.where((k) => k == contentRoot), hasLength(1));
    raw.reads.clear();
    final copy = await repo.copyNoteSnapshot('n', version.id);
    expect(copy.pages, hasLength(2));
    expect(copy.pages.last.automaticBlank, isTrue);
    // Full copy needs no current-note metadata or extra visibility-header pass.
    expect(raw.reads.where((k) => k == 'notebook/n'), isEmpty);
    expect(raw.reads.where((k) => k == contentRoot), hasLength(1));
  });

  test('foreground preview batches cancellation-capable reads without background throttling', () async {
    const codec = PageBlockCodec();
    final page = NotePage(
      id: 'p',
      objects: [
        for (var i = 0; i < 400; i++)
          NoteObject(
            id: 'ink$i',
            type: ObjectType.ink,
            points: [InkPoint(i.toDouble(), 1), InkPoint(i + 1.0, 2)],
          ),
      ],
    );
    final encoded = codec.encode(page);
    Future<int> batchesFor(bool foreground) async {
      var batches = 0;
      final decoded = await codec.decode(
        encoded.manifest,
        (key) async => encoded.records[key],
        readMany: (keys) async {
          batches++;
          return {for (final key in keys) key: encoded.records[key]};
        },
        shouldContinue: () => true,
        foregroundRead: foreground,
      );
      expect(decoded.page.objects.length, 400);
      return batches;
    }

    final background = await batchesFor(false);
    final foreground = await batchesFor(true);
    expect(foreground, lessThan(background ~/ 2));
    var active = true;
    await expectLater(
      codec.decode(
        encoded.manifest,
        (key) async => encoded.records[key],
        readMany: (keys) async {
          active = false;
          return {for (final key in keys) key: encoded.records[key]};
        },
        shouldContinue: () => active,
        foregroundRead: true,
      ),
      throwsA(isA<PageBlockReadCancelled>()),
    );
  });

  test(
    'preview has no page graph reads; page read decodes only requested root',
    () async {
      await repo.saveNotebook(_note([_page('a'), _page('b'), _page('c')]));
      final version = (await repo.noteSnapshots('n')).single;
      await repo.saveNotebook(
        _note([_page('a').copyWith(label: 'changed'), _page('d')]),
      );
      raw.reads.clear();
      final preview = await repo.noteSnapshotPreview('n', version.id);
      expect(preview.pageIds, ['a', 'b', 'c']);
      expect(preview.changedPageIds, {'a'});
      expect(preview.addedPageIds, {'b', 'c'});
      expect(preview.removedPageIds, {'d'});
      expect(
        raw.reads.where(
          (key) =>
              key.contains('/page/') ||
              key.contains('/object/') ||
              key.contains('/points/'),
        ),
        isEmpty,
      );
      raw.reads.clear();
      expect((await repo.noteSnapshotPage('n', version.id, 'b')).id, 'b');
      expect(raw.reads, contains(preview.pageRoots['b']));
      expect(raw.reads, isNot(contains(preview.pageRoots['a'])));
      expect(raw.reads, isNot(contains(preview.pageRoots['c'])));
      await expectLater(
        repo.noteSnapshotPage(
          'n',
          version.id,
          'b',
          shouldContinue: () => false,
        ),
        throwsA(isA<PageBlockReadCancelled>()),
      );
    },
  );

  test(
    'unused automatic pages are excluded without losing manual blank pages',
    () async {
      await repo.saveNotebook(
        _note([
          _page('a'),
          _page('b'),
          NotePage(id: 'manual', label: '手动留白'),
          NotePage(id: 'auto-4', automaticBlank: true),
          NotePage(id: 'auto-5', automaticBlank: true),
        ]),
      );
      final version = (await repo.noteSnapshots('n')).single;
      expect(version.pageCount, 3);
      await repo.saveNotebook(
        _note([
          _page('a'),
          _page('new'),
          NotePage(id: 'current-auto', automaticBlank: true),
        ]),
      );
      raw.reads.clear();
      final preview = await repo.noteSnapshotPreview('n', version.id);
      expect(preview.pageIds, ['a', 'b', 'manual']);
      expect(preview.info.pageCount, 3);
      expect(preview.removedPageIds, {'new'});
      expect(
        raw.reads.where(
          (key) => key.contains('/object/') || key.contains('/points/'),
        ),
        isEmpty,
      );
      await expectLater(
        repo.recoverNoteSnapshotPages('n', version.id, {'auto-4'}),
        throwsFormatException,
      );
      final original = await store.readNoteSnapshot('n', version.id);
      expect(original.notebook.pages, hasLength(5));
      expect(original.notebook.pages.last.automaticBlank, isTrue);
      final restored = await repo.restoreNoteSnapshot('n', version.id);
      expect(repo.notebook('n')!.pages, hasLength(5));
      await repo.undoNoteSnapshotRestore(restored);
      expect(repo.notebook('n')!.pages.map((p) => p.id), [
        'a',
        'new',
        'current-auto',
      ]);
    },
  );

  test('long preview read does not hold write queue and cancels on generation change', () async {
    await repo.saveNotebook(_note([_page('a')]));
    final version = (await repo.noteSnapshots('n')).single;
    final preview = await repo.noteSnapshotPreview('n', version.id);
    raw.blocked = preview.pageRoots['a'];
    raw.entered = Completer<void>();
    raw.release = Completer<void>();
    final reading = repo.noteSnapshotPage('n', version.id, 'a');
    final expectation = expectLater(
      reading,
      throwsA(isA<PageBlockReadCancelled>()),
    );
    await raw.entered!.future;
    await repo
        .saveSettings({'theme': 'dark'})
        .timeout(const Duration(seconds: 2));
    raw.release!.complete();
    await expectation;
  });

  test('deleted selected pages return in historical order before automatic tail with collision-safe groups', () async {
    await repo.saveNotebook(_note([_page('a'), _page('b'), _page('c')]));
    final version = (await repo.noteSnapshots('n')).single;
    final preview = await repo.noteSnapshotPreview('n', version.id);
    await repo.saveNotebook(
      _note([_page('current'), NotePage(id: 'tail', automaticBlank: true)]),
    );
    // An unselected broken historical graph must not block selected-page recovery.
    raw.records[preview.pageRoots['b']!] = Uint8List.fromList([1, 2, 3]);
    raw.reads.clear();
    final result = await repo.recoverNoteSnapshotPages('n', version.id, {
      'c',
      'a',
    });
    final pages = repo.notebook('n')!.pages;
    expect(pages.map((p) => p.label), ['a', 'c', 'current', '']);
    expect(pages[2].id, 'current');
    expect(pages.last.id, 'tail');
    expect(pages.first.id, 'a');
    expect(pages[1].id, 'c');
    expect(pages.first.objects.single.id, 'object-a');
    expect(pages.first.objects.single.groupId, pages[1].objects.single.groupId);
    expect(pages.first.objects.single.groupId, isNot('shared'));
    expect(raw.reads, isNot(contains(preview.pageRoots['b'])));
    expect(
      (await store.readNoteSnapshot(
        'n',
        result.previousSnapshotId,
      )).notebook.pages.map((p) => p.id),
      ['current', 'tail'],
    );
  });

  test('selected existing pages replace in place without duplicates or fresh identities', () async {
    final historical = _page('b').copyWith(bookmarked: true);
    await repo.saveNotebook(_note([_page('a'), historical, _page('c')]));
    final version = (await repo.noteSnapshots('n')).single;
    final untouched = _page('new').copyWith(objects: []);
    final tail = NotePage(id: 'tail', automaticBlank: true);
    final changed = historical.copyWith(label: 'edited', objects: []);
    await repo.saveNotebook(
      _note([_page('c').copyWith(objects: []), changed, untouched, tail])
          .copyWith(
            chapters: [NoteChapter(id: 'chapter-b', title: 'B', pageId: 'b')],
          ),
    );
    final before = repo.notebook('n')!;
    final restored = await repo.recoverNoteSnapshotPages('n', version.id, {
      'b',
    });
    final after = repo.notebook('n')!;
    expect(after.pages.map((page) => page.id), ['c', 'b', 'new', 'tail']);
    expect(after.pages[1].toJson(), historical.toJson());
    expect(after.pages[1].bookmarked, isTrue);
    expect(after.pages[2].toJson(), untouched.toJson());
    expect(after.pages.last.toJson(), tail.toJson());
    expect(after.chapters.single.toJson(), before.chapters.single.toJson());
    expect(
      (await repo.noteSnapshotPreview('n', version.id)).changedPageIds,
      isNot(contains('b')),
    );
    await repo.undoNoteSnapshotRestore(restored);
    expect(
      repo.notebook('n')!.pages.map((page) => page.toJson()),
      before.pages.map((page) => page.toJson()),
    );
    await repo.recoverNoteSnapshotPages('n', version.id, {'b'});
    await repo.recoverNoteSnapshotPages('n', version.id, {'b'});
    expect(repo.notebook('n')!.pages.map((page) => page.id), [
      'c',
      'b',
      'new',
      'tail',
    ]);
    expect(repo.notebook('n')!.pages[1].toJson(), historical.toJson());
  });

  test('deleted pages anchor to surviving history and never replace unrelated pages', () async {
    await repo.saveNotebook(
      _note([_page('a'), _page('b'), _page('c'), _page('d'), _page('e')]),
    );
    final version = (await repo.noteSnapshots('n')).single;
    final current = [
      _page('new'),
      _page('c').copyWith(label: 'keep current c'),
      NotePage(id: 'tail', automaticBlank: true),
    ];
    await repo.saveNotebook(_note(current));
    final result = await repo.recoverNoteSnapshotPages('n', version.id, {
      'e',
      'b',
      'd',
      'a',
    });
    expect(repo.notebook('n')!.pages.map((page) => page.id), [
      'new',
      'a',
      'b',
      'c',
      'd',
      'e',
      'tail',
    ]);
    expect(repo.notebook('n')!.pages[3].label, 'keep current c');
    await repo.recoverNoteSnapshotPages('n', version.id, {'a', 'b', 'd', 'e'});
    expect(repo.notebook('n')!.pages.map((page) => page.id), [
      'new',
      'a',
      'b',
      'c',
      'd',
      'e',
      'tail',
    ]);
    await expectLater(repo.undoNoteSnapshotRestore(result), throwsStateError);
    expect((await repo.checkIntegrity()).isValid, isTrue);
  });

  test('selected recovery remaps object identities that collide with untouched pages', () async {
    final original = _page('a').copyWith(
      objects: [_page('a').objects.single.copyWith(crossPageId: 'stroke')],
    );
    await repo.saveNotebook(_note([original]));
    final version = (await repo.noteSnapshots('n')).single;
    final untouched = original.copyWith(id: 'unrelated');
    await repo.saveNotebook(
      _note([
        original.copyWith(objects: []),
        untouched,
        NotePage(id: 'tail', automaticBlank: true),
      ]),
    );
    await repo.recoverNoteSnapshotPages('n', version.id, {'a'});
    final pages = repo.notebook('n')!.pages;
    expect(pages.map((page) => page.id), ['a', 'unrelated', 'tail']);
    expect(pages.first.objects.single.id, isNot(original.objects.single.id));
    expect(pages.first.objects.single.groupId, isNot('shared'));
    expect(pages.first.objects.single.crossPageId, isNot('stroke'));
    expect(pages[1].toJson(), untouched.toJson());
    expect((await repo.checkIntegrity()).isValid, isTrue);
  });

  test(
    'copy preserves folder but clears favorite and pin; deduplicates assets',
    () async {
      final asset = await repo.putAsset(
        Uint8List.fromList([1, 2, 3]),
        filename: 'image',
      );
      final folder = await repo.createFolder('目录');
      await repo.saveNotebook(
        _note([_page('a', asset: asset.id), _page('b', asset: asset.id)])
            .copyWith(folderId: folder.id, favorite: true, pinned: true),
      );
      final version = (await repo.noteSnapshots('n')).single;
      final copy = await repo.copyNoteSnapshot('n', version.id);
      expect(copy.id, isNot('n'));
      expect(copy.title, '历史标题（快照副本）');
      expect(copy.folderId, folder.id);
      expect(copy.favorite, isFalse);
      expect(copy.pinned, isFalse);
      expect(copy.pages.first.id, isNot('a'));
      expect(
        copy.pages.first.objects.single.groupId,
        copy.pages.last.objects.single.groupId,
      );
      expect(copy.pages.first.objects.single.assetId, asset.id);
      expect(repo.assets, hasLength(1));
      expect(repo.notebook('n')!.favorite, isTrue);
      expect((await repo.checkIntegrity()).isValid, isTrue);
    },
  );

  test('precise protection survives same timestamp and unrelated note edits; changed target refuses undo', () async {
    await repo.saveNotebook(_note([_page('old')]));
    final version = (await repo.noteSnapshots('n')).single;
    await repo.saveNotebook(_note([_page('before')]));
    final result = await repo.restoreNoteSnapshot('n', version.id);
    expect(result.previousSnapshotId, isNot(version.id));
    expect(
      (await store.readNoteSnapshot(
        'n',
        result.previousSnapshotId,
      )).notebook.pages.single.id,
      'before',
    );
    await repo.saveNotebook(_note([_page('other')], id: 'other'));
    await repo.undoNoteSnapshotRestore(result);
    expect(repo.notebook('n')!.pages.single.id, 'before');
    await expectLater(repo.undoNoteSnapshotRestore(result), throwsStateError);
    final second = await repo.restoreNoteSnapshot('n', version.id);
    await repo.saveNotebook(repo.notebook('n')!.copyWith(title: 'edited'));
    await expectLater(repo.undoNoteSnapshotRestore(second), throwsStateError);
    expect(repo.notebook('n')!.title, 'edited');
  });

  test(
    'failed selected recovery and failed copy publish no models or protection',
    () async {
      await repo.saveNotebook(_note([_page('old')]));
      final version = (await repo.noteSnapshots('n')).single;
      await repo.saveNotebook(_note([_page('current')]));
      final before = Uint8List.fromList(raw.records['catalog']!);
      final history = (await repo.noteSnapshots('n')).map((v) => v.id).toList();
      raw.failNextCommit = true;
      await expectLater(
        repo.recoverNoteSnapshotPages('n', version.id, {'old'}),
        throwsStateError,
      );
      expect(raw.records['catalog'], before);
      expect(repo.notebook('n')!.pages.single.id, 'current');
      expect((await repo.noteSnapshots('n')).map((v) => v.id), history);
      raw.failNextCommit = true;
      await expectLater(
        repo.copyNoteSnapshot('n', version.id),
        throwsStateError,
      );
      expect(raw.records['catalog'], before);
      expect(repo.notebooks, hasLength(1));
    },
  );

  test(
    'historic media ID conflict remaps without replacing current bytes',
    () async {
      final oldBytes = Uint8List.fromList([1, 2, 3]);
      final asset = await repo.putAsset(oldBytes, filename: 'old');
      await repo.saveNotebook(_note([_page('old', asset: asset.id)]));
      final version = (await repo.noteSnapshots('n')).single;
      await repo.saveNotebook(_note([_page('current', asset: asset.id)]));
      final newBytes = Uint8List.fromList([4, 5, 6]);
      final catalog = decodeJsonMap((await store.read('catalog'))!);
      final replacement = AssetRecord(
        id: asset.id,
        filename: 'new',
        mimeType: asset.mimeType,
        size: newBytes.length,
        sha256: await contentDigest(newBytes),
      );
      catalog['assets'] = [replacement.toJson()];
      await store.commit({
        'catalog': encodeJson(catalog),
        'asset/${asset.id}': newBytes,
      });
      repo = await LibraryRepository.open(store: store);
      final result = await repo.recoverNoteSnapshotPages('n', version.id, {
        'old',
      });
      final pages = repo.notebook('n')!.pages;
      final recoveredId = pages
          .singleWhere((page) => page.id == 'old')
          .objects
          .single
          .assetId!;
      expect(recoveredId, isNot(asset.id));
      expect(await repo.readAsset(asset.id), newBytes);
      expect(await repo.readAsset(recoveredId), oldBytes);
      await repo.undoNoteSnapshotRestore(result);
      expect(repo.notebook('n')!.pages.single.id, 'current');
      expect(await repo.readAsset(asset.id), newBytes);
    },
  );
  test('selected recovery reads only its media; damaged selected media fails atomically', () async {
    final first = await repo.putAsset(
      Uint8List.fromList([11]),
      filename: 'first',
    );
    final second = await repo.putAsset(
      Uint8List.fromList([22]),
      filename: 'second',
    );
    await repo.saveNotebook(
      _note([_page('a', asset: first.id), _page('b', asset: second.id)]),
    );
    final version = (await repo.noteSnapshots('n')).single;
    await repo.saveNotebook(_note([_page('current')]));
    final badKey = '${PageBlockCodec.prefix}asset/${second.sha256}';
    raw.records[badKey] = Uint8List.fromList([0]);
    raw.reads.clear();
    await repo.recoverNoteSnapshotPages('n', version.id, {'a'});
    expect(raw.reads, isNot(contains(badKey)));
    final before = Uint8List.fromList(raw.records['catalog']!);
    final current = repo.notebook('n');
    await expectLater(
      repo.recoverNoteSnapshotPages('n', version.id, {'b'}),
      throwsFormatException,
    );
    expect(raw.records['catalog'], before);
    expect(identical(repo.notebook('n'), current), isTrue);
    await expectLater(
      repo.restoreNoteSnapshot('n', version.id),
      throwsFormatException,
    );
    expect(raw.records['catalog'], before);
  });

  test(
    'single-version budget retains exact protection ID and undo state',
    () async {
      store = await PageBlockStore.open(
        raw,
        snapshots: AutomaticSnapshotPolicy(
          interval: const Duration(minutes: 15),
          maxPerNotebook: 1,
        ),
        now: () => clock,
      );
      repo = await LibraryRepository.open(store: store);
      await repo.saveNotebook(_note([_page('old')]));
      final version = (await repo.noteSnapshots('n')).single;
      await repo.saveNotebook(_note([_page('before')]));
      final result = await repo.restoreNoteSnapshot('n', version.id);
      expect(
        (await repo.noteSnapshots('n')).single.id,
        result.previousSnapshotId,
      );
      await repo.undoNoteSnapshotRestore(result);
      expect(repo.notebook('n')!.pages.single.id, 'before');
    },
  );
  test('local commit during catalog validation cancels preview without poisoning writes', () async {
    final backing = _CatalogBarrierStore();
    final localStore = await PageBlockStore.open(
      backing,
      snapshots: AutomaticSnapshotPolicy.standard,
    );
    final localRepo = await LibraryRepository.open(store: localStore);
    await localRepo.saveNotebook(_note([_page('p')]));
    final version = (await localRepo.noteSnapshots('n')).single;
    backing.holdCatalog = true;
    final read = localRepo.noteSnapshotPage('n', version.id, 'p');
    final cancelled = expectLater(read, throwsA(isA<PageBlockReadCancelled>()));
    await backing.entered.future;
    await localRepo.saveSettings({'theme': 'dark'});
    backing.release.complete();
    await cancelled;
    await localRepo.saveSettings({'theme': 'light'});
    expect(localRepo.settings['theme'], 'light');
  });

  test('external catalog change during validation still conflicts subsequent writes', () async {
    final backing = _CatalogBarrierStore();
    final localStore = await PageBlockStore.open(
      backing,
      snapshots: AutomaticSnapshotPolicy.standard,
    );
    final localRepo = await LibraryRepository.open(store: localStore);
    await localRepo.saveNotebook(_note([_page('p')]));
    final version = (await localRepo.noteSnapshots('n')).single;
    final physical = decodeJsonMap(backing.records['catalog']!);
    final logical = (physical['catalog'] as Map).cast<String, dynamic>();
    logical['revision'] = (logical['revision'] as int) + 1;
    backing.records['catalog'] = encodeJson(physical);
    await expectLater(
      localRepo.noteSnapshotPage('n', version.id, 'p'),
      throwsA(isA<StoreConflictException>()),
    );
    await expectLater(
      localRepo.saveSettings({'theme': 'dark'}),
      throwsA(isA<StoreConflictException>()),
    );
  });
}
