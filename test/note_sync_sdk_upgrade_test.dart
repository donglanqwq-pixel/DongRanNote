import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/platform/native_sync_sdk.dart';

void main() {
  final legacyPath = File(
    'artifacts/reports/verification/note-sdk103/legacy-sdk151/globalsend_sdk.dll',
  ).absolute.path;
  for (final legacy in <(String, String, int)>[
    ('1.51', legacyPath, 0x10033),
    (
      '1.103',
      File(
        'artifacts/reports/verification/gs-sdk-completion/legacy-sdk103/globalsend_sdk.dll',
      ).absolute.path,
      0x10067,
    ),
    (
      '1.121',
      File('artifacts/reports/verification/sdk124/legacy-sdk121/globalsend_sdk.dll')
          .absolute
          .path,
      0x10079,
    ),
    (
      '1.124',
      File('artifacts/reports/verification/account42/legacy-sdk124/globalsend_sdk.dll')
          .absolute
          .path,
      0x1007c,
    ),
    (
      '1.125',
      File('artifacts/reports/verification/activity43/legacy-sdk125/globalsend_sdk.dll')
          .absolute
          .path,
      0x1007d,
    ),
    (
      '1.126',
      File(
        'artifacts/reports/verification/gs-metadata/legacy-sdk126/globalsend_sdk.dll',
      ).absolute.path,
      0x1007e,
    ),
    (
      '1.128',
      File('build/verification/sdk130/legacy-sdk128/globalsend_sdk.dll')
          .absolute
          .path,
      0x10080,
    ),
    (
      '1.130',
      File('build/verification/sync79/legacy-sdk130/globalsend_sdk.dll')
          .absolute
          .path,
      0x10082,
    ),
    (
      '1.131',
      File(
        'build/verification/dev80/sdk131-snapshot/windows/globalsend_sdk.dll',
      ).absolute.path,
      0x10083,
    ),
    (
      '1.132',
      File(
        'build/verification/dev80/sdk132-snapshot/windows/globalsend_sdk.dll',
      ).absolute.path,
      0x10084,
    ),
    (
      '1.133',
      File(
        'build/verification/dev80/sdk133-snapshot/windows/globalsend_sdk.dll',
      ).absolute.path,
      0x10085,
    ),
  ]) {
    test(
      '1.134 reopens real ${legacy.$1} tasks and holds without retargeting or reenqueuing',
      () async {
        final root = await (await Directory(
          'build/tool-temp',
        ).absolute.create(recursive: true)).createTemp('sdk-upgrade-');
        await Directory('${root.path}/attachments').create();
        final source = await File('${root.path}/original.bin')
            .writeAsBytes([1, 0, 255]);
        final options = NativeBatchOptions(
          databasePath: '${root.path}/provider.sqlite',
          privateAttachmentRoot: '${root.path}/attachments',
          applicationId: 'note-app',
          spaceId: 'library',
          replicaId: 'original-replica',
          maxRecordBytes: 1048576,
          maxAttachmentBytes: 1048576,
        );
        final plan = NativeDispatchPlan(
          instanceId: 'original-center',
          groupId: 'original-group',
          service: 'fileTransfer',
          targets: [
            NativeDispatchTarget(
              deviceId: 'original-device',
              applicationId: 'dev.globalsend.globalsend',
              installationId: 'original-install',
              spaceId: nativeFileInboxSpace,
            ),
          ],
        );
        final files = [
          NativeFileSource(
            fileId: 'export',
            displayName: '原文件.dlnote',
            absolutePath: source.absolute.path,
            byteLength: 3,
          ),
        ];
        final old = GlobalSendNative.open(legacy.$2);
        final current = loadNoteSyncSdk(
          packagedLibraryPath: File(
            'third_party/globalsend_sdk/windows/globalsend_sdk.dll',
          ).absolute.path,
        );
        expect(old.abiVersion, legacy.$3);
        expect(current.abiVersion, 0x10086);
        expect(current.supportsDirectoryRefresh, isTrue);
        expect(current.supportsNearbyDispatch, isTrue);
        expect(current.supportsDispatchEvidence, isTrue);
        expect(current.supportsTransactionPlanning, isTrue);
        var store = old.openBatchStore(options);
        try {
          store.submit(
            batchId: 'legacy-unplanned',
            payload: Uint8List.fromList([1]),
            targets: ['original-device'],
          );
          store.submitFiles(
            requestId: 'note-export_legacy',
            files: files,
            plan: plan,
            expectedSequence: store.fileSequence,
          );
          store.replaceContentHold(
            operationId: 'original-hold',
            ownerId: 'original-head',
            contentIds: ['original-body'],
            expectedRevision: 0,
          );
          final sequence = store.metadataSequence;
          store.close();
          store = current.openBatchStore(options);
          expect(store.metadataSequence, sequence);
          expect(store.dispatchPlan('legacy-unplanned'), isNull);
          expect(
            store.progress('legacy-unplanned', 'original-device')!.stage,
            NativeBatchStage.queued,
          );
          final restored = store.dispatchPlan('note-export_legacy')!;
          expect(restored.instanceId, plan.instanceId);
          expect(restored.groupId, plan.groupId);
          expect(restored.service, 'fileTransfer');
          expect(restored.targets.single.deviceId, 'original-device');
          expect(
            restored.targets.single.applicationId,
            'dev.globalsend.globalsend',
          );
          expect(restored.targets.single.installationId, 'original-install');
          expect(restored.targets.single.spaceId, nativeFileInboxSpace);
          expect(store.contentHold('original-head').contentIds, [
            'original-body',
          ]);
          store.submitFiles(
            requestId: 'note-export_legacy',
            files: files,
            plan: plan,
            expectedSequence: store.fileSequence,
          );
          expect(store.metadataSequence, sequence);
          store.cancel('note-export_legacy');
          store.close();
          store = current.openBatchStore(options);
          expect(
            store.progress('note-export_legacy', 'original-device')!.cancelled,
            isTrue,
          );
          expect(store.contentHold('original-head').contentIds, [
            'original-body',
          ]);
        } finally {
          store.close();
          expect(root.parent.path, Directory('build/tool-temp').absolute.path);
          await root.delete(recursive: true);
        }
      },
      skip: !Platform.isWindows || !File(legacy.$2).existsSync(),
    );
  }
}
