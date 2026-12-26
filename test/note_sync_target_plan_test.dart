import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/page_block_store.dart';
import 'package:lightweight_notes/platform/native_sync_sdk.dart';
import 'package:lightweight_notes/platform/note_sync_business.dart';
import 'package:lightweight_notes/platform/note_sync_outbox.dart';
import 'package:lightweight_notes/platform/storage_io.dart';
import 'package:lightweight_notes/platform/note_sync_target_plan.dart';

const _app = 'com.donglan.dongrannote', _space = 'library';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('actual Note outbox preserves same-device installations across grouping replay and reopen', () async {
    final parent = await Directory('build/tool-temp').absolute
        .create(recursive: true);
    final root = await parent.createTemp('multi-install-');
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
    const app = 'com.donglan.dongrannote';
    final business = NoteSyncBusiness(
      repository: repo,
      sdk: sdk,
      replicaId: 'source',
      applicationId: app,
      spaceId: 'library',
    );
    final custody = await Directory('${root.path}/custody').create();
    NativeBatchStore open() => sdk.openBatchStore(
      NativeBatchOptions(
        databasePath: '${root.path}/journal.sqlite',
        privateAttachmentRoot: custody.path,
        applicationId: app,
        spaceId: 'library',
        replicaId: 'source',
        maxRecordBytes: 256 * 1024 * 1024,
        maxAttachmentBytes: 256 * 1024 * 1024,
      ),
    );
    var store = open();
    final targets = <Map<String, dynamic>>[
      {
        'deviceId': 'device-a',
        'applicationId': app,
        'installationId': 'install-2',
        'spaceId': 'library',
      },
      {
        'deviceId': 'device-b',
        'applicationId': app,
        'installationId': 'install-3',
        'spaceId': 'library',
      },
      {
        'deviceId': 'device-a',
        'applicationId': app,
        'installationId': 'install-1',
        'spaceId': 'library',
      },
    ];
    final groups = partitionNoteSyncTargets(targets);
    expect(groups, hasLength(2));
    expect(
      groups.map((g) => g.map((t) => t.installationId).toList()).toList(),
      [
        ['install-1', 'install-3'],
        ['install-2'],
      ],
    );
    for (final g in groups) {
      expect(g.map((t) => t.deviceId).toSet().length, g.length);
    }
    try {
      final remainders = <int>{};
      for (var padding = 0; padding < 12 && remainders.length < 3; padding++) {
        await repo.saveNotebook(
          Notebook(
            id: 'note',
            title: '${'x' * (70 * 1024 + padding)}汉字"\\',
            pages: [NotePage(id: 'page')],
          ),
        );
        await business.withPreparedLibrary((prepared) async {
          final payload = prepared.message().encode();
          remainders.add(payload.length % 3);
          final route = [
            'center汉字"\\',
            'group',
            for (final target in groups.first)
              [
                target.deviceId,
                target.applicationId,
                target.installationId,
                target.spaceId,
              ],
          ];
          final expected =
              'note-library:${sha256.convert(utf8.encode(jsonEncode([base64Encode(payload), route])))}';
          await expectLater(
            NoteSyncOutbox(
              sdk: sdk,
              store: store,
              stagingDirectory: Directory('${root.path}/staging'),
            ).submit(
              prepared,
              NativeDispatchPlan(
                instanceId: route.first as String,
                groupId: 'group',
                targets: groups.first,
              ),
              beforeAdmission: (id, bytes) async {
                expect(id, expected);
                throw StateError('compatibility check only');
              },
            ),
            throwsStateError,
          );
        });
      }
      expect(remainders, {0, 1, 2});
      await repo.saveNotebook(
        Notebook(
          id: 'note',
          title: 'whole-library',
          pages: [NotePage(id: 'page')],
        ),
      );
      final first = await business.withPreparedLibrary((prepared) async {
        final ids = <String>[];
        final outbox = NoteSyncOutbox(
          sdk: sdk,
          store: store,
          stagingDirectory: Directory('${root.path}/staging'),
        );
        String? deniedID;
        await expectLater(
          outbox.submit(
            prepared,
            NativeDispatchPlan(
              instanceId: 'center',
              groupId: 'group',
              targets: groups.first,
            ),
            beforeAdmission: (id, bytes) async {
              deniedID = id;
              expect(bytes, greaterThan(0));
              expect(store.reconcile(id), false);
              throw StateError('OS execution not admitted');
            },
          ),
          throwsStateError,
        );
        expect(store.reconcile(deniedID!), false);
        expect(
          await Directory('${root.path}/staging').list().toList(),
          isEmpty,
        );
        for (final routes in groups) {
          ids.add(
            (await outbox.submit(
              prepared,
              NativeDispatchPlan(
                instanceId: 'center',
                groupId: 'group',
                targets: routes,
              ),
              beforeAdmission: (id, bytes) async {
                expect(store.reconcile(id), false);
                expect(bytes, greaterThan(0));
                if (ids.isEmpty) expect(id, deniedID);
              },
            )).batchId!,
          );
        }
        return ids;
      });
      expect(first.toSet(), hasLength(2));
      final acceptedSequence = store.metadataSequence;
      Future<List<String>> replay() =>
          business.withPreparedLibrary((prepared) async {
            final ids = <String>[];
            final outbox = NoteSyncOutbox(
              sdk: sdk,
              store: store,
              stagingDirectory: Directory('${root.path}/staging'),
            );
            for (final routes in partitionNoteSyncTargets(
              targets.reversed.toList(),
            )) {
              ids.add(
                (await outbox.submit(
                  prepared,
                  NativeDispatchPlan(
                    instanceId: 'center',
                    groupId: 'group',
                    targets: routes,
                  ),
                )).batchId!,
              );
            }
            return ids;
          });
      expect(await replay(), first);
      expect(store.metadataSequence, acceptedSequence);
      store.close();
      store = open();
      expect(await replay(), first);
      expect(store.metadataSequence, acceptedSequence);
      for (var i = 0; i < first.length; i++) {
        final plan = store.dispatchPlan(first[i])!;
        expect(
          plan.targets
              .map(
                (t) => [
                  t.deviceId,
                  t.applicationId,
                  t.installationId,
                  t.spaceId,
                ],
              )
              .toList(),
          groups[i]
              .map(
                (t) => [
                  t.deviceId,
                  t.applicationId,
                  t.installationId,
                  t.spaceId,
                ],
              )
              .toList(),
        );
      }
      final route = groups.first.first;
      expect(
        () => cancelQueuedNoteSyncBatches(
          store: store,
          instanceId: 'center',
          groupId: 'group',
          target: route,
          batchIds: first,
          selected: targets,
        ),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            '请先取消勾选此设备',
          ),
        ),
      );
      expect(store.progress(first.first, 'device-a')!.cancelled, isFalse);
      expect(
        cancelQueuedNoteSyncBatches(
          store: store,
          instanceId: 'center',
          groupId: 'group',
          target: route,
          batchIds: [...first, first.first, 'unknown'],
          selected: targets
              .where((t) => t['installationId'] != 'install-1')
              .toList(),
        ),
        1,
      );
      store.close();
      store = open();
      expect(store.progress(first.first, 'device-a')!.cancelled, isTrue);
      expect(store.progress(first.first, 'device-b')!.cancelled, isFalse);
      expect(store.progress(first.last, 'device-a')!.cancelled, isFalse);
      expect(
        cancelQueuedNoteSyncBatches(
          store: store,
          instanceId: 'center',
          groupId: 'group',
          target: route,
          batchIds: first,
          selected: [],
        ),
        0,
      );
      expect((await repo.loadNotebook('note')).title, 'whole-library');
    } finally {
      store.close();
      await repo.close();
      await root.delete(recursive: true);
    }
  }, skip: !Platform.isWindows);
  test(
    'confirmed cancellation matches only original sync routes and batch IDs',
    () async {
      final parent = await Directory('build/tool-temp').absolute
          .create(recursive: true);
      final root = await parent.createTemp('cancel-route-');
      final sdk = loadNoteSyncSdk(
        packagedLibraryPath: File(
          'third_party/globalsend_sdk/windows/globalsend_sdk.dll',
        ).absolute.path,
      );
      final custody = await Directory('${root.path}/custody').create();
      final store = sdk.openBatchStore(
        NativeBatchOptions(
          databasePath: '${root.path}/journal.sqlite',
          privateAttachmentRoot: custody.path,
          applicationId: _app,
          spaceId: _space,
          replicaId: 'source',
          maxRecordBytes: 1048576,
          maxAttachmentBytes: 1048576,
        ),
      );
      const target = NativeDispatchTarget(
        deviceId: 'device-a',
        applicationId: _app,
        installationId: 'install-a',
        spaceId: _space,
      );
      final routes = <String, NativeDispatchPlan>{};
      void queue(
        String id, {
        String instance = 'center',
        String group = 'group',
        NativeDispatchTarget route = target,
      }) {
        final plan = NativeDispatchPlan(
          instanceId: instance,
          groupId: group,
          targets: [route],
        );
        store.submitDispatched(
          batchId: id,
          payload: Uint8List.fromList([1]),
          targets: [route.deviceId],
          plan: plan,
          expectedSequence: store.metadataSequence,
        );
        routes[id] = plan;
      }

      try {
        queue('confirmed');
        queue('later');
        queue('other-center', instance: 'other-center');
        queue('other-group', group: 'other-group');
        for (final field in [
          'device',
          'application',
          'installation',
          'space',
        ]) {
          queue(
            'other-$field',
            route: NativeDispatchTarget(
              deviceId: field == 'device' ? 'device-b' : target.deviceId,
              applicationId: field == 'application'
                  ? 'other-app'
                  : target.applicationId,
              installationId: field == 'installation'
                  ? 'other-install'
                  : target.installationId,
              spaceId: field == 'space' ? 'other-space' : target.spaceId,
            ),
          );
        }
        store.submit(
          batchId: 'unplanned',
          payload: Uint8List.fromList([1]),
          targets: [target.deviceId],
        );
        final source = await File('${root.path}/export.dlnote')
            .writeAsBytes([1]);
        store.submitFiles(
          requestId: 'ordinary-file',
          files: [
            NativeFileSource(
              fileId: 'export',
              displayName: 'export.dlnote',
              absolutePath: source.absolute.path,
              byteLength: 1,
            ),
          ],
          plan: NativeDispatchPlan(
            instanceId: 'center',
            groupId: 'group',
            service: 'fileTransfer',
            targets: [
              NativeDispatchTarget(
                deviceId: target.deviceId,
                applicationId: target.applicationId,
                installationId: target.installationId,
                spaceId: nativeFileInboxSpace,
              ),
            ],
          ),
          expectedSequence: store.fileSequence,
        );
        expect(
          cancelQueuedNoteSyncBatches(
            store: store,
            instanceId: 'center',
            groupId: 'group',
            target: target,
            batchIds: [
              ...routes.keys.where((id) => id != 'later'),
              'unplanned',
              'ordinary-file',
              'unknown',
            ],
            selected: [
              {
                'deviceId': target.deviceId,
                'applicationId': target.applicationId,
                'installationId': 'other-install',
                'spaceId': target.spaceId,
              },
            ],
          ),
          1,
        );
        for (final entry in routes.entries) {
          expect(
            store
                .progress(entry.key, entry.value.targets.single.deviceId)!
                .cancelled,
            entry.key == 'confirmed',
            reason: entry.key,
          );
        }
        expect(
          store.progress('unplanned', target.deviceId)!.cancelled,
          isFalse,
        );
        expect(
          store.progress('ordinary-file', target.deviceId)!.cancelled,
          isFalse,
        );
        expect(await source.readAsBytes(), [1]);
      } finally {
        store.close();
        await root.delete(recursive: true);
      }
    },
    skip: !Platform.isWindows,
  );
  test(
    'persisted exact targets survive catalog absence and can be removed',
    () {
      final a = <String, dynamic>{
        'deviceId': 'a',
        'applicationId': _app,
        'installationId': 'old-a',
        'spaceId': _space,
        'name': 'Old A',
      };
      final b = <String, dynamic>{
        'deviceId': 'b',
        'applicationId': _app,
        'installationId': 'old-b',
        'spaceId': _space,
        'name': 'Old B',
      };
      expect(selectNoteSyncTargets({'old-a'}, [a, b], []), [a]);
      expect(selectNoteSyncTargets({}, [a, b], []), isEmpty);
      expect(() => selectNoteSyncTargets({'new'}, [a], []), throwsStateError);
      expect(
        () => selectNoteSyncTargets({'old-a'}, [a], [
          {...a, 'deviceId': 'changed'},
        ]),
        throwsStateError,
      );
      final fresh = <String, dynamic>{
        'deviceId': 'c',
        'applicationId': _app,
        'installationId': 'new',
        'name': 'New',
      };
      expect(
        selectNoteSyncTargets({'old-a', 'new'}, [a], [
          fresh,
        ]).map((t) => t['installationId']),
        ['old-a', 'new'],
      );
      expect(
        selectNoteSyncTargets({'old-a', 'new'}, [a], [fresh]).last['spaceId'],
        _space,
      );
    },
  );
}
