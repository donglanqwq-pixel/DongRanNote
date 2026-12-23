import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/page_block_store.dart';
import 'package:lightweight_notes/platform/storage_io.dart';
import 'package:lightweight_notes/data/store_contract.dart';

Future<Process> _startPosixLockHolder(String lockPath) async {
  final child = await Process.start('python3', [
    '-u',
    '-c',
    "import fcntl,sys; f=open(sys.argv[1],'a'); fcntl.lockf(f,fcntl.LOCK_EX); print('locked',flush=True); sys.stdin.readline()",
    lockPath,
  ]);
  try {
    expect(
      await child.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .first
          .timeout(const Duration(seconds: 5)),
      'locked',
    );
    return child;
  } catch (_) {
    child.kill();
    await child.exitCode;
    rethrow;
  }
}

Future<Future<void> Function()> _holdWriterLock(Directory dir) async {
  final path = '${dir.path}/writer.lock';
  if (Platform.isWindows) {
    final handle = await File(path).open(mode: FileMode.append);
    try {
      await handle.lock();
      return handle.close;
    } catch (_) {
      await handle.close();
      rethrow;
    }
  }
  final child = await _startPosixLockHolder(path);
  return () async {
    await child.stdin.close();
    expect(await child.exitCode, 0);
  };
}

