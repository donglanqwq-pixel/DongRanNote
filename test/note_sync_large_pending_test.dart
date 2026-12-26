import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/note_sync_message.dart';
import 'package:lightweight_notes/data/page_block_store.dart';
import 'package:lightweight_notes/platform/native_sync_sdk.dart';
import 'package:lightweight_notes/platform/note_sync_business.dart';
import 'package:lightweight_notes/platform/note_sync_content_holds.dart';
import 'package:lightweight_notes/platform/note_sync_outbound_index.dart';
import 'package:lightweight_notes/platform/note_sync_outbox.dart';
import 'package:lightweight_notes/platform/storage_io.dart';

const _app = 'com.donglan.dongrannote';
const _largeBytes = 8 * 1024 * 1024;

class _Fixture {
  _Fixture(this.root, this.sdk, this.repo, this.business, this.store) {
    index = NoteSyncOutboundIndex(store);
  }

  final Directory root;
  final GlobalSendNative sdk;
  LibraryRepository repo;
  NoteSyncBusiness business;
  NativeBatchStore store;
  late NoteSyncOutboundIndex index;

  static Future<_Fixture> create() async {
    final parent = await Directory('build/tool-temp').absolute
        .create(recursive: true);
    final root = await parent.createTemp('sync-large-pending-');
    final sdk = loadNoteSyncSdk(
      packagedLibraryPath: File(
        'third_party/globalsend_sdk/windows/globalsend_sdk.dll',
      ).absolute.path,
    );
    final repo = await LibraryRepository.openCatalog(
      store: await PageBlockStore.open(
        await FileKeyValueStore.open(Directory('${root.path}/business')),
      ),
    );
    await Directory('${root.path}/custody').create();
    final business = NoteSyncBusiness(
      repository: repo,
      sdk: sdk,
      replicaId: 'source',
      applicationId: _app,
      spaceId: 'library',
    );
    return _Fixture(root, sdk, repo, business, _open(sdk, root));
  }

  static NativeBatchStore _open(GlobalSendNative sdk, Directory root) =>
      sdk.openBatchStore(
        NativeBatchOptions(
          databasePath: '${root.path}/journal.sqlite',
          privateAttachmentRoot: '${root.path}/custody',
          applicationId: _app,
          spaceId: 'library',
          replicaId: 'source',
          maxRecordBytes: 256 * 1024 * 1024,
          maxAttachmentBytes: 256 * 1024 * 1024,
        ),
      );

  NativeDispatchPlan plan(List<String> devices) => NativeDispatchPlan(
    instanceId: 'center',
    groupId: 'group',
    targets: [
      for (final device in devices)
        NativeDispatchTarget(
          deviceId: device,
          applicationId: _app,
          installationId: 'install-$device',
          spaceId: 'library',
        ),
    ],
  );

  Future<void> seed() async {
    // Independent root notebooks have separate business transactions. The raw
    // notebook header alone reaches the splitter's threshold, before base64.
    await repo.saveNotebook(
      Notebook(
        id: 'large',
        title: 'L' * _largeBytes,
        pages: [NotePage(id: 'large-page')],
      ),
    );
    await editSmall('small initial');
    await business.withPreparedLibrary((prepared) async {
      final transactions = prepared.message().transactions;
      expect(transactions, hasLength(2));
      expect(transactions.every((t) => t.notebooks.length == 1), isTrue);
      final large = transactions
          .singleWhere((t) => t.notebooks.single.noteId == 'large')
          .notebooks
          .single;
      expect(
        large.upserts.values.fold<int>(0, (sum, bytes) => sum + bytes.length),
        greaterThanOrEqualTo(_largeBytes),
      );
    });
  }

  Future<void> editSmall(String title) => repo.saveNotebook(
    Notebook(
      id: 'small',
      title: title,
      pages: [NotePage(id: 'small-page')],
    ),
  );

  NoteSyncOutbox outbox() => NoteSyncOutbox(
    sdk: sdk,
    store: store,
    index: index,
    stagingDirectory: Directory('${root.path}/staging'),
  );

