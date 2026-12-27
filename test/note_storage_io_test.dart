import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/data/derived_cache.dart';
import 'package:lightweight_notes/data/idle_page_scope.dart';
import 'package:lightweight_notes/platform/derived_cache_io.dart';
import 'package:lightweight_notes/platform/note_storage_io.dart';
import 'package:lightweight_notes/platform/note_storage_usage.dart';

Future<({int releasedBytes, bool incomplete})> _clearAt(
  String root, {
  required bool automatic,
}) async {
  final cache = FileDerivedCache(Directory('$root/derived-cache-v1'));
  try {
    return await clearDerivedStorage(cache, automatic: automatic);
  } finally {
    await cache.close();
  }
}

void main() {
  late Directory root;
  setUp(() async {
    final base = await Directory('build/tool-temp/note-storage-tests')
        .create(recursive: true);
    root = await base.createTemp('case-');
    root = Directory(await root.resolveSymbolicLinks());
  });
  tearDown(() async => root.delete(recursive: true));

  Future<File> write(String relative, int size) async {
    final file = File('${root.path}/$relative');
    await file.parent.create(recursive: true);
    final handle = await file.open(mode: FileMode.write);
    try {
      await handle.truncate(size);
    } finally {
      await handle.close();
    }
    return file;
  }

  test('usage model defaults and complete categorized file lengths', () async {
    expect(const NoteStorageUsage().totalBytes, 0);
    expect(const NoteStorageUsage().incomplete, isFalse);
    await write('blobs/body', 11);
    await write('snapshot-pins/active.json', 2);
    await write('index.json', 3);
    await write('derived-cache-v1/completed.entry', 7);
    await write('derived-cache-v1/in-progress.entry.pending', 5);
    await write('sync-sdk-v1/app/journal.sqlite', 13);
    await write('sync-sdk-v1/app/journal.sqlite-wal', 17);
    await write('sync-sdk-v1/app/journal.sqlite-shm', 19);
    await write('sync-sdk-v1/app.retired/journal.sqlite', 23);
    await write('sync-sdk-v1/app/attachments/aa/content', 29);
    await write('sync-sdk-v1/app.retired/attachments/bb', 31);
    await write('sync-sdk-v1/app/file-delivery-v1/attachments/cc/body', 11);
    await write('sync-sdk-v1/app/staging/item', 37);
    await write('sync-sdk-v1/app/profile.json', 41);
    await write('sync-sdk-v1/app.active', 43);
    final usage = await scanNoteStorage(root.path);
    expect(usage.libraryBytes, 16);
    expect(usage.cacheBytes, 12);
    expect(usage.journalBytes, 72);
    expect(usage.attachmentBytes, 71);
    expect(usage.syncOtherBytes, 121);
    expect(usage.otherBytes, 0);
    expect(usage.totalBytes, 292);
    expect(usage.incomplete, isFalse);
  });

  test(
    'manual reclamation removes completed cache only and reports bytes',
    () async {
      final cache = FileDerivedCache(
        Directory('${root.path}/derived-cache-v1'),
      );
      addTearDown(cache.close);
      await cache.put('page', 'v1', Uint8List.fromList([1, 2, 3]));
      final held = await cache.get('page', 'v1');
      final usage = await scanNoteStorage(root.path);
      final protected = [
        await write('derived-cache-v1/current.entry.pending', 7),
        await write('derived-cache-v1/unknown.bin', 11),
        await write('derived-cache-v1/nested/unknown.entry', 13),
        await write('blobs/body', 17),
        await write('snapshot-pins/open.json', 19),
        await write('sync-sdk-v1/app/journal.sqlite', 23),
        await write('sync-sdk-v1/app/attachments/data', 29),
        await write('sync-sdk-v1/app/staging/data', 31),
      ];
      expect(await _clearAt(root.path, automatic: false), (
        releasedBytes: usage.cacheBytes,
        incomplete: false,
      ));
      expect(held, [1, 2, 3]);
      expect(await cache.get('page', 'v1'), isNull);
      for (final file in protected) {
        expect(await file.exists(), isTrue, reason: file.path);
      }
      expect(await _clearAt(root.path, automatic: false), (
        releasedBytes: 0,
        incomplete: false,
      ));
      await cache.put('page', 'v2', Uint8List.fromList([4]));
      expect(await cache.get('page', 'v2'), [4]);
    },
  );

  test(
    'automatic maintenance preserves warm cache within existing budget',
    () async {
      final cache = FileDerivedCache(
        Directory('${root.path}/derived-cache-v1'),
      );
      addTearDown(cache.close);
      await cache.put('page', 'v', Uint8List.fromList([8]));
      expect(await _clearAt(root.path, automatic: true), (
        releasedBytes: 0,
        incomplete: false,
      ));
      expect(await cache.get('page', 'v'), [8]);
    },
  );

  test('automatic maintenance evicts oldest entries only to budget', () async {
    final old = await write('derived-cache-v1/old.entry', derivedCacheMaxBytes);
    await old.setLastModified(DateTime(2020));
    final recent = await write('derived-cache-v1/recent.entry', 9);
    expect(await _clearAt(root.path, automatic: true), (
      releasedBytes: derivedCacheMaxBytes,
      incomplete: false,
    ));
    expect(await old.exists(), isFalse);
    expect(await recent.exists(), isTrue);
  });

  test('automatic maintenance stops when the idle window is revoked', () async {
    final old = await write(
      'derived-cache-v1/old.entry',
      derivedCacheMaxBytes + 1,
    );
    expect(
      await withIdlePagePriority(
        () => _clearAt(root.path, automatic: true),
        () => false,
      ),
      (releasedBytes: 0, incomplete: false),
    );
    expect(await old.exists(), isTrue);
  });

  test('missing stores are incomplete for scanning and maintenance never creates directories', () async {
    final missing = '${root.path}/not-created';
    expect((await scanNoteStorage(missing)).incomplete, isTrue);
    expect(await _clearAt(missing, automatic: false), (
      releasedBytes: 0,
      incomplete: false,
    ));
    expect(await Directory(missing).exists(), isFalse);
    expect(await _clearAt(root.path, automatic: false), (
      releasedBytes: 0,
      incomplete: false,
    ));
    expect(await Directory('${root.path}/derived-cache-v1').exists(), isFalse);
  });

  test(
    'links are skipped by scan and cleanup including linked cache roots',
    () async {
      final outside = await write('outside/keep.entry', 101);
      final store = await Directory('${root.path}/store').create();
      final link = Link('${store.path}/derived-cache-v1');
      try {
        await link.create(outside.parent.path);
      } on FileSystemException catch (error) {
        markTestSkipped(
          'Host cannot create test links: ${error.osError?.errorCode}',
        );
        return;
      }
      final usage = await scanNoteStorage(store.path);
      expect(usage.totalBytes, 0);
      expect(usage.incomplete, isTrue);
      expect(await _clearAt(store.path, automatic: false), (
        releasedBytes: 0,
        incomplete: true,
      ));
      expect(await outside.length(), 101);
      expect(await File('${outside.parent.path}/cache.lock').exists(), isFalse);
      await link.delete();
      final cache = await Directory('${store.path}/derived-cache-v1').create();
      await Link('${cache.path}/linked.entry').create(outside.path);
      expect(await _clearAt(store.path, automatic: false), (
        releasedBytes: 0,
        incomplete: true,
      ));
      expect(await outside.length(), 101);
    },
  );
  test(
    'blocked cache lock reports incomplete without changing ordinary misses',
    () async {
      await Directory('${root.path}/derived-cache-v1/cache.lock')
          .create(recursive: true);
      await write('derived-cache-v1/keep.entry', 17);
      expect(await _clearAt(root.path, automatic: false), (
        releasedBytes: 0,
        incomplete: true,
      ));
      expect(
        await File('${root.path}/derived-cache-v1/keep.entry').length(),
        17,
      );
      final cache = FileDerivedCache(
        Directory('${root.path}/derived-cache-v1'),
      );
      expect(await cache.get('page', 'v'), isNull);
      await cache.close();
    },
  );

  test(
    'partial cleanup retains released count and reports uncertain entries',
    () async {
      await write('derived-cache-v1/completed.entry', 37);
      await Directory('${root.path}/derived-cache-v1/uncertain.entry').create();
      expect(await _clearAt(root.path, automatic: false), (
        releasedBytes: 37,
        incomplete: true,
      ));
      expect(
        await Directory('${root.path}/derived-cache-v1/uncertain.entry')
            .exists(),
        isTrue,
      );
    },
  );
}
