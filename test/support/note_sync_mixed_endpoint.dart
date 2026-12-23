// File-command harness only. Business writes and transport remain production code.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/note_sync_profile.dart';
import 'package:lightweight_notes/platform/note_sync_controller.dart';
import 'package:lightweight_notes/platform/note_sync_host.dart';
import 'package:lightweight_notes/platform/note_sync_profile_store.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/settings_screen.dart';

Future<void> mixedJsonFile(String path, Object? value) async {
  final stage = File('$path.writing');
  await stage.writeAsString(jsonEncode(value), encoding: utf8, flush: true);
  await stage.rename(path);
}

/// Also usable by the Android integration-test entry, with its original owner.
class MixedNoteEndpoint {
  MixedNoteEndpoint({
    required this.tester,
    required this.repository,
    required this.controller,
    required this.config,
    required this.runtimeStatus,
    this.runtimeEnvironment,
  });
  final WidgetTester tester;
  final LibraryRepository repository;
  final NoteSyncController controller;
  final Map<String, dynamic> config;
  final Map<String, dynamic> Function() runtimeStatus;
  final Future<Map<String, dynamic>> Function()? runtimeEnvironment;
  final bootNonce = newId('boot');
  bool closed = false;

  Future<T> io<T>(Future<T> Function() operation) async =>
      (await tester.runAsync(operation)) as T;

