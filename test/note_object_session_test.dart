import 'dart:ffi' show DynamicLibrary;
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/page_block_store.dart';
import 'package:lightweight_notes/platform/native_sync_sdk.dart';
import 'package:lightweight_notes/platform/note_object_session.dart';

class _ObservedStore extends MemoryKeyValueStore {
  int largeBodyBytesRead = 0;
  bool interruptAfterReceiptCommit = false;
  bool _interruptReceiptRead = false;
  int interruptedReceiptReads = 0;

  @override
  Future<Uint8List?> read(String key) async {
    if (_interruptReceiptRead && key.startsWith('exchange/v1/receipt/')) {
      _interruptReceiptRead = false;
      interruptedReceiptReads++;
      throw StateError('Simulated disconnect after durable business commit');
    }
    final bytes = await super.read(key);
    if (bytes != null && bytes.length >= 1024 * 1024) {
      largeBodyBytesRead += bytes.length;
    }
    return bytes;
  }

  @override
  Future<void> commit(
    Map<String, Uint8List> writes, {
    Set<String> deletes = const {},
  }) async {
    await super.commit(writes, deletes: deletes);
    if (interruptAfterReceiptCommit &&
        writes.keys.any((key) => key.startsWith('exchange/v1/receipt/'))) {
      interruptAfterReceiptCommit = false;
      _interruptReceiptRead = true;
    }
  }
}

Future<LibraryRepository> _open(MemoryKeyValueStore raw) async =>
    LibraryRepository.openCatalog(store: await PageBlockStore.open(raw));

class _Pair {
  _Pair(this.directory, this.library, this.a, this.b, this.rawA, this.rawB);
  final Directory directory;
  final DynamicLibrary library;
  final LibraryRepository a;
  LibraryRepository b;
  final _ObservedStore rawA, rawB;
  late NoteObjectSession left, right;

  static Future<_Pair> open() async {
    final parent = Directory('build/note-object-session-tests');
    await parent.create(recursive: true);
    final directory = await parent.createTemp('pair-');
    final rawA = _ObservedStore(), rawB = _ObservedStore();
    final library = loadNoteSyncSdk(
      packagedLibraryPath: File(
        'third_party/globalsend_sdk/windows/globalsend_sdk.dll',
      ).absolute.path,
    ).objectLibrary;
    final pair = _Pair(
      directory,
      library,
      await _open(rawA),
      await _open(rawB),
      rawA,
      rawB,
    );
    pair.left = await pair.bind(pair.a, 'a', 'b');
    pair.right = await pair.bind(pair.b, 'b', 'a');
    return pair;
  }

  Future<NoteObjectSession> bind(
    LibraryRepository repository,
    String local,
    String peer,
  ) async => NoteObjectSession(
    library: library,
    repository: repository,
    directory: Directory('${directory.path}/$local'),
    instanceId: 'note',
    groupId: 'test-group',
    applicationId: 'test.note',
    spaceId: 'library',
    localDeviceId: 'device-$local',
    localInstallationId: 'install-$local',
    localReplicaId: 'sdk-replica-$local',
    peerDeviceId: 'device-$peer',
    peerInstallationId: 'install-$peer',
    peerReplicaId: 'sdk-replica-$peer',
    libraryId: await repository.exchangeReplicaId(),
  );

  Future<void> close() async {
    await left.session.close();
    await right.session.close();
    await a.close();
    await b.close();
    await directory.delete(recursive: true);
  }
}

/// One SDK-owned exchange must converge in both directions.
Future<void> _exchange(_Pair pair) =>
    pair.left.session.exchangeWith(pair.right.session);

Future<void> _label(LibraryRepository repo, String id, String label) async {
  final note = await repo.loadNotebook(id);
  await repo.saveNotebook(
    note.copyWith(
      pages: [
        note.pages.first.copyWith(label: label),
        ...note.pages.skip(1),
      ],
    ),
  );
}