void main() {
  late Directory dir;
  Uint8List bytes(int value) => Uint8List.fromList([value]);
  setUp(() async {
    dir = await (await Directory('build').create(recursive: true))
        .createTemp('store-lock-');
  });
  tearDown(() async {
    await dir.delete(recursive: true);
  });
  test(
    'valid JSON pin corruption fails closed before garbage collection',
    () async {
      final a = await FileKeyValueStore.open(dir);
      await a.commit({'v': bytes(1)});
      final pin =
          (await Directory('${dir.path}/snapshot-pins').list().toList()).single
              as File;
      final original = await pin.readAsString();
      final envelope = jsonDecode(original) as Map<String, dynamic>;
      final corruptions = <Map<String, dynamic>>[
        {...envelope, 'sha256': '0' * 64},
        {...envelope, 'payload': '[]'},
        {
          ...envelope,
          'payload': jsonEncode(['a' * 64]),
        },
        {...envelope, 'version': 2},
      ];
      final orphan = File('${dir.path}/blobs/orphan');
      await orphan.writeAsString('must not delete before all pins validate');
      for (final damaged in corruptions) {
        await pin.writeAsString(jsonEncode(damaged));
        await expectLater(a.compact(), throwsFormatException);
        expect(await orphan.exists(), isTrue);
        expect(await a.read('v'), bytes(1));
      }
      await pin.writeAsString(original);
      expect(await a.compact(), 1);
    },
  );

  test('successful commits shrink own pin rather than retaining every historical page', () async {
    final a = await FileKeyValueStore.open(dir);
    for (var i = 0; i < 6; i++) {
      await a.commit({'v': bytes(i)});
    }
    expect(await a.compact(), 4);
    expect(await Directory('${dir.path}/blobs').list().length, 2);
    expect(await a.read('v'), bytes(5));
  });

  test('snapshot pins survive GC across generations and close releases only own pin', () async {
    final a = await FileKeyValueStore.open(dir);
    await a.commit({'asset/old': bytes(1)});
    final b = await FileKeyValueStore.open(dir);
    await a.commit({'other': bytes(2)}, deletes: {'asset/old'});
    await a.commit({'other': bytes(3)});
    await a.close();
    final current = await FileKeyValueStore.open(dir);
    await current.compact();
    expect(await b.read('asset/old'), bytes(1));
    expect(await current.read('asset/old'), isNull);
    await b.close();
    expect(await current.compact(), greaterThanOrEqualTo(1));
    await expectLater(b.read('asset/old'), throwsStateError);
  });
  test(
    'queued close follows pending write and rejects subsequent writes',
    () async {
      final a = await FileKeyValueStore.open(dir);
      final save = a.commit({'v': bytes(1)});
      final close = a.close();
      await save;
      await close;
      await expectLater(a.commit({'v': bytes(2)}), throwsStateError);
      expect(await (await FileKeyValueStore.open(dir)).read('v'), bytes(1));
    },
  );
  test(
    'damaged snapshot pin blocks GC rather than deleting protected blobs',
    () async {
      final a = await FileKeyValueStore.open(dir);
      await a.commit({'v': bytes(1)});
      await File('${dir.path}/snapshot-pins/broken.json')
          .writeAsString('{broken');
      await expectLater(a.compact(), throwsFormatException);
      expect(await a.read('v'), bytes(1));
    },
  );

  test(
    'native conflict messages match operation and preserve web default',
    () async {
      final a = await FileKeyValueStore.open(dir);
      final b = await FileKeyValueStore.open(dir);
      await a.commit({'v': bytes(1)});
      Future<String> message(Future<Object?> operation) async {
        try {
          await operation;
          fail('Expected conflict');
        } on StoreConflictException catch (e) {
          return e.toString();
        }
      }

      final write = await message(b.commit({'v': bytes(2)}));
      final clean = await message(b.compact());
      expect(write, contains('写入未保存'));
      expect(clean, contains('清理未执行'));
      for (final value in [write, clean]) {
        expect(value, contains('重新打开笔记库'));
        expect(value, isNot(contains('刷新页面')));
      }
      expect(const StoreConflictException().toString(), contains('刷新页面'));
    },
  );
  test('failed lock open releases queue for a later operation', () async {
    final a = await FileKeyValueStore.open(dir);
    final lock = File('${dir.path}/writer.lock');
    await lock.delete();
    await Directory(lock.path).create();
    await expectLater(
      FileKeyValueStore.open(dir),
      throwsA(isA<FileSystemException>()),
    );
    await expectLater(
      a.commit({'v': bytes(1)}),
      throwsA(isA<FileSystemException>()),
    );
    await Directory(lock.path).delete();
    await a.commit({'v': bytes(2)}).timeout(const Duration(seconds: 5));
    expect(await a.read('v'), bytes(2));
  });

  final supportsLockHolder =
      Platform.isWindows || Platform.isLinux || Platform.isMacOS;
  test('cold open under sustained writer contention fails without changing the library and can retry', () async {
    final seeded = await FileKeyValueStore.open(dir);
    await seeded.commit({'v': bytes(1)});
    await seeded.close();
    final index = File('${dir.path}/index.json');
    final committed = await index.readAsBytes();
    final pins = Directory('${dir.path}/snapshot-pins');
    final release = await _holdWriterLock(dir);
    try {
      await expectLater(
        FileKeyValueStore.open(dir).timeout(const Duration(seconds: 8)),
        throwsA(
          isA<FileStoreBusyException>().having(
            (error) => error.toString(),
            'retry guidance',
            contains('重试'),
          ),
        ),
      );
      expect(await index.readAsBytes(), committed);
      expect(await pins.list().toList(), isEmpty);
    } finally {
      await release();
    }
    final reopened = await FileKeyValueStore.open(dir);
    try {
      expect(await reopened.read('v'), bytes(1));
    } finally {
      await reopened.close();
    }
  }, skip: !supportsLockHolder);

  test('cold open also times out behind a queued local writer', () async {
    final store = await FileKeyValueStore.open(dir);
    await store.commit({'before': bytes(1)});
    final release = await _holdWriterLock(dir);
    Future<void>? saving;
    Future<FileKeyValueStore>? opening;
    try {
      var saved = false;
      saving = store.commit({'queued': bytes(2)}).whenComplete(() => saved = true);
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(saved, isFalse);
      opening = FileKeyValueStore.open(dir);
      await expectLater(
        opening.timeout(const Duration(seconds: 8)),
        throwsA(isA<FileStoreBusyException>()),
      );
      expect(saved, isFalse);
    } finally {
      await release();
      try {
        await saving;
        try {
          await (await opening)?.close();
        } on FileStoreBusyException {
          // The expired open did not publish a snapshot pin.
        }
      } finally {
        await store.close();
      }
    }
    final reopened = await FileKeyValueStore.open(dir);
    try {
      expect(await reopened.read('before'), bytes(1));
      expect(await reopened.read('queued'), bytes(2));
    } finally {
      await reopened.close();
    }
  }, skip: !supportsLockHolder);

  test('pinned catalog startup does not reacquire the writer lock', () async {
    final writer = await LibraryRepository.open(
      store: await PageBlockStore.open(await FileKeyValueStore.open(dir)),
    );
    await writer.createNotebook('已提交的笔记');
    final backing = await FileKeyValueStore.open(dir);
    await writer.createNotebook('后续提交的笔记');
    await writer.close();

    // Another writer took the lock after this reader's snapshot was pinned.
    final release = await _holdWriterLock(dir);
    final startup = PageBlockStore.open(backing).then(
      (store) => LibraryRepository.openCatalog(store: store),
    );
    try {
      final opened = await startup.timeout(const Duration(seconds: 3));
      expect(opened.catalogEntries.map((entry) => entry.title), ['已提交的笔记']);
      expect(opened.hasRecoveryBackup, isFalse);
    } finally {
      await release();
      await (await startup).close();
    }
  }, skip: !supportsLockHolder);

  test('closing a snapshot waits for its reads before allowing collection', () async {
    final writer = await FileKeyValueStore.open(dir);
    final oldBytes = Uint8List(1024 * 1024)..[0] = 1;
    await writer.commit({'v': oldBytes});
    final reader = await FileKeyValueStore.open(dir);
    await writer.commit({'v': bytes(2)});
    await writer.commit({'v': bytes(3)});

    var readFinished = false;
    final reading = reader.readMany(['v']).whenComplete(() {
      readFinished = true;
    });
    final closing = reader.close().then((_) => expect(readFinished, isTrue));
    final compacting = writer.compact();

    final read = (await reading)['v'];
    expect(read?.length, oldBytes.length);
    expect(read?.first, oldBytes.first);
    await closing;
    expect(await compacting, greaterThanOrEqualTo(1));
    await expectLater(reader.read('v'), throwsStateError);
    await writer.close();
  });

  test('reads submitted around a local commit observe their own generation', () async {
    final store = await FileKeyValueStore.open(dir);
    await store.commit({'old': bytes(1)});
    final before = store.readMany(['old', 'new']);
    final saving = store.commit({'new': bytes(2)}, deletes: {'old'});
    final after = store.readMany(['old', 'new']);
    expect(await before, {'old': bytes(1), 'new': null});
    await saving;
    expect(await after, {'old': null, 'new': bytes(2)});
    await store.close();
  });

  test(
    'cold open waits for a short writer operation without requiring retry',
    () async {
      final seeded = await FileKeyValueStore.open(dir);
      await seeded.commit({'v': bytes(7)});
      await seeded.close();
      final release = await _holdWriterLock(dir);
      var completed = false;
      final opening = FileKeyValueStore.open(dir).whenComplete(() {
        completed = true;
      });
      try {
        await Future<void>.delayed(const Duration(milliseconds: 220));
        expect(completed, isFalse);
      } finally {
        await release();
      }
      final reopened = await opening;
      try {
        expect(await reopened.read('v'), bytes(7));
      } finally {
        await reopened.close();
      }
    },
    skip: !supportsLockHolder,
  );

  test(
    'another process lock blocks publication and process death releases it',
    () async {
      final a = await FileKeyValueStore.open(dir);
      final child = await _startPosixLockHolder('${dir.path}/writer.lock');
      try {
        var completed = false;
        final pending = a.commit({'v': bytes(7)}).then((_) {
          completed = true;
        });
        await Future<void>.delayed(const Duration(milliseconds: 150));
        expect(completed, isFalse);
        child.kill(ProcessSignal.sigkill);
        await child.exitCode;
        await pending.timeout(const Duration(seconds: 5));
        expect(await a.read('v'), bytes(7));
      } finally {
        child.kill();
        await child.exitCode;
      }
    },
    skip: !Platform.isLinux && !Platform.isMacOS,
  );

  test(
    'same-process instances serialize and stale commit cannot overwrite',
    () async {
      final a = await FileKeyValueStore.open(dir);
      final b = await FileKeyValueStore.open(dir);
      final outcomes = await Future.wait(
        [a, b].indexed.map((e) async {
          try {
            await e.$2.commit({'v': bytes(e.$1)});
            return true;
          } on StoreConflictException {
            return false;
          }
        }),
      );
      expect(outcomes.where((v) => v).length, 1);
      final fresh = await FileKeyValueStore.open(dir);
      expect(await fresh.read('v'), bytes(outcomes.first ? 0 : 1));
    },
  );
  test('stale snapshot reads remain pinned while stale GC rejects', () async {
    final a = await FileKeyValueStore.open(dir);
    await a.commit({'v': bytes(1)});
    final b = await FileKeyValueStore.open(dir);
    await a.commit({'v': bytes(2)});
    await a.commit({'v': bytes(3)});
    expect(await b.read('v'), bytes(1));
    expect(await b.keys(), ['v']);
    await expectLater(b.compact(), throwsA(isA<StoreConflictException>()));
    expect(await a.read('v'), bytes(3));
  });
  test('commit captures caller bytes and delete set before yielding', () async {
    final a = await FileKeyValueStore.open(dir);
    final data = bytes(1);
    final deletes = <String>{};
    final future = a.commit({'v': data}, deletes: deletes);
    data[0] = 9;
    deletes.add('v');
    await future;
    expect(await a.read('v'), bytes(1));
  });
  test('equal-content newer generation still conflicts (ABA)', () async {
    final a = await FileKeyValueStore.open(dir);
    await a.commit({'v': bytes(1)});
    final b = await FileKeyValueStore.open(dir);
    await a.commit({'v': bytes(1)});
    await expectLater(
      b.commit({'v': bytes(2)}),
      throwsA(isA<StoreConflictException>()),
    );
  });
  test(
    'failed publication can retry and GC refuses corrupted previous index',
    () async {
      final a = await FileKeyValueStore.open(dir);
      await a.commit({'v': bytes(1)});
      final obstruction = await Directory('${dir.path}/index.json.pending')
          .create();
      await expectLater(
        a.commit({'v': bytes(2)}),
        throwsA(isA<FileSystemException>()),
      );
      await obstruction.delete();
      await a.commit({'v': bytes(3)});
      await File('${dir.path}/index.previous.json').writeAsString('{broken');
      await expectLater(a.compact(), throwsFormatException);
      expect(await a.read('v'), bytes(3));
    },
  );
}
