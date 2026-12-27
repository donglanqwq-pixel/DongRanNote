import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/page_block_store.dart';
import 'package:lightweight_notes/platform/native_sync_sdk.dart';
import 'package:lightweight_notes/platform/note_sync_business.dart';
import 'package:lightweight_notes/platform/note_sync_outbox.dart';
import 'package:lightweight_notes/platform/note_sync_outbound_index.dart';
import 'package:lightweight_notes/platform/storage_io.dart';

const _app = 'com.donglan.dongrannote';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final legacy in [false, true]) {
    test(
      'per-installation delta and snapshot preserve ${legacy ? "legacy combined" : "independent"} pending tasks after reopen',
      () async {
        final parent = await Directory('build/tool-temp').absolute
            .create(recursive: true);
        final root = await parent.createTemp('sync-reselect-');
        final sdk = loadNoteSyncSdk(
          packagedLibraryPath: File(
            'third_party/globalsend_sdk/windows/globalsend_sdk.dll',
          ).absolute.path,
        );
        var repo = await LibraryRepository.openCatalog(
          store: await PageBlockStore.open(
            await FileKeyValueStore.open(Directory('${root.path}/business')),
          ),
        );
        var business = NoteSyncBusiness(
          repository: repo,
          sdk: sdk,
          replicaId: 'source',
          applicationId: _app,
          spaceId: 'library',
        );
        final custody = await Directory('${root.path}/custody').create();
        NativeBatchStore open() => sdk.openBatchStore(
          NativeBatchOptions(
            databasePath: '${root.path}/journal.sqlite',
            privateAttachmentRoot: custody.path,
            applicationId: _app,
            spaceId: 'library',
            replicaId: 'source',
            maxRecordBytes: 256 * 1024 * 1024,
            maxAttachmentBytes: 256 * 1024 * 1024,
          ),
        );
        var store = open();
        var index = NoteSyncOutboundIndex(store);
        final targets = [
          for (final device in ['a', 'b'])
            NativeDispatchTarget(
              deviceId: device,
              applicationId: _app,
              installationId: 'install-$device',
              spaceId: 'library',
            ),
        ];
        NativeDispatchPlan plan(List<NativeDispatchTarget> selected) =>
            NativeDispatchPlan(
              instanceId: 'center',
              groupId: 'group',
              targets: selected,
            );
        final knownByA = <String>{};

        final knownByC = <String>{};
        final all = [
          ...targets,
          NativeDispatchTarget(
            deviceId: 'c',
            applicationId: _app,
            installationId: 'install-c',
            spaceId: 'library',
          ),
          NativeDispatchTarget(
            deviceId: 'd',
            applicationId: _app,
            installationId: 'install-d',
            spaceId: 'library',
          ),
        ];
        final protected = <String>{};
        NoteSyncOutbox outbox() => NoteSyncOutbox(
          sdk: sdk,
          onPending: (id, recipients) async {
            expect(
              recipients.map((r) => r.installationId),
              store.dispatchPlan(id)!.targets.map((r) => r.installationId),
            );
            protected.add(id);
          },
          store: store,
          index: index,
          stagingDirectory: Directory('${root.path}/staging'),
          receivedFrom: (target) => switch (target.deviceId) {
            'a' || 'd' => knownByA,
            'c' => knownByC,
            _ => const <String>[],
          },
        );
        Future<List<NoteSyncSubmission>> publish({bool denyNew = false}) =>
            business.withPreparedLibrary(
              (prepared) => outbox()
                  .submitByInstallation(
                    prepared,
                    plan(all),
                    beforeAdmission: (id, bytes, selected) async {
                      if (denyNew) {
                        fail('original pending was queued again: $id');
                      }
                      expect(bytes, greaterThan(0));
                      expect(
                        selected.map((t) => t.deviceId).toList(),
                        anyOf(equals(['a', 'd']), equals(['b'])),
                      );
                    },
                  )
                  .toList(),
            );
        Future<void> edit(String title) => repo.saveNotebook(
          Notebook(
            id: 'note',
            title: title,
            pages: [NotePage(id: 'page')],
          ),
        );
        try {
          expect(sdk.supportsTransactionPlanning, isTrue);
          await edit('initial retained source');
          await business.withPreparedLibrary((prepared) async {
            knownByA.addAll(prepared.headContentIds.values);
          });
          await edit('updated source');
          await business.withPreparedLibrary((prepared) async {
            knownByC.addAll(prepared.headContentIds.values);
          });
          String? old;
          if (legacy) {
            final accepted = await business.withPreparedLibrary(
              (prepared) => outbox().submit(prepared, plan(all)),
            );
            old = accepted.batchId;
            expect(
              accepted.message.transactions.single.notebooks.single.kind.name,
              'snapshot',
            );
          }
          final results = await publish(denyNew: legacy);
          if (!legacy) {
            final queued = results.where((r) => !r.noChanges).toList();
            expect(queued, hasLength(2));
            expect(
              queued.map(
                (r) => r.message.transactions.single.notebooks.single.kind.name,
              ),
              ['delta', 'snapshot'],
            );
            expect(
              store
                  .dispatchPlan(queued.first.batchId!)!
                  .targets
                  .map((t) => t.deviceId),
              ['a', 'd'],
            );
            expect(
              store.dispatchPlan(queued.last.batchId!)!.targets.single.deviceId,
              'b',
            );
            expect(results.where((r) => r.noChanges), hasLength(1));
          } else {
            expect(results.every((r) => r.noChanges), isTrue);
            expect(store.progress(old!, 'a')!.cancelled, isFalse);
          }
          final sequence = store.metadataSequence;
          protected.clear();
          await publish(denyNew: true);
          final expectedPending = legacy
              ? [old!]
              : results.where((r) => !r.noChanges).map((r) => r.batchId!);
          expect(protected, unorderedEquals(expectedPending));
          expect(store.metadataSequence, sequence);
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
          store = open();
          index = NoteSyncOutboundIndex(store);
          protected.clear();
          await publish(denyNew: true);
          expect(protected, unorderedEquals(expectedPending));
          expect(store.metadataSequence, sequence);
          // A cancelled target is a fresh attempt; other pending recipients stay put.
          final entries = store
              .recoveryOutbound(
                afterSequence: 0,
                throughSequence: store.metadataSequence,
                scanLimit: 256,
                pendingOnly: false,
              )
              .entries;
          final a = entries.singleWhere(
            (r) => r.targets.any((t) => t.deviceId == 'a'),
          );
          store.cancel(a.batchId, targets: ['a']);
          final newIds = <String>[];
          await business.withPreparedLibrary(
            (prepared) => outbox()
                .submitByInstallation(
                  prepared,
                  plan(all),
                  beforeAdmission: (id, bytes, selected) async {
                    newIds.add(id);
                    expect(selected.map((t) => t.deviceId), ['a']);
                  },
                )
                .toList(),
          );
          expect(newIds, hasLength(1));
          expect(
            store.dispatchPlan(newIds.single)!.targets.single.deviceId,
            'a',
          );
          expect(store.progress(a.batchId, 'a')!.cancelled, isTrue);
        } finally {
          store.close();
          await repo.close();
          await root.delete(recursive: true);
        }
      },
      skip: !Platform.isWindows,
    );
  }
}
