// Started only by tool/note_file_delivery_fixture.mts; no production identities.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/page_block_store.dart';
import 'package:lightweight_notes/data/note_sync_profile.dart';
import 'package:lightweight_notes/platform/storage_io.dart';
import 'package:lightweight_notes/platform/native_sync_sdk.dart';
import 'package:lightweight_notes/platform/note_sync_controller.dart';
import 'package:lightweight_notes/platform/note_sync_controller_io.dart';
import 'package:lightweight_notes/platform/note_sync_profile_store.dart';

Future<T> _until<T>(
  String label,
  Future<T> Function() action,
  bool Function(T) accepts,
) async {
  final deadline = DateTime.now().add(const Duration(seconds: 60));
  T? last;
  do {
    final value = await action();
    last = value;
    if (accepts(value)) return value;
    await Future<void>.delayed(const Duration(milliseconds: 100));
  } while (DateTime.now().isBefore(deadline));
  throw StateError('$label timed out: $last');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final configPath = Platform.environment['NOTE_FILE_DELIVERY_CONFIG'];
  test(
    'ordinary export uses real SDK file custody, saved proof and original target on reopen',
    () async {
      final config = jsonDecode(await File(configPath!).readAsString()) as Map;
      final root = config['root'] as String, dll = config['dll'] as String;
      final report = <String, dynamic>{
        'passed': false,
        'fixtureOnly': true,
        'runId': config['runId'],
        'receiverAdapter':
            'public SDK ordinary-file business adapter (not GS UI)',
      };
      final data = await Directory('$root/note-data').create(recursive: true);
      final repository = await LibraryRepository.openCatalog(
        store: await PageBlockStore.open(
          await FileKeyValueStore.open(data),
          snapshots: AutomaticSnapshotPolicy.standard,
        ),
      );
      WindowsNoteSyncController? controller;
      Process? recipientProcess;
      var recipientExited = false;
      final stderr = StringBuffer();
      Map<String, dynamic> status = {};
      final core = GlobalSendNative.open(dll);
      NoteSyncProfile? profile;
      Future<WindowsNoteSyncController> open() async {
        final next = WindowsNoteSyncController.forIsolatedTest(
          repository,
          dllPath: dll,
          loginTestOrigin: config['origin'] as String,
          centerCaPem: Uint8List.fromList(
            utf8.encode(config['caPem'] as String),
          ),
          bindIp: config['bindIp'] as String,
          onRuntimeStatus: (value) => status = value,
        );
        controller = next;
        await next.initialize();
        return next;
      }

      try {
        await repository.createNotebook('普通导出 · 原始笔记');
        final payload = await repository.exportBackup();
        expect(payload, isNotEmpty);
        await File('$root/original.dlbackup')
            .writeAsBytes(payload, flush: true);
        var sender = await open();
        final login = (await sender.beginLogin())!;
        expect(await sender.pollLogin(login.id), isTrue);
        profile = (await NoteSyncProfileStore.forProvider(repository.store)
            .read())!;
        await File('$root/note-test-identity.json').writeAsString(
          jsonEncode({
            'applicationId': NoteSyncProfile.applicationId,
            'installationId': profile.installationId,
          }),
        );
        final recipient = await Process.start(config['dart'] as String, [
          '--packages=${File('.dart_tool/package_config.json').absolute.path}',
          File('tool/note_file_delivery_host.dart').absolute.path,
          config['receiverConfig'] as String,
        ]);
        recipientProcess = recipient;
        recipient.stderr.transform(utf8.decoder).listen(stderr.write);
        final replies = StreamIterator(
          recipient.stdout
              .transform(utf8.decoder)
              .transform(const LineSplitter()),
        );
        Future<Map<String, dynamic>> read() async {
          if (!await replies.moveNext().timeout(const Duration(seconds: 30))) {
            throw StateError('Recipient exited: $stderr');
          }
          final value = Map<String, dynamic>.from(
            jsonDecode(replies.current) as Map,
          );
          if (value['ok'] != true) throw StateError('Recipient: $value');
          return value;
        }

        Future<Map<String, dynamic>> ask(
          String op, [
          Map<String, dynamic> fields = const {},
        ]) async {
          recipient.stdin.writeln(jsonEncode({'op': op, ...fields}));
          return read();
        }

        final ready = await read();
        final source = {
          'deviceId': sender.deviceId,
          'applicationId': NoteSyncProfile.applicationId,
          'installationId': profile.installationId,
        };
        await ask('publish', source);
        final choices = await sender.fileRecipients();
        final selected = choices.singleWhere(
          (r) => r.installationId == ready['installationId'],
        );
        expect(selected.applicationId, 'test.dongrannote.independentreceiver');
        expect(selected.deviceId, ready['deviceId']);
        expect(choices.any((r) => r.deviceId == sender.deviceId), isFalse);
        // A stale menu must not address another app on the source device.
        final local = NoteFileRecipient(
          deviceId: sender.deviceId!,
          name: selected.name,
          platform: selected.platform,
          applicationId: noteGlobalSendApplicationId,
          installationId: 'local-gs',
        );
        await expectLater(sender.sendFile(
          requestId: 'note-export_local',
          recipient: local,
          bytes: payload,
          filename: 'local.dlbackup',
          mimeType: 'application/zip',
        ), throwsStateError);
        expect(await sender.fileTransfers(), isEmpty);
        await ask('start');
        const filename = '原稿（普通导出）完整名称.dlbackup';
        final id = 'note-export_${config['runId']}';
        final timings = <String, dynamic>{};
        report['timingsMs'] = timings;
        void mark(String key) =>
            timings[key] = DateTime.now().millisecondsSinceEpoch;
        mark('send');
        final admitted = await sender.sendFile(
          requestId: id,
          recipient: selected,
          bytes: payload,
          filename: filename,
          mimeType: 'application/zip',
        );
        mark('admitted');
        expect(admitted.stage, NoteFileDeliveryStage.queued);
        final blocked = await _until(
          'authorization status for original request',
          () => sender.fileTransfer(id),
          (row) => row?.activity == '等待接收端授权',
        );
        expect(blocked!.stage, NoteFileDeliveryStage.queued);
        expect((await ask('status'))['pending'], isEmpty);
        print('same-device submission rejected; waiting for recipient authorization');
        expect(await File('${NoteSyncProfileStore.forProvider(repository.store).directory.path}/journal.sqlite').exists(), isFalse);
        expect((await ask('status'))['saved'], isEmpty);
        report['queuedIsNotSaved'] = true;
        print('file admission queued; draining original sender');
        mark('closing');
        await sender.close();
        mark('closed');
        controller = null;

        final sdkRoot = NoteSyncProfileStore.forProvider(repository.store)
            .directory
            .path;
        final db = '$sdkRoot/file-delivery-v1/journal.sqlite';
        final store = core.openBatchStore(
          NativeBatchOptions(
            databasePath: db,
            privateAttachmentRoot: '$sdkRoot/file-delivery-v1/attachments',
            applicationId: NoteSyncProfile.applicationId,
            spaceId: 'library',
            replicaId: status['replicaId'] as String,
            maxRecordBytes: 256 * 1024 * 1024,
            maxAttachmentBytes: 256 * 1024 * 1024,
          ),
        );
        try {
          final plan = store.dispatchPlan(id)!;
          expect(plan.service, 'fileTransfer');
          expect(plan.targets, hasLength(1));
          final target = plan.targets.single;
          expect(target.deviceId, selected.deviceId);
          expect(target.applicationId, selected.applicationId);
          expect(target.installationId, selected.installationId);
          expect(target.spaceId, nativeFileInboxSpace);
          expect(store.applicationReceipt(id, selected.deviceId), isNull);
          expect(
            store
                .recoveryOutbound(
                  throughSequence: store.metadataSequence,
                  pendingOnly: false,
                )
                .entries
                .any((row) => row.batchId == id),
            isTrue,
          );
          report['sourceStore'] = {
            'path': db,
            'spaceId': 'library',
            'service': plan.service,
            'targetDevice': target.deviceId,
            'targetApplication': target.applicationId,
            'targetInstallation': target.installationId,
            'targetSpace': target.spaceId,
          };
        } finally {
          store.close();
        }
        sender = await open();
        mark('reopened');
        expect(sender.deviceId, source['deviceId']);
        expect(
          (await NoteSyncProfileStore.forProvider(
            repository.store,
          ).read())!.installationId,
          profile.installationId,
        );
        final recovered = (await sender.fileTransfer(id))!;
        expect(recovered.recipient.key, selected.key);
        expect(recovered.stage, isNot(NoteFileDeliveryStage.saved));
        print('original sender reopened without saved proof');
        await ask('stop');
        await ask('approve', {
          ...source,
          'expiresAtMs':
              (status['centerState'] as Map)['credentialExpiresAtMs'],
        });
        await ask('start');
        await sender.refresh();
        report['authorizationRecoveredWithoutResubmission'] = true;
        await _until(
          'durable ordinary RECEIVE',
          () => ask('status'),
          (s) => (s['pending'] as List).contains(id),
        );
        await ask('stop');
        final received = await sender.fileTransfer(id);
        expect(received!.stage, isNot(NoteFileDeliveryStage.saved));
        expect((await ask('status'))['saved'], isEmpty);
        report['receivedIsNotSaved'] = true;
        print('durable RECEIVE has no saved proof; publishing ordinary file');
        final saved = await ask('save', {'requestId': id});
        final destination = saved['path'] as String;
        expect(
          await File('$destination/$filename').readAsBytes(),
          orderedEquals(payload),
        );
        final receipt = jsonDecode(
          await File('$destination/receipt.json').readAsString(),
        ) as Map;
        expect(receipt['receipt'], 'saved:v1');
        expect(receipt['batchId'], id);
        expect((receipt['files'] as List).single['name'], filename);
        expect(saved['alreadyConfirmed'], false);
        expect((await ask('reopen'))['recoveredSavedProofs'], 1);
        await ask('start');
        print('ordinary business proof published; receiver reopened');
        await _until(
          'source reads original saved:v1',
          () => sender.fileTransfer(id),
          (row) => row?.stage == NoteFileDeliveryStage.saved,
        );
        await sender.close();
        controller = null;
        sender = await open();
        final terminal = (await sender.fileTransfer(id))!;
        expect(terminal.stage, NoteFileDeliveryStage.saved);
        expect(terminal.recipient.key, selected.key);
        expect(
          (await sender.fileTransfers()).where((row) => row.requestId == id),
          hasLength(1),
        );
        await Future<void>.delayed(const Duration(milliseconds: 1000));
        final finalStatus = await ask('status');
        timings['downloads'] = finalStatus['downloads'];
        expect(finalStatus['saved'], hasLength(1));
        expect(finalStatus['errors'], isEmpty);
        expect(
          await File('$destination/$filename').readAsBytes(),
          orderedEquals(payload),
        );
        final cancelId = 'note-export_cancel_${config['runId']}';
        await sender.sendFile(
          requestId: cancelId,
          recipient: selected,
          bytes: payload,
          filename: 'cancelled.dlbackup',
          mimeType: 'application/zip',
        );
        await sender.cancelFileTransfer(cancelId);
        expect(
          (await sender.fileTransfer(cancelId))!.stage,
          NoteFileDeliveryStage.cancelled,
        );
        await sender.close();
        controller = null;
        sender = await open();
        expect(
          (await sender.fileTransfer(cancelId))!.stage,
          NoteFileDeliveryStage.cancelled,
        );
        await Future<void>.delayed(const Duration(milliseconds: 1000));
        expect((await ask('status'))['saved'], hasLength(1));
        await ask('exit');
        await recipient.stdin.close();
        expect(
          await recipient.exitCode.timeout(const Duration(seconds: 15)),
          0,
          reason: '$stderr',
        );
        recipientExited = true;
        report.addAll({
          'passed': true,
          'bytes': payload.length,
          'filename': filename,
          'receiverOrdinaryDirectory': destination,
          'receiverNoNoteRepository': true,
          'senderCloseReopenOriginalTarget': true,
          'businessSaveBeforeConfirmRecovered': true,
          'sourceSavedProofAfterReopen': true,
          'savedCopies': 1,
          'originalIdCancellationAfterReopen': true,
          'largeDirectOver32MiB': 'not run',
        });
      } catch (error, stack) {
        report['lastRuntimeStatus'] = status;
        report['error'] = '$error';
        report['stack'] = '$stack';
        report['recipientStderr'] = '$stderr';
        rethrow;
      } finally {
        try {
          await controller?.close();
        } finally {
          if (recipientProcess != null && !recipientExited) {
            recipientProcess.kill();
            await recipientProcess.exitCode;
          }
          await repository.close();
          profile ??= await NoteSyncProfileStore.atSdkRoot(
            '${data.path}/sync-sdk-v1/com.donglan.dongrannote',
          ).read();
          if (profile != null) {
            final key = core.openKeyStoreIdentity(
              applicationId: NoteSyncProfile.applicationId,
              installationId: profile.installationId,
            );
            try {
              key.delete();
            } finally {
              key.close();
            }
          }
          await File('$root/result.json').writeAsString(
            const JsonEncoder.withIndent('  ').convert(report),
            flush: true,
          );
        }
      }
    },
    skip: configPath == null || !Platform.isWindows,
    timeout: const Timeout(Duration(minutes: 6)),
  );
}
