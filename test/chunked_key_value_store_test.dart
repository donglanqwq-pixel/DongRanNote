import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/platform/storage_io.dart';
import 'package:lightweight_notes/experiments/chunked_key_value_store.dart';

// Isolated synthetic snapshot/CAS oracle; deliberately NOT ordinary MemoryStore.
class _MemoryBackend {
  Map<String, Uint8List> records = {};
  int revision = 0;
  bool fail = false, loseAck = false;
  _Snapshot open() => _Snapshot(this);
}

class _Snapshot implements SnapshotKeyValueStore {
  _Snapshot(this.backend)
    : revision = backend.revision,
      records = {
        for (final e in backend.records.entries)
          e.key: Uint8List.fromList(e.value),
      };
  final _MemoryBackend backend;
  int revision;
  Map<String, Uint8List> records;
  @override
  Future<Uint8List?> read(String key) async =>
      records[key] == null ? null : Uint8List.fromList(records[key]!);
  @override
  Future<List<String>> keys() async => records.keys.toList();
  @override
  Future<void> commit(
    Map<String, Uint8List> writes, {
    Set<String> deletes = const {},
  }) async {
    if (revision != backend.revision) throw const StoreConflictException();
    if (backend.fail) {
      backend.fail = false;
      throw StateError('Injected before publication');
    }
    final next = {...records};
    for (final key in deletes) {
      next.remove(key);
    }
    for (final e in writes.entries) {
      next[e.key] = Uint8List.fromList(e.value);
    }
    backend.records = next;
    backend.revision++;
    records = next;
    revision = backend.revision;
    if (backend.loseAck) {
      backend.loseAck = false;
      throw StateError('Acknowledgement lost after publication');
    }
  }

  @override
  Future<void> close() async {}
}

class _ControlledStore implements SnapshotKeyValueStore {
  _ControlledStore(this.inner);
  final SnapshotKeyValueStore inner;
  Completer<void>? reached, release;
  bool pause = false, failClose = false;
  int closeCalls = 0;
  @override
  Future<Uint8List?> read(String key) async {
    final value = await inner.read(key);
    if (pause && key == 'page/data') {
      pause = false;
      reached!.complete();
      await release!.future;
    }
    return value;
  }

  @override
  Future<List<String>> keys() => inner.keys();
  @override
  Future<void> commit(
    Map<String, Uint8List> writes, {
    Set<String> deletes = const {},
  }) => inner.commit(writes, deletes: deletes);
  @override
  Future<void> close() async {
    closeCalls++;
    if (failClose) {
      failClose = false;
      throw StateError('close failed');
    }
    await inner.close();
  }
}