Future<void> _reconnect(_Pair pair) async {
  await pair.left.session.close();
  await pair.right.session.close();
  pair.left = await pair.bind(pair.a, 'a', 'b');
  pair.right = await pair.bind(pair.b, 'b', 'a');
  await _exchange(pair);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('native object exchange', () {
    test(
      'a peer can continue a stroke page after a local-only catalog write',
      () async {
        final pair = await _Pair.open();
        addTearDown(pair.close);
        final note = await pair.a.createNotebook('接着写');
        final left = EditorController(note);
        addTearDown(left.dispose);
        final first = left.addInk(const [
          InkPoint(10, 10),
          InkPoint(15, 35, pressure: .8, time: 20),
        ], const BrushPreset());
        await pair.a.saveNotebook(left.notebook);
        await _exchange(pair);
        await pair.b.markOpened(note.id);
        final right = EditorController(await pair.b.loadNotebook(note.id));
        addTearDown(right.dispose);
        expect(right.page.objects.single.toJson(), first.toJson());
        final second = right.addInk(const [
          InkPoint(20, 40),
          InkPoint(40, 20, tilt: .3, time: 12),
        ], const BrushPreset());
        await pair.b.saveNotebook(right.notebook);
        await pair.a.saveSettings({'twoFingerUndo': false});
        await _exchange(pair);
        final received = await pair.a.loadNotebook(note.id);
        expect(received.pages.first.objects.map((o) => o.toJson()), [
          first.toJson(),
          second.toJson(),
        ]);
        expect(pair.a.settings['twoFingerUndo'], false);
        expect(pair.left.conflicts, isEmpty);
        expect(pair.right.conflicts, isEmpty);
      },
    );

    test(
      'real SDK exchange publishes native notes and referenced media only',
      () async {
        final pair = await _Pair.open();
        addTearDown(pair.close);
        final folder = await pair.a.createFolder('课程');
        final asset = await pair.a.putAsset(
          Uint8List.fromList([1, 2, 3, 4]),
          filename: 'source.png',
        );
        final orphan = await pair.a.putAsset(
          Uint8List.fromList([99]),
          filename: 'local-only.bin',
        );
        final note = await pair.a.createNotebook(
          '课堂笔记',
          folderId: folder.id,
          background: PageBackground(
            kind: BackgroundKind.image,
            assetId: asset.id,
          ),
        );
        await pair.a.saveNotebook(
          note.copyWith(
            pages: [
              ...note.pages,
              NotePage(id: 'removable'),
            ],
          ),
        );
        await pair.a.saveNotebookTextDrafts(note.id, {'text': '未保存草稿'});
        await pair.b.saveSettings({'twoFingerUndo': false});
        await _exchange(pair);
        // Retrying an already acknowledged exchange must not reapply business data.
        final committed = pair.rawB.commitCount;
        await _exchange(pair);
        expect(pair.rawB.commitCount, committed);
        final received = await pair.b.loadNotebook(note.id);
        expect(received.title, note.title);
        expect(received.folderId, folder.id);
        expect(pair.b.folder(folder.id)!.name, '课程');
        expect(await pair.b.readAsset(asset.id), [1, 2, 3, 4]);
        expect(pair.b.asset(orphan.id), isNull);
        expect(await pair.b.readNotebookTextDrafts(note.id), isNull);
        expect(pair.b.settings['twoFingerUndo'], false);
        expect(pair.left.conflicts, isEmpty);
        expect(pair.right.conflicts, isEmpty);

        await _label(pair.a, note.id, '仅改一页');
        await _exchange(pair);
        expect((await pair.b.loadNotebook(note.id)).pages.first.label, '仅改一页');

        // Reopen both the business store and peer session metadata, retaining IDs.
        await pair.right.session.close();
        final replica = await pair.b.exchangeReplicaId();
        await pair.b.close();
        pair.b = await _open(pair.rawB);
        expect(await pair.b.exchangeReplicaId(), replica);
        pair.right = await pair.bind(pair.b, 'b', 'a');
        await _exchange(pair);
        expect((await pair.b.loadNotebook(note.id)).pages.first.label, '仅改一页');
        expect(
          pair.b.catalogEntries.where((e) => e.id == note.id),
          hasLength(1),
        );
        await _label(pair.b, note.id, '重开后反向续写');
        await _exchange(pair);
        expect(
          (await pair.a.loadNotebook(note.id)).pages.first.label,
          '重开后反向续写',
        );
        final beforeRemoval = await pair.b.loadNotebook(note.id);
        await pair.b.saveNotebook(
          beforeRemoval.copyWith(pages: [beforeRemoval.pages.first]),
        );
        await _exchange(pair);
        expect((await pair.a.loadNotebook(note.id)).pages, hasLength(1));
        expect(
          (await pair.a.exchangeInventory()).versions,
          isNot(contains('page/${note.id}/removable')),
        );
      },
    );

    test(
      'simultaneous page edits preserve both originals and report keys',
      () async {
        final pair = await _Pair.open();
        addTearDown(pair.close);
        final note = await pair.a.createNotebook('并发编辑');
        await _exchange(pair);
        await _label(pair.a, note.id, '左端原稿');
        await _label(pair.b, note.id, '右端原稿');
        await _exchange(pair);
        final key = 'page/${note.id}/${note.pages.first.id}';
        expect({
          ...pair.left.conflicts,
          ...pair.right.conflicts,
        }, contains(key));
        await _reconnect(pair);
        expect({
          ...pair.left.conflicts,
          ...pair.right.conflicts,
        }, contains(key));
        final writesA = pair.rawA.commitCount, writesB = pair.rawB.commitCount;
        await _exchange(pair);
        expect(pair.rawA.commitCount, writesA);
        expect(pair.rawB.commitCount, writesB);
        expect({
          ...pair.left.conflicts,
          ...pair.right.conflicts,
        }, contains(key));
        expect((await pair.a.loadNotebook(note.id)).pages.first.label, '左端原稿');
        expect((await pair.b.loadNotebook(note.id)).pages.first.label, '右端原稿');
      },
    );

    test(
      'lost application receipt does not overwrite a newer edit on restart',
      () async {
        final pair = await _Pair.open();
        addTearDown(pair.close);
        final note = await pair.a.createNotebook('回执丢失');
        await _exchange(pair);
        await _label(pair.a, note.id, '已落盘');
        // Interrupt the public business-store receipt read only after the same
        // atomic commit has durably written both the page and transaction ID.
        pair.rawB.interruptAfterReceiptCommit = true;
        await expectLater(_exchange(pair), throwsA(isA<StateError>()));
        expect(pair.rawB.interruptedReceiptReads, 1);
        expect((await pair.b.loadNotebook(note.id)).pages.first.label, '已落盘');
        expect((await pair.a.loadNotebook(note.id)).pages.first.label, '已落盘');
        await pair.left.session.close();
        // Only the original sender reopens. The recipient stays alive and
        // initiates the next exchange with the newer page already committed.
        await _label(pair.b, note.id, '断线期间续写');
        final writes = pair.rawB.commitCount;
        pair.left = await pair.bind(pair.a, 'a', 'b');
        await pair.right.session.exchangeWith(pair.left.session);
        expect(
          (await pair.b.loadNotebook(note.id)).pages.first.label,
          '断线期间续写',
        );
        // The first reopened exchange must recover the original receipt and
        // transfer B's newer edit back to A, without a second connection.
        expect(
          (await pair.a.loadNotebook(note.id)).pages.first.label,
          '断线期间续写',
        );
        expect(pair.left.conflicts, isEmpty);
        expect(pair.right.conflicts, isEmpty);
        expect(pair.rawB.commitCount, writes);
        await _reconnect(pair);
        expect(
          (await pair.b.loadNotebook(note.id)).pages.first.label,
          '断线期间续写',
        );
        expect(
          (await pair.a.loadNotebook(note.id)).pages.first.label,
          '断线期间续写',
        );
        expect(pair.left.conflicts, isEmpty);
        expect(pair.right.conflicts, isEmpty);
        expect(pair.rawB.commitCount, writes);
        expect(pair.b.catalogEntries, hasLength(1));
      },
    );

    test('successive edits retain metadata, not a journal of media', () async {
      final pair = await _Pair.open();
      addTearDown(pair.close);
      Future<int> metadataBytes() async {
        var total = 0;
        await for (final file in pair.directory.list(recursive: true)) {
          if (file is File) total += await file.length();
        }
        return total;
      }

      // Measure the object footprint separately from each empty SQLite schema.
      await _exchange(pair);
      final empty = await metadataBytes();
      final asset = await pair.a.putAsset(
        Uint8List(1024 * 1024),
        filename: 'page.png',
      );
      final note = await pair.a.createNotebook(
        '连续保存',
        background: PageBackground(
          kind: BackgroundKind.image,
          assetId: asset.id,
        ),
      );
      pair.rawA.largeBodyBytesRead = 0;
      await _exchange(pair);
      final initialBodyBytes = pair.rawA.largeBodyBytesRead;
      expect(initialBodyBytes, greaterThanOrEqualTo(asset.size));
      final before = await metadataBytes();
      for (var i = 1; i <= 20; i++) {
        await _label(pair.a, note.id, '修改 $i');
        pair.rawA.largeBodyBytesRead = 0;
        pair.rawB.largeBodyBytesRead = 0;
        await _exchange(pair);
        expect(
          pair.rawA.largeBodyBytesRead,
          0,
          reason: 'unchanged source media',
        );
        expect(
          pair.rawB.largeBodyBytesRead,
          0,
          reason: 'unchanged receiver media',
        );
      }
      final after = await metadataBytes();
      debugPrint(
        'SDK pair metadata bytes: empty=$empty initial=$before after20=$after',
      );
      expect(after - empty, lessThan(16384));
      expect(after, lessThanOrEqualTo(before + 512));
      expect((await pair.b.readAsset(asset.id))!.length, asset.size);
      expect((await pair.b.loadNotebook(note.id)).pages.first.label, '修改 20');
    });

    test(
      'one reachable opener retrieves edits made while disconnected',
      () async {
        final pair = await _Pair.open();
        addTearDown(pair.close);
        final note = await pair.a.createNotebook('单向可拨号');
        await _exchange(pair);
        await pair.left.session.close();
        await pair.right.session.close();
        await _label(pair.b, note.id, '被动端离线续写');
        pair.left = await pair.bind(pair.a, 'a', 'b');
        pair.right = await pair.bind(pair.b, 'b', 'a');

        // Only A opens a connection. B must return its saved changes during the
        // same bidirectional round, without a second dial from B.
        await _exchange(pair);
        expect(
          (await pair.a.loadNotebook(note.id)).pages.first.label,
          '被动端离线续写',
        );
        expect(pair.left.conflicts, isEmpty);
        expect(pair.right.conflicts, isEmpty);
        final commitsA = pair.rawA.commitCount,
            commitsB = pair.rawB.commitCount;
        await _exchange(pair);
        expect(pair.rawA.commitCount, commitsA);
        expect(pair.rawB.commitCount, commitsB);
      },
    );

    test(
      'failed peer publication does not consume another peer baseline',
      () async {
        final pair = await _Pair.open();
        addTearDown(pair.close);
        final c = await _open(_ObservedStore());
        final leftC = await pair.bind(pair.a, 'a', 'c');
        final rightC = await pair.bind(c, 'c', 'a');
        addTearDown(() async {
          await leftC.session.close();
          await rightC.session.close();
          await c.close();
        });
        final note = await pair.a.createNotebook('逐对端恢复');
        pair.rawB.failNextCommit = true;
        await expectLater(_exchange(pair), throwsStateError);
        expect(pair.b.catalogEntries, isEmpty);

        await leftC.session.exchangeWith(rightC.session);
        expect((await c.loadNotebook(note.id)).title, '逐对端恢复');
        expect(leftC.conflicts, isEmpty);
        expect(rightC.conflicts, isEmpty);
        await _reconnect(pair);
        expect((await pair.b.loadNotebook(note.id)).title, '逐对端恢复');
        expect(pair.left.conflicts, isEmpty);
        expect(pair.right.conflicts, isEmpty);
        expect(pair.b.catalogEntries, hasLength(1));
      },
    );

    test(
      'local trash purge does not publish orphaned page deletions',
      () async {
        final pair = await _Pair.open();
        addTearDown(pair.close);
        final note = await pair.a.createNotebook('待清空');
        await _exchange(pair);
        await pair.a.trashNotebooks([note.id]);
        await _exchange(pair);
        await pair.a.emptyTrash();
        expect((await pair.a.exchangeInventory()).removed, isEmpty);
        final other = await pair.a.createNotebook('继续编辑');
        await _exchange(pair);
        expect((await pair.b.loadNotebook(other.id)).title, '继续编辑');
        expect((await pair.b.loadNotebook(note.id)).pages, hasLength(1));
      },
    );

    test('replacement library invalidates old session callbacks', () async {
      final pair = await _Pair.open();
      addTearDown(pair.close);
      await pair.a.createNotebook('旧资料库');
      final replacement = await _open(MemoryKeyValueStore());
      try {
        await replacement.createNotebook('替换后的资料库');
        final archive = await replacement.exportBackup();
        await pair.a.restoreBackup(archive, replace: true);
      } finally {
        await replacement.close();
      }
      await expectLater(
        _exchange(pair),
        throwsA(isA<StoreConflictException>()),
      );
      expect(pair.a.catalogEntries.single.title, '替换后的资料库');
    });
  }, skip: !Platform.isWindows);
}
