import 'dart:convert';
import 'dart:io';
import 'dart:ui';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/platform/storage_io.dart';
import 'package:lightweight_notes/experiments/incremental_object_store.dart';

class _LoseAck implements SnapshotKeyValueStore {
  _LoseAck(this.inner);
  final SnapshotKeyValueStore inner;
  bool lose = false;
  @override
  Future<Uint8List?> read(String key) => inner.read(key);
  @override
  Future<List<String>> keys() => inner.keys();
  @override
  Future<void> commit(
    Map<String, Uint8List> writes, {
    Set<String> deletes = const {},
  }) async {
    await inner.commit(writes, deletes: deletes);
    if (lose) {
      lose = false;
      throw StateError('Committed but acknowledgement lost');
    }
  }

  @override
  Future<void> close() => inner.close();
}

void main() {
  late Directory dir;
  setUp(() async {
    dir = await (await Directory('build').create(recursive: true))
        .createTemp('object-store-');
  });
  tearDown(() async {
    await dir.delete(recursive: true);
  });
  Future<IncrementalObjectStore> make({int cache = 1024}) async {
    final backing = await FileKeyValueStore.open(dir);
    if (await backing.read('catalog') == null) {
      await backing.commit({
        'catalog': Uint8List.fromList(
          utf8.encode('{"version":1,"revision":0,"notebooks":[],"folders":[]}'),
        ),
      });
    }
    return IncrementalObjectStore.open(
      backing,
      enableExperimentalWrites: true,
      cacheLimit: cache,
    );
  }

  NoteObject ink(int id) => NoteObject(
    id: 'ink$id',
    type: ObjectType.ink,
    points: List.generate(
      100,
      (i) => InkPoint(i.toDouble(), id.toDouble(), pressure: .25),
    ),
  );
  Future<void> equivalent(
    IncrementalObjectStore s,
    String key,
    NotePage page,
  ) async {
    final logical =
        jsonDecode(utf8.decode((await s.read(key))!)) as Map<String, dynamic>;
    expect(NotePage.fromJson(logical).toJson(), page.toJson());
  }

  test('identity cache disabled re-encodes but does not duplicate persistent records', () async {
    final raw = await FileKeyValueStore.open(dir);
    await raw.commit({
      'catalog': Uint8List.fromList(utf8.encode('{"version":1}')),
    });
    final s = await IncrementalObjectStore.open(
      raw,
      enableExperimentalWrites: true,
      enableIdentityCache: false,
    );
    final page = NotePage(id: 'p', objects: [ink(1)]);
    await s.commitPages({'page/n/p': page});
    expect(s.lastEncodedObjects, 1);
    expect(s.lastWrittenObjectRecords, 1);
    expect(s.cacheEntryCount, 0);
    expect(s.cacheByteCount, 0);
    final recordCount = (await s.backing.keys())
        .where((k) => k.startsWith('${IncrementalObjectStore.prefix}record/'))
        .length;
    await s.commitPages({'page/n/p': page});
    expect(s.lastEncodedObjects, 1);
    expect(s.lastWrittenObjectRecords, 0);
    expect(s.cacheEntryCount, 0);
    expect(s.cacheByteCount, 0);
    expect(
      (await s.backing.keys())
          .where((k) => k.startsWith('${IncrementalObjectStore.prefix}record/'))
          .length,
      recordCount,
    );
    await equivalent(s, 'page/n/p', page);
  });

  test('orphan marker fails closed after registry and page vanish', () async {
    final s = await make();
    final page = NotePage(id: 'p', objects: [ink(1)]);
    await s.commitPages({'page/n/p': page});
    final raw = await FileKeyValueStore.open(dir);
    final physical =
        jsonDecode(utf8.decode((await raw.read('catalog'))!)) as Map;
    (physical['pages'] as Map).remove('page/n/p');
    await raw.commit(
      {'catalog': Uint8List.fromList(utf8.encode(jsonEncode(physical)))},
      deletes: {'page/n/p'},
    );
    final reopened = await make();
    await expectLater(reopened.read('page/n/p'), throwsFormatException);
    expect(await reopened.read('page/n/absent'), isNull);
  });
  test('physical catalog expansion and invalid background reject before publication/cache change', () async {
    final raw = await FileKeyValueStore.open(dir);
    final originalCatalog = Uint8List.fromList(
      utf8.encode('{"version":1,"notebooks":[],"folders":[]}'),
    );
    await raw.commit({'catalog': originalCatalog});
    final s = await IncrementalObjectStore.open(
      raw,
      enableExperimentalWrites: true,
      recordLimit: 4096,
    );
    final first = NoteObject(id: 't', type: ObjectType.text, text: 'first');
    final page = NotePage(id: 'p', objects: [first]);
    await s.commitPages({'page/n/p': page});
    final before = (await s.read('page/n/p'))!,
        cache = s.cacheEntryCount,
        cacheBytes = s.cacheByteCount;
    final newObject = first.copyWith(text: 'changed');
    final largeCatalog = Uint8List.fromList(
      utf8.encode(jsonEncode({'version': 1, 'padding': 'x' * 3000})),
    );
    expect(largeCatalog.length, lessThan(4096));
    await expectLater(
      s.commitPages(
        {
          'page/n/p': page.copyWith(objects: [newObject]),
        },
        records: {'catalog': largeCatalog},
      ),
      throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'message',
          contains('Physical catalog'),
        ),
      ),
    );
    expect(await s.read('page/n/p'), before);
    expect(s.cacheEntryCount, cache);
    expect(s.cacheByteCount, cacheBytes);
    await expectLater(
      s.commitPages({
        'page/n/p': page.copyWith(
          background: const PageBackground(
            kind: BackgroundKind.pdf,
            sourcePage: -1,
          ),
          objects: [newObject],
        ),
      }),
      throwsFormatException,
    );
    expect(await s.read('page/n/p'), before);
    expect(s.cacheEntryCount, cache);
    expect(s.cacheByteCount, cacheBytes);
    await s.commitPages({
      'page/n/p': page.copyWith(objects: [newObject]),
    });
    expect(s.lastEncodedObjects, 1);
  });

  test(
    'encoded cache byte budget and cold reopen metrics are explicit',
    () async {
      final raw = await FileKeyValueStore.open(dir);
      await raw.commit({
        'catalog': Uint8List.fromList(
          utf8.encode('{"version":1,"notebooks":[],"folders":[]}'),
        ),
      });
      final s = await IncrementalObjectStore.open(
        raw,
        enableExperimentalWrites: true,
        cacheLimit: 100,
        cacheEncodedBytes: 4096,
      );
      final objects = List.generate(3, ink),
          page = NotePage(id: 'p', objects: List.generate(0, ink));
      final populated = page.copyWith(objects: objects);
      await s.commitPages({'page/n/p': populated});
      expect(s.cacheByteCount, lessThanOrEqualTo(4096));
      expect(s.cacheEntryCount, 1);
      final reopened = await make();
      await reopened.commitPages({'page/n/p': populated});
      expect(reopened.lastEncodedObjects, 3);
      expect(reopened.lastWrittenObjectRecords, 0);
      print(
        jsonEncode({
          'case': 'cold-reopen',
          'encodedObjectCount': reopened.lastEncodedObjects,
          'submittedValueBytes': reopened.lastSubmittedBytes,
          'cacheEntryCount': reopened.cacheEntryCount,
          'cacheByteCount': reopened.cacheByteCount,
        }),
      );
    },
  );

  test('lost acknowledgement reopens complete; new identity reuses blob and reorder encodes zero', () async {
    final raw = await FileKeyValueStore.open(dir);
    await raw.commit({
      'catalog': Uint8List.fromList(
        utf8.encode('{"version":1,"notebooks":[],"folders":[]}'),
      ),
    });
    final uncertain = _LoseAck(raw);
    final s = await IncrementalObjectStore.open(
      uncertain,
      enableExperimentalWrites: true,
    );
    final first = ink(1), second = ink(2);
    final page = NotePage(id: 'p', objects: [first, second]);
    uncertain.lose = true;
    await expectLater(s.commitPages({'page/n/p': page}), throwsStateError);
    final recovered = await make();
    await equivalent(recovered, 'page/n/p', page);
    await s.commitPages({'page/n/p': page});
    expect(s.lastEncodedObjects, 2);
    expect(s.lastWrittenObjectRecords, 0);
    final fresh = NoteObject.fromJson(first.toJson());
    final renamedIdentity = page.copyWith(objects: [fresh, second]);
    await s.commitPages({'page/n/p': renamedIdentity});
    expect(s.lastEncodedObjects, 1);
    expect(s.lastWrittenObjectRecords, 0);
    final reordered = page.copyWith(objects: [second, fresh]);
    await s.commitPages({'page/n/p': reordered});
    expect(s.lastEncodedObjects, 0);
    await equivalent(s, 'page/n/p', reordered);
  });

  test('hot append/edit/delete/undo/redo encode only misses and preserve ordered page model', () async {
    final s = await make();
    final objects = List.generate(100, ink);
    var page = NotePage(id: 'p', objects: objects);
    await s.commitPages({'page/n/p': page});
    final cold = s.lastSubmittedBytes;
    expect(s.lastEncodedObjects, 100);
    final original = page;
    page = page.copyWith(objects: [...objects, ink(100)]);
    await s.commitPages({'page/n/p': page});
    expect(s.lastEncodedObjects, 1);
    expect(s.lastWrittenObjectRecords, 1);
    expect(s.lastSubmittedBytes, lessThan(cold));
    await equivalent(s, 'page/n/p', page);
    final appendBytes = s.lastSubmittedBytes;
    final rawPageJsonBytes = utf8.encode(jsonEncode(page.toJson())).length;
    final changed = page.objects[50].copyWith(color: 0xff123456);
    page = page.copyWith(
      objects: [...page.objects.take(50), changed, ...page.objects.skip(51)],
    );
    await s.commitPages({'page/n/p': page});
    expect(s.lastEncodedObjects, 1);
    await equivalent(s, 'page/n/p', page);
    page = page.copyWith(
      objects: [...page.objects.take(20), ...page.objects.skip(21)],
    );
    await s.commitPages({'page/n/p': page});
    expect(s.lastEncodedObjects, 0);
    expect(s.lastWrittenObjectRecords, 0);
    await equivalent(s, 'page/n/p', page);
    final redo = page;
    await s.commitPages({'page/n/p': original});
    expect(s.lastEncodedObjects, 0);
    await equivalent(s, 'page/n/p', original);
    await s.commitPages({'page/n/p': redo});
    expect(s.lastEncodedObjects, 0);
    await equivalent(s, 'page/n/p', redo);
    print(
      jsonEncode({
        'metric': 'submitted_record_payload_bytes_not_disk_IO',
        'cold_objects': 100,
        'cold_bytes': cold,
        'append_objects': 1,
        'append_bytes': appendBytes,
        'rawPageJsonBytes': rawPageJsonBytes,
        'submitted_to_raw_ratio': appendBytes / rawPageJsonBytes,
      }),
    );
  });
  test(
    'over-cache page is bounded and honestly reports cold misses on append',
    () async {
      final s = await make(cache: 4);
      final objects = List.generate(10, ink);
      final page = NotePage(id: 'p', objects: objects);
      await s.commitPages({'page/n/p': page});
      expect(s.lastEncodedObjects, 10);
      await s.commitPages({
        'page/n/p': page.copyWith(objects: [...objects, ink(10)]),
      });
      expect(s.lastEncodedObjects, 7);
      expect(s.lastWrittenObjectRecords, 1);
      print(
        jsonEncode({
          'cache': 4,
          'page_objects': 11,
          'encoded_on_append': s.lastEncodedObjects,
          'new_object_records': s.lastWrittenObjectRecords,
          'submitted_bytes': s.lastSubmittedBytes,
        }),
      );
    },
  );
  test('image/text/shape and linked cross-page views retain independent full metadata atomically', () async {
    final s = await make();
    final source = ink(1)
        .copyWith(crossPageId: 'linked', position: const Offset(2, 3));
    final other = source.copyWith(id: 'other', position: const Offset(2, -100));
    final a = NotePage(
      id: 'a',
      objects: [
        source,
        NoteObject(
          id: 'img',
          type: ObjectType.image,
          assetId: 'asset',
          crop: const Rect.fromLTWH(.1, .2, .3, .4),
        ),
        NoteObject(id: 'text', type: ObjectType.text, text: '中文'),
        NoteObject(id: 'shape', type: ObjectType.shape),
      ],
    );
    final b = NotePage(id: 'b', objects: [other]);
    await s.commitPages({'page/n/a': a, 'page/n/b': b});
    await equivalent(s, 'page/n/a', a);
    await equivalent(s, 'page/n/b', b);
    final movedA = a.copyWith(
          objects: [
            source.copyWith(position: const Offset(20, 30)),
            ...a.objects.skip(1),
          ],
        ),
        movedB = b.copyWith(
          objects: [other.copyWith(position: const Offset(20, -70))],
        );
    await s.commitPages({'page/n/a': movedA, 'page/n/b': movedB});
    expect(s.lastEncodedObjects, 2);
    await equivalent(s, 'page/n/a', movedA);
    await equivalent(s, 'page/n/b', movedB);
  });
  test('failed publication does not advance cache; stale instance refuses unsafe merge', () async {
    final a = await make();
    final b = await make();
    final page = NotePage(id: 'p', objects: [ink(1)]);
    final obstruction = await Directory('${dir.path}/index.json.pending')
        .create();
    await expectLater(
      a.commitPages({'page/n/p': page}),
      throwsA(isA<FileSystemException>()),
    );
    expect(await a.read('page/n/p'), isNull);
    await obstruction.delete();
    await a.commitPages({'page/n/p': page});
    expect(a.lastEncodedObjects, 1);
    await expectLater(
      b.commitPages({
        'page/n/q': NotePage(id: 'q', objects: [ink(2)]),
      }),
      throwsA(isA<StoreConflictException>()),
    );
    final reopened = await make();
    await equivalent(reopened, 'page/n/p', page);
    expect(await reopened.read('page/n/q'), isNull);
    await expectLater(
      LibraryRepository.open(store: await FileKeyValueStore.open(dir)),
      throwsFormatException,
    );
  });
}