  // Same preparation / deliveryParts / submit path as runtime _submit. No
  // receivedFrom proofs, receipts, network listeners or remote applications.
  Future<List<NoteSyncSubmission>> publish({
    List<String> devices = const ['a'],
  }) => business.withPreparedLibrary((prepared) async {
    final sender = outbox();
    final route = plan(devices);
    final results = <NoteSyncSubmission>[];
    for (final part in await sender.deliveryParts(prepared, route)) {
      results.add(await sender.submit(part, route));
    }
    return results;
  });

  List<NativeOutboundRecoveryEntry> recover() {
    final through = store.metadataSequence;
    final entries = <NativeOutboundRecoveryEntry>[];
    var after = 0;
    while (after < through) {
      final page = store.recoveryOutbound(
        afterSequence: after,
        throughSequence: through,
        scanLimit: 2,
      );
      entries.addAll(page.entries);
      if (!page.hasMore) break;
      expect(page.nextSequence, greaterThan(after));
      after = page.nextSequence;
    }
    for (final entry in entries) {
      for (final target in entry.targets) {
        expect(target.cancelled, isFalse);
        expect(target.stage, isNot(NativeBatchStage.applied));
        expect(
          store.applicationReceipt(entry.batchId, target.deviceId),
          isNull,
        );
      }
    }
    return entries;
  }

  void reopen() {
    store.close();
    store = _open(sdk, root);
    index = NoteSyncOutboundIndex(store);
  }

  Future<void> coldReopen() async {
    store.close();
    await repo.close();
    repo = await LibraryRepository.openCatalog(
      store: await PageBlockStore.open(
        await FileKeyValueStore.open(Directory('${root.path}/business')),
      ),
    );
    business = NoteSyncBusiness(
      repository: repo,
      sdk: sdk,
      replicaId: 'source',
      applicationId: _app,
      spaceId: 'library',
    );
    store = _open(sdk, root);
    index = NoteSyncOutboundIndex(store);
    business.pendingSnapshotHolds = index.pendingSnapshotHolds();
  }

  Future<void> close() async {
    store.close();
    await repo.close();
    await root.delete(recursive: true);
  }
}

