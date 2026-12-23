import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/derived_cache.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/page_block_store.dart';

Uint8List _picture(int red) => Uint8List.fromList(
  img.encodePng(
    img.Image(width: 8, height: 8)..clear(img.ColorRgb8(red, 80, 140)),
  ),
);

class _Cache implements DerivedCache {
  final entries = <String, (String, Uint8List)>{};
  int hits = 0;
  @override
  Future<Uint8List?> get(String key, String version) async {
    final entry = entries[key];
    if (entry?.$1 != version) return null;
    hits++;
    return entry!.$2;
  }

  @override
  Future<bool> containsVersion(String key, String version) async =>
      entries[key]?.$1 == version;
  @override
  Future<void> put(String key, String version, Uint8List data) async =>
      entries[key] = (version, data);
  @override
  Future<void> remove(String key) async => entries.remove(key);
  @override
  Future<void> retainKeys(Set<String> keys) async =>
      entries.removeWhere((key, _) => !keys.contains(key));
  @override
  Future<void> close() async {}
}

class _CachedStore extends MemoryKeyValueStore implements DerivedCacheProvider {
  @override
  final _Cache derivedCache = _Cache();
}

void main() {
  test(
    'wallpaper is atomic, reopened, deduplicated, and separate from notes',
    () async {
      final store = MemoryKeyValueStore();
      final repo = await LibraryRepository.open(store: store);
      final note = await repo.createNotebook('原有笔记');
      final before = store.commitCount;
      final bytes = _picture(30);
      await repo.setLibraryBackground(
        bytes,
        filename: 'snow.png',
        mimeType: 'image/png',
      );
      expect(store.commitCount, before + 1);
      final id = repo.settings[libraryBackgroundSettingKey] as String;
      expect(await repo.readAsset(id), bytes);
      await repo.setLibraryBackground(bytes);
      expect(repo.assets.length, 1);
      final reopened = await LibraryRepository.open(store: store);
      expect(reopened.settings[libraryBackgroundSettingKey], id);
      expect(reopened.catalogEntry(note.id)!.title, '原有笔记');
      final exported = const SafeArchiveCodec().decode(
        await repo.exportNative(note.id),
      );
      expect(exported.snapshot.settings, isEmpty);
      expect(exported.snapshot.assets, isEmpty);
      await reopened.close();
      await repo.close();
    },
  );

  test('failed replace and removal preserve durable background and no orphan bytes', () async {
    final store = MemoryKeyValueStore();
    final repo = await LibraryRepository.open(store: store);
    final original = _picture(30);
    await repo.setLibraryBackground(original);
    final id = repo.settings[libraryBackgroundSettingKey];
    final keys = store.records.keys.toSet();
    store.failNextCommit = true;
    await expectLater(
      repo.setLibraryBackground(_picture(180)),
      throwsStateError,
    );
    expect(repo.settings[libraryBackgroundSettingKey], id);
    expect(store.records.keys.toSet(), keys);
    store.failNextCommit = true;
    await expectLater(repo.setLibraryBackground(null), throwsStateError);
    expect(repo.settings[libraryBackgroundSettingKey], id);
    expect(await repo.readAsset(id as String), original);
    await repo.close();
  });

  test(
    'resource cleanup protects active wallpaper and releases replaced images',
    () async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      await repo.setLibraryBackground(_picture(30));
      final old = repo.settings[libraryBackgroundSettingKey] as String;
      expect(await repo.collectUnusedAssets(), 0);
      await repo.setLibraryBackground(_picture(180));
      final current = repo.settings[libraryBackgroundSettingKey] as String;
      expect(await repo.collectUnusedAssets(), 1);
      expect(await repo.readAsset(old), isNull);
      expect(await repo.readAsset(current), isNotNull);
      await repo.setLibraryBackground(null);
      expect(await repo.collectUnusedAssets(), 1);
      await repo.close();
    },
  );

  test(
    'empty trash retains a background shared with deleted notebook media',
    () async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      await repo.setLibraryBackground(_picture(30));
      final id = repo.settings[libraryBackgroundSettingKey] as String;
      final note = await repo.createNotebook('回收站');
      await repo.saveNotebook(
        note.copyWith(
          pages: [
            NotePage(
              id: note.pages.first.id,
              background: PageBackground(
                kind: BackgroundKind.image,
                assetId: id,
              ),
            ),
          ],
        ),
      );
      await repo.trashNotebooks([note.id]);
      await repo.emptyTrash();
      expect(await repo.readAsset(id), isNotNull);
      expect(repo.settings[libraryBackgroundSettingKey], id);
      await repo.close();
    },
  );

  test('empty library backup contains wallpaper, replace restores it, stale picker is rejected', () async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    final original = _picture(30);
    await repo.setLibraryBackground(original);
    final backup = await repo.exportBackup();
    final snapshot = const SafeArchiveCodec()
        .decode(backup, expectBackup: true)
        .snapshot;
    final id = snapshot.settings[libraryBackgroundSettingKey] as String;
    expect(snapshot.assetBytes[id], original);
    final epoch = repo.restoreEpoch;
    await repo.setLibraryBackground(_picture(180));
    await repo.restoreBackup(backup, replace: true);
    expect(repo.settings[libraryBackgroundSettingKey], id);
    expect(await repo.readAsset(id), original);
    await expectLater(
      repo.setLibraryBackground(_picture(90), expectedRestoreEpoch: epoch),
      throwsStateError,
    );
    expect(repo.settings[libraryBackgroundSettingKey], id);
    await repo.close();
  });

  test('prepared backup and block compaction retain wallpaper', () async {
    final raw = _CachedStore();
    final repo = await LibraryRepository.openCatalog(
      store: await PageBlockStore.open(raw),
    );
    final note = await repo.createNotebook('缓存笔记');
    final background = _picture(180);
    await repo.setLibraryBackground(background);
    var steps = 0;
    while (repo.hasIdleWork) {
      expect(++steps, lessThan(30));
      await repo.prepareIdleStep(() => true);
    }
    expect(await repo.collectUnusedAssets(), 0);
    expect(
      await repo.readAsset(
        repo.settings[libraryBackgroundSettingKey] as String,
      ),
      background,
    );
    final backup = await repo.exportBackup();
    expect(raw.derivedCache.hits, greaterThan(0));
    final snapshot = const SafeArchiveCodec()
        .decode(backup, expectBackup: true)
        .snapshot;
    expect(snapshot.notebooks.single.id, note.id);
    expect(
      snapshot.assetBytes[snapshot.settings[libraryBackgroundSettingKey]],
      background,
    );
    await repo.close();
  });

  test(
    'merged backup remaps wallpaper asset collision and preserves local choice',
    () async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final local = await repo.putAsset(_picture(30), filename: 'local.png');
      final donor = await LibraryRepository.open(store: MemoryKeyValueStore());
      final incomingBytes = _picture(180);
      await donor.setLibraryBackground(incomingBytes);
      final incoming = donor.assets.values.single;
      final collision = LibrarySnapshot(
        notebooks: [],
        folders: [],
        settings: {libraryBackgroundSettingKey: local.id},
        assets: {
          local.id: AssetRecord(
            id: local.id,
            filename: incoming.filename,
            mimeType: incoming.mimeType,
            size: incoming.size,
            sha256: incoming.sha256,
          ),
        },
        assetBytes: {local.id: incomingBytes},
        recent: {},
      );
      final backup = const SafeArchiveCodec().encode(collision, backup: true);
      await repo.restoreBackup(backup);
      final selected = repo.settings[libraryBackgroundSettingKey] as String;
      expect(selected, isNot(local.id));
      expect(await repo.readAsset(selected), incomingBytes);
      expect(await repo.readAsset(local.id), _picture(30));
      await repo.setLibraryBackground(_picture(30));
      await repo.restoreBackup(backup);
      expect(repo.settings[libraryBackgroundSettingKey], local.id);
      await donor.close();
      await repo.close();
    },
  );

  test(
    'archive and settings reject a missing or invalid wallpaper reference',
    () async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      await expectLater(
        repo.saveSettings({libraryBackgroundSettingKey: 'missing'}),
        throwsFormatException,
      );
      await expectLater(
        repo.saveSettings({libraryBackgroundSettingKey: '../bad'}),
        throwsFormatException,
      );
      expect(
        () => const SafeArchiveCodec().encode(
          LibrarySnapshot(
            notebooks: [],
            folders: [],
            settings: {libraryBackgroundSettingKey: 'missing'},
            assets: {},
            assetBytes: {},
            recent: {},
          ),
          backup: true,
        ),
        throwsFormatException,
      );
      await repo.close();
    },
  );
}
