import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/page_block_store.dart';
import 'package:lightweight_notes/platform/native_sync_sdk.dart';
import 'package:lightweight_notes/platform/note_sync_business.dart';
import 'package:lightweight_notes/platform/note_sync_outbox.dart';
import 'package:lightweight_notes/platform/storage_io.dart';

const _app = 'com.donglan.dongrannote';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final scenario in ['add', 'delta', 'known', 'cancel', 'partial']) {
    final partial = scenario == 'partial';
    test(
      switch (scenario) {
        'add' => 'adding a device does not send the same content to an existing target twice',
        'delta' => 'a pending delta still covers its target when a new device needs a snapshot',
        'known' => 'a new recipient does not cause a peer with all heads to receive its own revisions',
        _ =>
          'reselecting ${partial ? 'one cancelled target' : 'a cancelled batch'} '
              'uses a new idempotent batch without reviving the original',
      },
      () async {
        final parent = await Directory('build/tool-temp').absolute
            .create(recursive: true);
        final root = await parent.createTemp('sync-reselect-');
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
        final business = NoteSyncBusiness(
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
        Future<NoteSyncSubmission> submit({
          List<NativeDispatchTarget>? selected,
          Future<void> Function(String, int)? beforeAdmission,
        }) => business.withPreparedLibrary(
          (prepared) =>
              NoteSyncOutbox(
                receivedFrom: (target) =>
                    target.deviceId == 'a' ? knownByA : const [],
                sdk: sdk,
                store: store,
                stagingDirectory: Directory('${root.path}/staging'),
              ).submit(
                prepared,
                plan(selected ?? targets),
                beforeAdmission: beforeAdmission,
              ),
        );
        try {
          await repo.saveNotebook(
            Notebook(
              id: 'note',
              title: 'retained local content',
              pages: [NotePage(id: 'page')],
            ),
          );
          if (scenario == 'known' || scenario == 'delta') {
            await business.withPreparedLibrary((prepared) async {
              knownByA.addAll(prepared.headContentIds.values);
            });
          }
          if (scenario == 'known') {
            final added = await submit();
            expect(
              store
                  .dispatchPlan(added.batchId!)!
                  .targets
                  .map((t) => t.deviceId),
              ['b'],
            );
            expect(added.message.transactions, isNotEmpty);
            return;
          }
          if (scenario == 'add' || scenario == 'delta') {
            if (scenario == 'delta') {
              await repo.saveNotebook(
                Notebook(
                  id: 'note',
                  title: 'second revision',
                  pages: [NotePage(id: 'page')],
                ),
              );
            }
            final first = await submit(selected: [targets.first]);
            final added = await submit();
            if (scenario == 'delta') {
              expect(
                first.message.transactions.single.notebooks.single.kind.name,
                'delta',
              );
              expect(
                added.message.transactions.single.notebooks.single.kind.name,
                'snapshot',
              );
            } else {
              expect(added.message.encode(), first.message.encode());
            }
            expect(
              store
                  .dispatchPlan(added.batchId!)!
                  .targets
                  .map((t) => t.deviceId),
              ['b'],
            );
            expect(store.progress(first.batchId!, 'a')!.cancelled, isFalse);
            final sequence = store.metadataSequence;
            store.close();
            store = open();
            expect((await submit()).noChanges, isTrue);
            expect(store.metadataSequence, sequence);
            // A new revision for both devices must not be swallowed.
            await repo.saveNotebook(
              Notebook(
                id: 'note',
                title: 'modified local content',
                pages: [NotePage(id: 'page')],
              ),
            );
            final edited = await submit();
            expect(store.dispatchPlan(edited.batchId!)!.targets, hasLength(2));
            return;
          }
          final first = await submit();
          final original = first.batchId!;
          store.cancel(original, targets: partial ? ['a'] : null);
          expect(store.progress(original, 'a')!.cancelled, isTrue);
          final otherProgress = store.progress(original, 'b');

          String? attempted;
          await expectLater(
            submit(
              beforeAdmission: (id, bytes) async {
                attempted = id;
                expect(id, isNot(original));
                expect(bytes, greaterThan(0));
                expect(store.reconcile(id), isFalse);
                throw StateError('execution denied');
              },
            ),
            throwsStateError,
          );
          expect(store.reconcile(attempted!), isFalse);
          expect(
            await Directory('${root.path}/staging').list().toList(),
            isEmpty,
          );

          var admissions = 0;
          final retried = await submit(
            beforeAdmission: (id, bytes) async {
              admissions++;
              expect(id, attempted);
              expect(bytes, greaterThan(0));
            },
          );
          expect(admissions, 1);
          final retry = retried.batchId!;
          expect(retry, attempted);
          expect(retried.message.encode(), first.message.encode());
          expect(store.progress(original, 'a')!.cancelled, isTrue);
          expect(store.progress(original, 'b'), otherProgress);
          expect(store.progress(retry, 'a')!.cancelled, isFalse);
          expect(
            store.dispatchPlan(retry)!.targets.map((t) => t.deviceId),
            partial ? ['a'] : ['a', 'b'],
          );
          if (partial) expect(store.progress(retry, 'b'), isNull);
          final sequence = store.metadataSequence;
          expect((await submit()).batchId, retry);
          expect(store.metadataSequence, sequence);
          store.close();
          store = open();
          expect((await submit()).batchId, retry);
          expect(store.metadataSequence, sequence);

          // A later explicit cancellation gets a distinct next attempt. The
          // previously cancelled attempts remain immutable across reopen.
          store.cancel(retry);
          final next = (await submit()).batchId!;
          expect(next, isNot(original));
          expect(next, isNot(retry));
          expect(store.progress(retry, 'a')!.cancelled, isTrue);
          expect(store.progress(original, 'b'), otherProgress);
          final nextSequence = store.metadataSequence;
          expect((await submit()).batchId, next);
          expect(store.metadataSequence, nextSequence);
          if (partial) {
            expect(store.progress(next, 'b'), isNull);
            // B is still pending in the original batch. Selecting only B
            // must neither queue it again nor bring A back into the plan.
            final onlyB = await submit(selected: [targets.last]);
            expect(onlyB.noChanges, isTrue);
            expect(store.metadataSequence, nextSequence);
            expect(store.progress(original, 'b'), otherProgress);
            expect(store.progress(original, 'a')!.cancelled, isTrue);
          }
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