  Future<void> waitFor(bool Function() condition, String label) async {
    final until = DateTime.now().add(const Duration(seconds: 60));
    while (!condition()) {
      if (DateTime.now().isAfter(until)) {
        throw StateError('$label timed out: ${controller.failure}');
      }
      await io(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pump(const Duration(milliseconds: 400));
    if (controller.failure != null) throw StateError(controller.failure!);
  }

  Future<void> tap(Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(finder);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  Future<void> mountAndRegister() async {
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: buildNoteTheme(Brightness.light),
        home: config['useProductionHost'] == true
            ? NoteSyncHost(
                repository: repository,
                controllerFactory: (_) => controller,
                child: SettingsScreen(repository: repository),
              )
            : NoteSyncScope(
                controller: controller,
                child: SettingsScreen(repository: repository),
              ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('note-sync-open')),
      250,
    );
    await tap(find.byKey(const ValueKey('note-sync-open')));
    if (!controller.registered && config['independentLogin'] == true) {
      await tap(find.text('扫码登录'));
      await waitFor(
        () => controller.registered && !controller.busy,
        'independent QR login',
      );
    } else if (!controller.registered) {
      // Test-supplied center and CA remain isolated; do not invoke the real
      // installed GS approval entry or enroll against its production session.
      await io(
        () => controller.configure(
          origin: config['origin'] as String,
          prefix: config['prefix'] as String? ?? '/gs',
          mode: NoteSyncEnrollment.newDevice,
          name: config['name'] as String,
          secret: 'sdk-native-center-group',
        ),
      );
      await waitFor(
        () => controller.registered && !controller.busy,
        'isolated SDK fixture enrollment',
      );
    }
  }

  Map<String, Object?> status() => {
    ...runtimeStatus(),
    'registered': controller.registered,
    'deviceId': controller.deviceId,
    'pendingCount': controller.pendingCount,
    'waitingAuthorization': controller.waitingAuthorization,
    'waitingRecovery': controller.waitingRecovery,
    'conflictCount': controller.conflictCount,
    'failure': controller.failure,
    'targets': [
      for (final d in controller.targets)
        {
          'deviceId': d.deviceId,
          'applicationId': d.applicationId,
          'installationId': d.installationId,
          'spaceId': d.spaceId,
        },
    ],
  };

  Future<Object?> command(Map request) async {
    switch (request['op']) {
      case 'exportFile':
        return io(() async {
          final id = request['requestId'] as String;
          final recipient = (await controller.fileRecipients()).singleWhere(
            (r) =>
                r.installationId == request['installationId'] &&
                r.applicationId == noteGlobalSendApplicationId,
          );
          final bytes = await repository.exportBackup();
          await File("${config['controlRoot']}/original.dlbackup")
              .writeAsBytes(bytes, flush: true);
          final admitted = await controller.sendFile(
            requestId: id,
            recipient: recipient,
            bytes: bytes,
            filename: '冬冉笔记导出.dlbackup',
            mimeType: 'application/zip',
          );
          return {'bytes': bytes.length, 'stage': admitted.stage.name};
        });
      case 'fileStatus':
        return io(() async {
          final item = await controller.fileTransfer(
            request['requestId'] as String,
          );
          return {
            'stage': item?.stage.name,
            'recipient': item?.recipient.installationId,
          };
        });
      case 'environment':
        return io(() => runtimeEnvironment!());
      case 'catalog':
        await tap(find.byKey(const ValueKey('note-sync-refresh')));
        await waitFor(() => !controller.busy, 'UI catalog');
        return [
          for (final d in controller.devices)
            {
              'deviceId': d.deviceId,
              'applicationId': d.applicationId,
              'installationId': d.installationId,
              'spaceId': d.spaceId,
              'name': d.name,
              'platform': d.platform,
            },
        ];
      case 'selectApprove':
        final peer = controller.devices.singleWhere(
          (d) => d.installationId == request['installationId'],
        );
        final identity = (
          peer.deviceId,
          peer.applicationId,
          peer.installationId,
          peer.spaceId,
        );
        if (!controller.targets.any(
          (d) => d.installationId == peer.installationId,
        )) {
          await tap(find.byKey(ValueKey(('note-sync-send', identity))));
          await waitFor(() => !controller.busy, 'UI target selection');
        }
        if (!controller.writableInstallations.contains(peer.installationId)) {
          final card = find.byKey(ValueKey(('note-sync-target', identity)));
          await tap(find.descendant(of: card, matching: find.text('允许写入')));
          await tap(find.text('允许写入').last);
          await waitFor(
            () =>
                !controller.busy &&
                controller.writableInstallations.contains(peer.installationId),
            'UI explicit space approval',
          );
        }
        return status();
      case 'synchronize':
        await tap(find.byKey(const ValueKey('note-sync-now')));
        await waitFor(() => !controller.busy, 'UI synchronize');
        return status();
      case 'seed':
        return io(
          () => seedMixedNote(
            repository,
            request['prefix'] as String? ?? 'mixed',
          ),
        );
      case 'rename':
        await io(() async {
          final note = await repository.loadNotebook(
            request['noteId'] as String,
          );
          await repository.saveNotebook(
            note.copyWith(
              title: request['title'] as String,
              updatedAt: DateTime.now().toUtc(),
            ),
          );
        });
        return status();
      case 'inspect':
        return io(() => inspectMixedNote(repository));
      case 'status':
        return status();
      default:
        throw UnsupportedError('Unknown mixed command: ${request['op']}');
    }
  }

  /// A bridge mirrors Android requests/responses without editing their contents.
  Future<void> serve() async {
    final control = config['controlRoot'] as String;
    final profile = (await io(
      () => NoteSyncProfileStore.forProvider(repository.store).read(),
    ))!;
    await io(
      () => mixedJsonFile('$control/ready.json', {
        ...status(),
        'runId': config['runId'],
        'bootNonce': bootNonce,
        'pid': pid,
        'applicationId': NoteSyncProfile.applicationId,
        'installationId': profile.installationId,
        'replicaId': runtimeStatus()['replicaId'],
        'spaceId': 'library',
        'ports': {
          'control': config['controlPort'],
          'attachment': config['attachmentPort'],
        },
      }),
    );
    for (var id = 1; ; id++) {
      final file = File('$control/request-$id.json');
      while (!await io(file.exists)) {
        await io(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump(const Duration(milliseconds: 50));
      }
      final request = jsonDecode(await io(file.readAsString)) as Map;
      var shutdown = false;
      Map<String, Object?> response;
      try {
        if (request['id'] != id) throw StateError('Unexpected command order');
        Object? value;
        if (request['op'] == 'shutdown') {
          await io(() async {
            await controller.close();
            await repository.flushOrThrow();
            await repository.close();
          });
          closed = true;
          shutdown = true;
          value = {'closed': true};
        } else {
          value = await command(request);
        }
        response = {'id': id, 'ok': true, 'value': value};
      } catch (error, stack) {
        response = {
          'id': id,
          'ok': false,
          'error': '$error',
          'stack': '$stack',
        };
      }
      await io(() => mixedJsonFile('$control/response-$id.json', response));
      if (shutdown) {
        await tester.pumpWidget(const SizedBox.shrink());
        return;
      }
    }
  }
}

Future<Map<String, Object?>> seedMixedNote(
  LibraryRepository repository,
  String prefix,
) async {
  final folder = await repository.createFolder('$prefix 同步资料');
  final asset = await repository.putAsset(
    base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jQ1sAAAAASUVORK5CYII=',
    ),
    filename: '$prefix.png',
    mimeType: 'image/png',
  );
  final id = '$prefix-note';
  await repository.saveNotebook(
    Notebook(
      id: id,
      title: '$prefix 原稿',
      folderId: folder.id,
      pages: [
        NotePage(
          id: '$prefix-page',
          objects: [
            NoteObject(
              id: 'ink',
              type: ObjectType.ink,
              points: [
                const InkPoint(
                  1.23456789,
                  2.5,
                  pressure: .7,
                  tilt: .4,
                  orientation: .6,
                  time: 3,
                ),
                const InkPoint(
                  40.125,
                  50.75,
                  pressure: .8,
                  tilt: .5,
                  orientation: .7,
                  time: 8,
                ),
              ],
            ),
            NoteObject(
              id: 'text',
              type: ObjectType.text,
              text: 'Android与Windows完整中文正文',
            ),
            NoteObject(id: 'image', type: ObjectType.image, assetId: asset.id),
          ],
        ),
      ],
    ),
  );
  return {
    'noteId': id,
    'folderId': folder.id,
    'assetId': asset.id,
    'seedVia': 'production-repository-not-handwriting-ui',
  };
}

Future<Map<String, Object?>> inspectMixedNote(
  LibraryRepository repository,
) async {
  final catalog = await repository.captureSyncCatalog();
  final proofKeys =
      (await repository.store.keys())
          .where((k) => k.startsWith('sync/applied-v1/'))
          .toList()
        ..sort();
  return {
    'notes': [
      for (final n in repository.catalogEntries)
        (await repository.loadNotebook(n.id)).toJson(),
    ],
    'folders': repository.folders.map((f) => f.toJson()).toList(),
    'assets': [
      for (final a in catalog.assets.values)
        {
          ...a.toJson(),
          'bytesBase64': base64Encode((await repository.readAsset(a.id))!),
        },
    ],
    'proofCount': proofKeys.length,
    'proofs': [
      for (final key in proofKeys)
        {
          'key': key,
          'value': jsonDecode(utf8.decode((await repository.store.read(key))!)),
        },
    ],
  };
}
