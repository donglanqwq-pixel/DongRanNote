import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/note_sync_commit.dart';
import 'package:lightweight_notes/data/note_sync_message.dart';
import 'package:lightweight_notes/data/note_sync_projection.dart';
import 'package:lightweight_notes/data/page_block_store.dart';
import 'package:lightweight_notes/platform/native_sync_sdk.dart';
import 'package:lightweight_notes/platform/note_sync_business.dart';
import 'package:lightweight_notes/platform/note_sync_business_port.dart';
import 'package:lightweight_notes/platform/note_sync_content_holds.dart';
import 'package:lightweight_notes/platform/note_sync_outbox.dart';
import 'package:lightweight_notes/platform/note_sync_outbound_index.dart';
import 'package:lightweight_notes/platform/note_sync_windows_receiver.dart';
import 'package:lightweight_notes/platform/storage_io.dart';

class CountedStore implements KeyValueStore {
  CountedStore(this.inner);
  final KeyValueStore inner;
  int commits = 0;
  int revisionBodyReads = 0;
  Set<String> lastWrites = {};
  @override
  Future<Uint8List?> read(String key) {
    if (key.startsWith('sync/revisions-v1/') && key.endsWith('/body')) {
      revisionBodyReads++;
    }
    return inner.read(key);
  }
  @override
  Future<List<String>> keys() => inner.keys();
  @override
  Future<void> close() => inner.close();
  @override
  Future<void> commit(
    Map<String, Uint8List> writes, {
    Set<String> deletes = const {},
  }) async {
    await inner.commit(writes, deletes: deletes);
    commits++;
    lastWrites = writes.keys.toSet();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late GlobalSendNative sdk;
  setUp(() async {
    root = await (await Directory(
      'build/tool-temp',
    ).absolute.create(recursive: true)).createTemp('note-holds-');
    await Directory('${root.path}/attachments').create();
    sdk = loadNoteSyncSdk(
      packagedLibraryPath: File(
        'third_party/globalsend_sdk/windows/globalsend_sdk.dll',
      ).absolute.path,
    );
    expect(sdk.supportsContentHolds, isTrue);
  });
  tearDown(() async {
    expect(root.parent.path, Directory('build/tool-temp').absolute.path);
    await root.delete(recursive: true);
  });
  NativeBatchOptions options() => NativeBatchOptions(
    databasePath: '${root.path}/provider.sqlite',
    privateAttachmentRoot: '${root.path}/attachments',
    applicationId: 'note-app',
    spaceId: 'space',
    replicaId: 'receiver',
    maxRecordBytes: 8 * 1024 * 1024,
    maxAttachmentBytes: 16 * 1024 * 1024,
  );

  test('status reuses one journal scan and observes partial and final cancellation', () {
    final store = sdk.openBatchStore(options());
    final index = NoteSyncOutboundIndex(store);
    try {
      expect(index.pending, isEmpty);
      store.submit(
        batchId: 'both',
        payload: Uint8List(1024 * 1024),
        targets: ['A', 'B'],
      );
      final first = index.all;
      expect(first.single.targets.every((t) => !t.cancelled), isTrue);
      expect(index.all, same(first));
      expect(index.pending, same(index.pending));
      store.cancel('both', targets: ['A']);
      final partial = index.pending.single;
      expect(partial.targets.singleWhere((t) => t.deviceId == 'A').cancelled, isTrue);
      expect(partial.targets.singleWhere((t) => t.deviceId == 'B').cancelled, isFalse);
      store.cancel('both', targets: ['B']);
      expect(index.pending, isEmpty);
      expect(index.all.single.targets.every((t) => t.cancelled), isTrue);
      final done = index.all.single;
      store.submit(batchId: 'next', payload: Uint8List(32), targets: ['B']);
      expect(index.pending.single.batchId, 'next');
      expect(index.all.first, same(done));
      store.cancel('next', targets: ['B']);
      expect(index.pending, isEmpty);
      expect(index.all.map((row) => row.batchId), ['both', 'next']);
    } finally {
      store.close();
    }
  });

  test('dispatch cleanup revisits partial tasks and sees new terminal rows', () {
    final store = sdk.openBatchStore(options());
    final index = NoteSyncOutboundIndex(store);
    final holds = NoteSyncContentHolds(store);
    void finish() => holds.outbound(const [], index: index, releaseOnly: true);
    void queue(String id) {
      holds.ensure(NoteSyncContentHolds.taskOwner(id), ['revision-$id']);
      store.submit(batchId: id, payload: Uint8List(4), targets: ['A', 'B']);
    }

    List<String> refs(String id) =>
        store.contentHold(NoteSyncContentHolds.taskOwner(id)).contentIds;
    try {
      queue('early');
      holds.outbound(['fallback'], index: index);
      store.cancel('early', targets: ['A']);
      queue('late');
      store.cancel('late', targets: ['A', 'B']);
      // Status may have refreshed the journal before the dispatch callback.
      expect(index.pending.single.batchId, 'early');
      finish();
      expect(refs('early'), ['revision-early']);
      expect(refs('late'), isEmpty);
      store.cancel('early', targets: ['B']);
      expect(index.pending, isEmpty);
      finish();
      expect(refs('early'), isEmpty);
      final sequence = store.metadataSequence;
      finish();
      expect(store.metadataSequence, sequence);
      // A later full reconciliation must still examine the old owners.
      holds.ensure(NoteSyncContentHolds.taskOwner('early'), ['extra']);
      holds.outbound(['fallback'], index: index);
      expect(refs('early'), isEmpty);
    } finally {
      store.close();
    }
  });

  test('a failed hold visit retries the same row before advancing', () {
    final store = sdk.openBatchStore(options());
    final index = NoteSyncOutboundIndex(store);
    try {
      for (final id in ['one', 'two', 'three']) {
        store.submit(batchId: id, payload: Uint8List(4), targets: ['A']);
        store.cancel(id, targets: ['A']);
      }
      final visited = <String>[];
      void review() => index.reviewTaskHolds((task) {
        visited.add(task.batchId);
        if (visited.length == 2) throw StateError('read interrupted');
        return true;
      }, releaseOnly: true);
      expect(review, throwsStateError);
      review();
      review();
      expect(visited, ['one', 'two', 'two', 'three']);
    } finally {
      store.close();
    }
  });

  test('independent owners reopen, late snapshots retain newer heads, partial cancellation retains task', () async {
    var store = sdk.openBatchStore(options());
    var holds = NoteSyncContentHolds(store);
    final head = NoteSyncContentHolds.headOwner('epoch', 'notebook/n');
    final task = NoteSyncContentHolds.taskOwner('legacy');
    try {
      store.replaceContentHold(
        operationId: 'exact-old',
        ownerId: 'old-replay',
        contentIds: ['standalone-body'],
        expectedRevision: 0,
      );
      final oldRevision = store.contentHold('old-replay').revision;
      store.replaceContentHold(
        operationId: 'exact-release',
        ownerId: 'old-replay',
        contentIds: [],
        expectedRevision: oldRevision,
      );
      store.replaceContentHold(
        operationId: 'exact-old',
        ownerId: 'old-replay',
        contentIds: ['standalone-body'],
        expectedRevision: 0,
      );
      expect(store.contentHold('old-replay').contentIds, isEmpty);
      holds.ensure('old-replay', ['standalone-body']);
      expect(store.contentHold('old-replay').contentIds, ['standalone-body']);
      holds.heads({
        'epoch': {'notebook/n': 'old'},
      });
      holds.heads({
        'epoch': {'notebook/n': 'new'},
      });
      holds.heads({
        'epoch': {'notebook/n': 'old'},
      });
      expect(store.contentHold(head).contentIds, ['new', 'old']);
      final stable = store.metadataSequence;
      holds.heads({
        'epoch': {'notebook/n': 'new'},
      });
      expect(store.metadataSequence, stable);
      store.submit(
        batchId: 'legacy',
        payload: Uint8List.fromList([1]),
        targets: ['A', 'B'],
      );
      holds.outbound(['old', 'new', 'other-history']);
      expect(store.contentHold(task).contentIds, [
        'new',
        'old',
        'other-history',
      ]);
      store.cancel('legacy', targets: ['A']);
      holds.outbound(const []);
      expect(store.contentHold(task).contentIds, hasLength(3));
      holds.conflict(
        'catalog',
        NativeConflictMetadata(
          conflictId: 'conflict',
          objectId: 'notebook/n',
          type: 'structured',
          localRevision: 'old',
          remoteRevision: 'remote',
          baseRevision: 'base',
          sourceDevice: 'source',
          timestampMillis: 1,
        ),
      );
      final at = store.metadataSequence;
      final page = store.contentHoldsPage(expectedSequence: at);
      expect(
        page.entries.singleWhere((e) => e.contentId == 'old').ownerCount,
        3,
      );
      store.close();
      store = sdk.openBatchStore(options());
      holds = NoteSyncContentHolds(store);
      expect(store.contentHold(task).contentIds, hasLength(3));
      store.cancel('legacy', targets: ['B']);
      holds.outbound(const []);
      expect(store.contentHold(task).contentIds, isEmpty);
      expect(store.contentHold(task).revision, greaterThan(0));
      expect(store.contentHold(head).contentIds, ['new', 'old']);
      expect(
        store
            .contentHold(
              NoteSyncContentHolds.conflictOwner('catalog', 'conflict'),
            )
            .contentIds,
        ['base', 'old', 'remote'],
      );
      expect(
        () => store.contentHoldsPage(expectedSequence: at),
        throwsA(isA<GlobalSendNativeException>()),
      );
      final after = store.metadataSequence;
      holds.outbound(const []);
      expect(store.metadataSequence, after);
    } finally {
      store.close();
    }
  }, skip: !Platform.isWindows);

  test('one real business commit survives reopen before SDK protection and reconciles without rewriting', () async {
    Future<CountedStore> openFiles() async => CountedStore(
      await PageBlockStore.open(
        await FileKeyValueStore.open(Directory('${root.path}/business')),
      ),
    );
    var counted = await openFiles();
    var repo = await LibraryRepository.openCatalog(store: counted);
    NoteSyncBusiness owner() => NoteSyncBusiness(
      repository: repo,
      sdk: sdk,
      replicaId: 'receiver',
      applicationId: 'note-app',
      spaceId: 'space',
    );
    var business = owner();
    final epoch = await business.currentEpoch();
    final projection = NoteSyncProjection.fromSnapshot(
      LibrarySnapshot(
        notebooks: [
          Notebook(
            id: 'n',
            title: '原子正文',
            pages: [NotePage(id: 'p')],
          ),
        ],
        folders: const [],
        settings: const {},
        assets: const {},
        assetBytes: const {},
      ),
    );
    final key = NoteSyncCommitKey(
      applicationId: 'note-app',
      spaceId: 'space',
      replicaId: 'receiver',
      businessEpoch: epoch,
      sourceReplicaId: 'source',
      batchId: 'original-batch',
      contentDigest: Uint8List.fromList(List.filled(32, 1)),
    );
    final before = counted.commits;
    await business.apply(
      NoteSyncIncomingBatch(
        key: key,
        sourceDeviceId: 'source-device',
        attachments: const {},
        payload: NoteSyncMessage.snapshot(
          projection: projection,
          revisionId: 'r1',
          version: {'source': 1},
        ).encode(),
      ),
    );
    expect(counted.commits - before, 1);
    expect(
      counted.lastWrites.any((key) => key.startsWith('sync/heads-v1/')),
      isTrue,
    );
    expect(
      counted.lastWrites.any((key) => key.startsWith('sync/applied-v1/')),
      isTrue,
    );
    expect(
      counted.lastWrites.any(
        (key) => key.startsWith('sync/revisions-v1/') && key.endsWith('/body'),
      ),
      isTrue,
    );
    final receipt = (await business.lookup(key))!;
    final justWritten = counted.revisionBodyReads;
    final graph = await business.revisionMetadata(receipt);
    expect(graph.values.single.objectId, 'notebook/n');
    expect(counted.revisionBodyReads, justWritten);
    await repo.close();
    // Simulate the durable gap: business is committed, but the SDK was never
    // asked to register protection. Reopen both original storage locations.
    counted = await openFiles();
    repo = await LibraryRepository.openCatalog(store: counted);
    business = owner();
    var store = sdk.openBatchStore(options());
    final bridge = NoteSyncBusinessPort(business);
    final client = await NoteSyncBusinessClient.connect(bridge.sendPort);
    try {
      final commits = counted.commits;
      final initialReads = counted.revisionBodyReads;
      await reconcileNoteSyncCommitted(
        sdk: sdk,
        store: store,
        client: client,
        actual: receipt,
        catalogId: 'catalog',
      );
      expect(counted.revisionBodyReads, greaterThan(initialReads));
      final snapshot = await client.contentProtectionSnapshot();
      final content = snapshot.headsByEpoch[epoch]!['notebook/n']!;
      expect(
        store
            .contentHold(NoteSyncContentHolds.headOwner(epoch, 'notebook/n'))
            .contentIds,
        [content],
      );
      expect(
        store
            .contentHold(NoteSyncContentHolds.receiptOwner(key.toJson()))
            .contentIds,
        [content],
      );
      final sequence = store.metadataSequence;
      await reconcileNoteSyncCommitted(
        sdk: sdk,
        store: store,
        client: client,
        actual: receipt,
        catalogId: 'catalog',
      );
      expect(store.metadataSequence, sequence);
      // Simulate the SDK-confirmed completion boundary that releases this owner.
      // Recovery enumerates confirmed declarations too; it must not re-register
      // this terminal owner and append two events on every application restart.
      final receiptOwner = NoteSyncContentHolds.receiptOwner(key.toJson());
      NoteSyncContentHolds(store).ensure(receiptOwner, const []);
      final completedSequence = store.metadataSequence;
      expect(counted.commits, commits);
      expect((await business.lookup(key))!.toJson(), receipt.toJson());
      expect((await repo.loadNotebook('n')).title, '原子正文');
      store.close();
      store = sdk.openBatchStore(options());
      final completedReads = counted.revisionBodyReads;
      await reconcileNoteSyncCommitted(
        sdk: sdk,
        store: store,
        client: client,
        actual: receipt,
        catalogId: 'catalog',
      );
      expect(counted.revisionBodyReads, completedReads);
      expect(store.metadataSequence, completedSequence);
      expect(store.contentHold(receiptOwner).contentIds, isEmpty);
      expect(counted.commits, commits);
      expect(
        store
            .contentHold(NoteSyncContentHolds.headOwner(epoch, 'notebook/n'))
            .contentIds,
        [content],
      );
    } finally {
      await client.close();
      await bridge.close();
      store.close();
      await repo.close();
    }
  }, skip: !Platform.isWindows);

  test('outbox protects durable heads and exact original task before acceptance without a second Note commit', () async {
    final memory = MemoryKeyValueStore();
    final repo = await LibraryRepository.openCatalog(store: memory);
    final business = NoteSyncBusiness(
      repository: repo,
      sdk: sdk,
      replicaId: 'receiver',
      applicationId: 'note-app',
      spaceId: 'space',
    );
    await repo.saveNotebook(
      Notebook(
        id: 'n',
        title: '待发',
        pages: [NotePage(id: 'p')],
      ),
    );
    final store = sdk.openBatchStore(options());
    try {
      final outbox = NoteSyncOutbox(
        sdk: sdk,
        store: store,
        stagingDirectory: Directory('${root.path}/staging'),
      );
      late String batch;
      await business.withPreparedLibrary((prepared) async {
        final commits = memory.commitCount;
        final result = await outbox.submit(
          prepared,
          NativeDispatchPlan(
            instanceId: 'center',
            groupId: 'group',
            targets: [
              NativeDispatchTarget(
                deviceId: 'target',
                applicationId: 'note-app',
                installationId: 'install',
                spaceId: 'space',
              ),
            ],
          ),
        );
        batch = result.batchId!;
        expect(memory.commitCount, commits);
        expect(store.reconcile(batch), isTrue);
        expect(
          store
              .contentHold(NoteSyncContentHolds.taskOwner(batch))
              .contentIds
              .toSet(),
          prepared.revisionMetadata.keys.toSet(),
        );
        expect(
          store
              .contentHold(
                NoteSyncContentHolds.headOwner(
                  prepared.businessEpoch,
                  'notebook/n',
                ),
              )
              .contentIds,
          [prepared.headContentIds['notebook/n']],
        );
      });
      final before = store.metadataSequence;
      NoteSyncContentHolds(store).outbound(const []);
      expect(store.metadataSequence, before);
    } finally {
      store.close();
      await repo.close();
    }
  }, skip: !Platform.isWindows);
}