void main() {
  Uint8List bytes(String s) => Uint8List.fromList(utf8.encode(s));
  final catalog = Uint8List.fromList(
    utf8.encode(
      '{ "version" : 1, "revision":0, "notebooks":[], "folders":[] }\n',
    ),
  );
  Future<ChunkedKeyValueStore> open(SnapshotKeyValueStore s) =>
      ChunkedKeyValueStore.open(
        s,
        enableExperimentalWrites: true,
        chunkBytes: 32,
      );
  test(
    'registered missing page rejects while absent logical page stays null',
    () async {
      final db = _MemoryBackend();
      final raw = db.open();
      await raw.commit({'catalog': catalog});
      final adapter = await open(raw);
      await adapter.commit({'page/data': bytes('data' * 100)});
      db.records.remove('page/data');
      final reopened = await open(db.open());
      await expectLater(reopened.read('page/data'), throwsFormatException);
      expect(await reopened.read('page/never-existed'), isNull);
      // Orphan marker is corruption even if both registry entry and page vanished.
      final physical = jsonDecode(utf8.decode(db.records['catalog']!)) as Map;
      (physical['pageManifests'] as Map).remove('page/data');
      db.records['catalog'] = bytes(jsonEncode(physical));
      final orphan = await open(db.open());
      await expectLater(orphan.read('page/data'), throwsFormatException);
    },
  );
  test('FileStore previous-generation recovery warning reaches repository through adapter', () async {
    final dir = await (await Directory('build').create(recursive: true))
        .createTemp('chunk-recovery-');
    try {
      final seed = await LibraryRepository.open(
        store: await FileKeyValueStore.open(dir),
      );
      final note = await seed.createNotebook('original');
      await seed.close();
      final repo = await LibraryRepository.open(
        store: await open(await FileKeyValueStore.open(dir)),
      );
      await repo.saveNotebook(
        repo.notebook(note.id)!.copyWith(title: 'generation one'),
      );
      await repo.saveNotebook(
        repo.notebook(note.id)!.copyWith(title: 'generation two'),
      );
      await repo.close();
      await File('${dir.path}/index.json').writeAsString('{partial');
      final backing = await FileKeyValueStore.open(dir);
      expect(backing.recoveredPreviousIndex, isTrue);
      final adapter = await open(backing);
      final recovered = await LibraryRepository.open(store: adapter);
      expect(recovered.recoveryWarning, isNotNull);
      expect(recovered.recoveryWarning, backing.recoveryWarning);
      expect(recovered.notebook(note.id)!.title, 'generation one');
      expect((await recovered.checkIntegrity()).errors, isEmpty);
      await recovered.close();
    } finally {
      await dir.delete(recursive: true);
    }
  });

  test('page reads serialize with commit; failed close can retry but not resume writes', () async {
    final db = _MemoryBackend();
    final raw = db.open();
    await raw.commit({'catalog': catalog});
    final backing = _ControlledStore(raw);
    final adapter = await open(backing);
    await adapter.commit({'page/data': bytes('old' * 100)});
    backing.reached = Completer<void>();
    backing.release = Completer<void>();
    backing.pause = true;
    final reading = adapter.read('page/data');
    await backing.reached!.future;
    final saving = adapter.commit({'page/data': bytes('new' * 100)});
    backing.release!.complete();
    expect(await reading, bytes('old' * 100));
    await saving;
    expect(await adapter.read('page/data'), bytes('new' * 100));
    backing.failClose = true;
    await expectLater(adapter.close(), throwsStateError);
    await expectLater(
      adapter.commit({'page/no': bytes('no')}),
      throwsStateError,
    );
    await adapter.close();
    expect(backing.closeCalls, 2);
  });

  test(
    'FileStore repository opt-in roundtrip and physical catalog gate',
    () async {
      final dir = await (await Directory('build').create(recursive: true))
          .createTemp('chunk-repo-');
      try {
        final raw = await FileKeyValueStore.open(dir);
        final seed = await LibraryRepository.open(store: raw);
        final note = await seed.createNotebook('chunk note');
        final adapter = await open(await FileKeyValueStore.open(dir));
        final repo = await LibraryRepository.open(store: adapter);
        final edited = repo
            .notebook(note.id)!
            .copyWith(
              title: 'changed',
              pages: [repo.notebook(note.id)!.pages.first.copyWith(width: 777)],
            );
        await repo.saveNotebook(edited);
        expect((await repo.checkIntegrity()).errors, isEmpty);
        final archive = await repo.exportNative(note.id);
        final restored = await LibraryRepository.open(
          store: MemoryKeyValueStore(),
        );
        expect((await restored.importNative(archive)).title, 'changed');
        await repo.close();
        await seed.close();
        await restored.close();
        await expectLater(
          LibraryRepository.open(store: await FileKeyValueStore.open(dir)),
          throwsFormatException,
        );
        final reopened = await LibraryRepository.open(
          store: await open(await FileKeyValueStore.open(dir)),
        );
        expect(reopened.notebook(note.id)!.title, 'changed');
        await reopened.close();
      } finally {
        await dir.delete(recursive: true);
      }
    },
  );
  test('missing marker or corrupted block rejects rather than returning a manifest', () async {
    final db = _MemoryBackend();
    final raw = db.open();
    await raw.commit({'catalog': catalog});
    final adapter = await open(raw);
    await adapter.commit({'page/data': bytes('content' * 100)});
    final markerKey = db.records.keys.firstWhere(
      (k) => k.startsWith('_dn_chunks_v1/page/'),
    );
    final marker = db.records.remove(markerKey)!;
    final missing = await open(db.open());
    await expectLater(missing.read('page/data'), throwsFormatException);
    db.records[markerKey] = marker;
    final blockKey = db.records.keys.firstWhere(
      (k) => k.startsWith('_dn_chunks_v1/block/'),
    );
    db.records[blockKey] = bytes('wrong');
    await expectLater(
      (await open(db.open())).read('page/data'),
      throwsFormatException,
    );
  });
  test('same-adapter writes serialize, preserve caller bytes and advance physical generation', () async {
    final db = _MemoryBackend();
    final raw = db.open();
    await raw.commit({'catalog': catalog});
    final adapter = await open(raw);
    final data = bytes('original' * 100);
    final expected = Uint8List.fromList(data);
    final one = adapter.commit({'page/a': data});
    data.fillRange(0, data.length, 0);
    final two = adapter.commit({'page/b': bytes('second')});
    await Future.wait([one, two]);
    expect(await adapter.read('page/a'), expected);
    expect(await adapter.read('page/b'), bytes('second'));
    final physical = jsonDecode(utf8.decode(db.records['catalog']!)) as Map;
    expect(physical['generation'], 2);
    expect(await adapter.read('catalog'), catalog);
  });

  test('raw magic, binary, empty pages and catalog exact bytes survive activation/reopen', () async {
    final db = _MemoryBackend();
    final raw = db.open();
    await raw.commit({
      'catalog': catalog,
      'page/legacy': bytes('DNRCHUNK2\nraw collision'),
    });
    final store = await open(raw);
    expect(await store.read('page/legacy'), bytes('DNRCHUNK2\nraw collision'));
    final values = {
      'page/magic': bytes('DNRCHUNK2\nanything'),
      'page/binary': Uint8List.fromList(List.generate(255, (i) => i)),
      'page/empty': Uint8List(0),
    };
    await store.commit(values);
    final reopened = await open(db.open());
    for (final e in values.entries) {
      expect(await reopened.read(e.key), e.value);
    }
    expect(await reopened.read('catalog'), catalog);
    expect(
      await reopened.read('page/legacy'),
      bytes('DNRCHUNK2\nraw collision'),
    );
    expect(
      (await reopened.keys()).any((k) => k.startsWith('_dn_chunks_v1/')),
      false,
    );
    await expectLater(
      LibraryRepository.open(store: db.open()),
      throwsFormatException,
    );
  });
  test('reserved legacy key collision and missing explicit opt-in reject without mutation', () async {
    final db = _MemoryBackend();
    final raw = db.open();
    await raw.commit({'catalog': catalog, '_dn_chunks_v1/user': bytes('keep')});
    await expectLater(open(raw), throwsFormatException);
    await expectLater(
      ChunkedKeyValueStore.open(raw, enableExperimentalWrites: false),
      throwsArgumentError,
    );
    expect(db.revision, 1);
    expect(await raw.read('_dn_chunks_v1/user'), bytes('keep'));
  });
  test('failed atomic batch leaves old catalog/page, stale writer loses, uncertain ack reopens complete', () async {
    final db = _MemoryBackend();
    final raw = db.open();
    await raw.commit({'catalog': catalog, 'page/old': bytes('old')});
    final a = await open(raw), b = await open(db.open());
    db.fail = true;
    await expectLater(
      a.commit({'page/new': bytes('large' * 100)}, deletes: {'page/old'}),
      throwsStateError,
    );
    expect(db.records['catalog'], catalog);
    expect(db.records.keys.any((k) => k.startsWith('_dn_chunks_v1/')), false);
    await a.commit({'page/new': bytes('large' * 100)}, deletes: {'page/old'});
    await expectLater(
      b.commit({'page/stale': bytes('bad')}),
      throwsA(isA<StoreConflictException>()),
    );
    db.loseAck = true;
    await expectLater(
      a.commit({'page/after': bytes('complete' * 100)}),
      throwsStateError,
    );
    final recovered = await open(db.open());
    expect(await recovered.read('page/after'), bytes('complete' * 100));
    expect(await recovered.read('page/old'), isNull);
  });
  test('FileStore complete transactions, concurrent CAS, failed publication and reopen', () async {
    final dir = await (await Directory('build').create(recursive: true))
        .createTemp('chunk-native-');
    try {
      final raw = await FileKeyValueStore.open(dir);
      await raw.commit({'catalog': catalog, 'page/legacy': bytes('raw')});
      final a = await open(raw);
      final b = await open(await FileKeyValueStore.open(dir));
      final obstruction = await Directory('${dir.path}/index.json.pending')
          .create();
      await expectLater(
        a.commit({'page/new': bytes('big' * 100)}),
        throwsA(isA<FileSystemException>()),
      );
      await obstruction.delete();
      expect(
        await (await FileKeyValueStore.open(dir)).read('catalog'),
        catalog,
      );
      await a.commit({'page/new': bytes('big' * 100)});
      await expectLater(
        b.commit({'page/stale': bytes('no')}),
        throwsA(isA<StoreConflictException>()),
      );
      final recovered = await open(await FileKeyValueStore.open(dir));
      expect(await recovered.read('page/new'), bytes('big' * 100));
      expect(await recovered.read('page/legacy'), bytes('raw'));
      await expectLater(
        LibraryRepository.open(store: await FileKeyValueStore.open(dir)),
        throwsFormatException,
      );
    } finally {
      await dir.delete(recursive: true);
    }
  });
}