NoteSyncSubmission _smallSnapshot(List<NoteSyncSubmission> results) {
  final submitted = results.where((r) => !r.noChanges).toList();
  expect(submitted, hasLength(1));
  final result = submitted.single;
  final transaction = result.message.transactions.single;
  final message = transaction.notebooks.single;
  expect(message.noteId, 'small');
  expect(message.kind, NoteSyncMessageKind.snapshot);
  expect(message.baseRevisionId, isNull);
  expect(transaction.folders, isEmpty);
  expect(result.message.encode().length, lessThan(64 * 1024));
  return result;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'pending large task is retained while repeated small edits stay snapshots across reopen',
    () async {
      final fixture = await _Fixture.create();
      try {
        await fixture.seed();
        final initial = await fixture.publish();
        expect(initial.where((r) => !r.noChanges), hasLength(2));
        final large = initial.singleWhere(
          (r) =>
              r.message.transactions.single.notebooks.single.noteId == 'large',
        );
        final originalLargeId = large.batchId!;
        final initialPending = fixture.recover();
        expect(initialPending, hasLength(2));
        expect(
          initialPending
              .where((entry) => entry.payloadBytes >= _largeBytes)
              .map((entry) => entry.batchId),
          [originalLargeId],
        );

        for (var edit = 1; edit <= 2; edit++) {
          await fixture.editSmall('small edit $edit');
          _smallSnapshot(await fixture.publish());
          final pending = fixture.recover();
          expect(pending, hasLength(2 + edit));
          expect(
            pending
                .where((entry) => entry.payloadBytes >= _largeBytes)
                .map((entry) => entry.batchId),
            [originalLargeId],
          );
        }

        final sequence = fixture.store.metadataSequence;
        final ids = fixture.recover().map((e) => e.batchId).toSet();
        fixture.reopen();
        await fixture.publish();
        expect(fixture.store.metadataSequence, sequence);
        expect(fixture.recover().map((e) => e.batchId).toSet(), ids);

        await fixture.editSmall('small edit after reopen');
        _smallSnapshot(await fixture.publish());
        expect(fixture.recover(), hasLength(5));
        expect(
          fixture
              .recover()
              .where((e) => e.payloadBytes >= _largeBytes)
              .map((e) => e.batchId),
          [originalLargeId],
        );

        final added = await fixture.publish(devices: ['a', 'b']);
        expect(added.where((r) => !r.noChanges), hasLength(2));
        final newLarge = added.singleWhere(
          (r) =>
              r.message.transactions.single.notebooks.single.noteId == 'large',
        );
        expect(newLarge.batchId, isNot(originalLargeId));
        expect(newLarge.message.encode(), large.message.encode());
        expect(
          fixture.store
              .dispatchPlan(newLarge.batchId!)!
              .targets
              .map((t) => t.deviceId),
          ['b'],
        );
        final pending = fixture.recover();
        expect(pending, hasLength(7));
        expect(
          pending.where((e) => e.payloadBytes >= _largeBytes),
          hasLength(2),
        );
        expect(
          fixture.store
              .dispatchPlan(originalLargeId)!
              .targets
              .map((t) => t.deviceId),
          ['a'],
        );
      } finally {
        await fixture.close();
      }
    },
    skip: !Platform.isWindows,
    timeout: const Timeout(Duration(minutes: 3)),
  );

  test(
    'legacy combined pending batch stays byte-identical without a new task on cold reopen',
    () async {
      final fixture = await _Fixture.create();
      try {
        await fixture.seed();
        // Deliberately bypass deliveryParts to represent the pre-upgrade path.
        final original = await fixture.business.withPreparedLibrary(
          (prepared) => fixture.outbox().submit(prepared, fixture.plan(['a'])),
        );
        expect(original.message.transactions, hasLength(2));
        expect(fixture.recover(), hasLength(1));
        final bytes = original.message.encode();
        final sequence = fixture.store.metadataSequence;
        fixture.reopen();

        final replay = await fixture.publish();
        expect(replay, hasLength(1));
        expect(replay.single.batchId, original.batchId);
        expect(replay.single.message.encode(), bytes);
        expect(fixture.store.metadataSequence, sequence);
        expect(fixture.recover().map((e) => e.batchId), [original.batchId]);

        final added = (await fixture.publish(devices: ['a', 'b']))
            .where((result) => !result.noChanges)
            .toList();
        expect(added, isNotEmpty);
        final originalNotes = {
          for (final transaction in original.message.transactions)
            for (final note in transaction.notebooks)
              note.noteId: note.encode(),
        };
        final deliveredNotes = {
          for (final result in added)
            for (final transaction in result.message.transactions)
              for (final note in transaction.notebooks)
                note.noteId: note.encode(),
        };
        expect(deliveredNotes, originalNotes);
        for (final result in added) {
          expect(
            fixture.store
                .dispatchPlan(result.batchId!)!
                .targets
                .map((target) => target.deviceId),
            ['b'],
            reason: 'Adding B must not send legacy pending content to A twice.',
          );
        }
        expect(
          fixture
              .recover()
              .where(
                (entry) =>
                    entry.targets.any((target) => target.deviceId == 'a'),
              )
              .map((entry) => entry.batchId),
          [original.batchId],
        );
      } finally {
        await fixture.close();
      }
    },
    skip: !Platform.isWindows,
    timeout: const Timeout(Duration(minutes: 3)),
  );

  test(
    'editing only the small notebook after reopening a legacy combined task does not queue the large notebook again',
    () async {
      final fixture = await _Fixture.create();
      try {
        await fixture.seed();
        final original = await fixture.business.withPreparedLibrary(
          (prepared) => fixture.outbox().submit(prepared, fixture.plan(['a'])),
        );
        expect(original.message.transactions, hasLength(2));
        fixture.reopen();
        await fixture.editSmall('small edit after legacy reopen');
        final results = await fixture.publish();
        final pending = fixture.recover();
        expect(
          pending
              .where((entry) => entry.payloadBytes >= _largeBytes)
              .map((entry) => entry.batchId),
          [original.batchId],
        );
        expect(pending, hasLength(2));
        _smallSnapshot(results);
      } finally {
        await fixture.close();
      }
    },
    skip: !Platform.isWindows,
    timeout: const Timeout(Duration(minutes: 3)),
  );

  test(
    'legacy combined task survives multiple published revisions and a full cold reopen without losing a new target',
    () async {
      final fixture = await _Fixture.create();
      try {
        await fixture.seed();
        final original = await fixture.business.withPreparedLibrary(
          (prepared) => fixture.outbox().submit(prepared, fixture.plan(['a'])),
        );
        expect(original.message.transactions, hasLength(2));
        final originalNotes = original.message.transactions.expand(
          (transaction) => transaction.notebooks,
        );
        final large = originalNotes.singleWhere(
          (note) => note.noteId == 'large',
        );
        var small = originalNotes.singleWhere((note) => note.noteId == 'small');
        final revisions = {small.revisionId};
        for (var edit = 1; edit <= 2; edit++) {
          await fixture.editSmall('small legacy generation $edit');
          final next = _smallSnapshot(await fixture.publish())
              .message
              .transactions
              .single
              .notebooks
              .single;
          expect(revisions.add(next.revisionId), isTrue);
          expect(next.version['source'], small.version['source']! + 1);
          expect(next.parents, [small.version]);
          small = next;
          final pending = fixture.recover();
          expect(pending, hasLength(1 + edit));
          expect(
            pending
                .where((entry) => entry.payloadBytes >= _largeBytes)
                .map((entry) => entry.batchId),
            [original.batchId],
          );
        }
        expect(revisions, hasLength(3));
        final sequence = fixture.store.metadataSequence;
        final ids = fixture.recover().map((entry) => entry.batchId).toSet();
        await fixture.coldReopen();
        await fixture.business.withPreparedLibrary((prepared) async {
          final restored = prepared
              .message()
              .transactions
              .expand((transaction) => transaction.notebooks)
              .singleWhere((note) => note.noteId == 'small');
          expect(restored.revisionId, small.revisionId);
          expect(restored.version, small.version);
          expect(restored.parents, small.parents);
        });
        await fixture.publish();
        expect(fixture.store.metadataSequence, sequence);
        expect(fixture.recover().map((entry) => entry.batchId).toSet(), ids);
        expect(
          fixture
              .recover()
              .where((entry) => entry.payloadBytes >= _largeBytes)
              .map((entry) => entry.batchId),
          [original.batchId],
        );

        final added = (await fixture.publish(devices: ['a', 'b']))
            .where((result) => !result.noChanges)
            .toList();
        expect(added, hasLength(2));
        expect(
          {
            for (final result in added)
              for (final transaction in result.message.transactions)
                for (final note in transaction.notebooks)
                  note.noteId: note.encode(),
          },
          {'large': large.encode(), 'small': small.encode()},
        );
        for (final result in added) {
          expect(
            fixture.store
                .dispatchPlan(result.batchId!)!
                .targets
                .map(
                  (target) => (
                    target.deviceId,
                    target.applicationId,
                    target.installationId,
                    target.spaceId,
                  ),
                ),
            [('b', _app, 'install-b', 'library')],
          );
        }
        for (final id in ids) {
          expect(
            fixture.store
                .dispatchPlan(id)!
                .targets
                .map(
                  (target) => (
                    target.deviceId,
                    target.applicationId,
                    target.installationId,
                    target.spaceId,
                  ),
                ),
            [('a', _app, 'install-a', 'library')],
          );
        }
        final pending = fixture.recover();
        expect(pending, hasLength(5));
        expect(
          pending.where((entry) => entry.payloadBytes >= _largeBytes),
          hasLength(2),
        );
      } finally {
        await fixture.close();
      }
    },
    skip: !Platform.isWindows,
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
