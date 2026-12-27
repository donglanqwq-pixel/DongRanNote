// Control-only fixture using the ordinary controller and native runtime.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/services.dart' show rootBundle;
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/main.dart' show NotesApp;
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/page_block_store.dart';
import 'package:lightweight_notes/platform/storage_io.dart';
import 'package:lightweight_notes/platform/note_sync_controller.dart';
import 'package:lightweight_notes/platform/note_sync_controller_io.dart';
import 'package:lightweight_notes/platform/note_sync_profile_store.dart';
import 'package:lightweight_notes/platform/native_sync_sdk.dart';
import 'package:lightweight_notes/ui/note_binding.dart';

import 'note_sync_window_ui.dart';

Future<void> jsonFile(String path, Object? value) async {
  final stage = File('$path.writing');
  await stage.writeAsString(jsonEncode(value), encoding: utf8, flush: true);
  await stage.rename(path);
}

Future<Uint8List> _fixtureImage() async => Uint8List.sublistView(
  await rootBundle.load('assets/branding/app-icon.png'),
);

Future<Map<String, int>> _readImage(LibraryRepository repo, String id) async {
  final data = await repo.readAsset(id);
  if (data == null || !listEquals(data, await _fixtureImage())) {
    throw StateError('The received image differs from the original');
  }
  final codec = await ui.instantiateImageCodec(data);
  try {
    final frame = await codec.getNextFrame();
    try {
      return {
        'bytes': data.length,
        'width': frame.image.width,
        'height': frame.image.height,
      };
    } finally {
      frame.image.dispose();
    }
  } finally {
    codec.dispose();
  }
}

Future<void> main(List<String> args) async {
  final binding = NoteWidgetsBinding();
  if (!Platform.isWindows || args.length != 1) {
    throw StateError('isolated configuration required');
  }
  final config = jsonDecode(await File(args.single).readAsString()) as Map;
  final allowed = (await Directory(
    'build/verification/note-sync-normal-runtime',
  ).resolveSymbolicLinks()).toLowerCase();
  for (final key in ['dataRoot', 'controlRoot']) {
    final path = (await Directory(
      config[key] as String,
    ).resolveSymbolicLinks()).toLowerCase();
    if (!path.startsWith('$allowed${Platform.pathSeparator}')) {
      throw StateError('outside owned test directory');
    }
  }
  final control = config['controlRoot'] as String;
  final windowUi = config['windowUi'] == true;
  final repository = await LibraryRepository.openCatalog(
    store: await PageBlockStore.open(
      await FileKeyValueStore.open(Directory(config['dataRoot'] as String)),
      snapshots: AutomaticSnapshotPolicy.standard,
    ),
  );
  Map<String, dynamic> runtimeStatus = {};
  final resumeTrace = <Map<String, Object?>>[];
  Future<void> Function()? checkpoint;
  final libraryPath = File(
    'third_party/globalsend_sdk/windows/globalsend_sdk.dll',
  ).absolute.path;
  final controller = WindowsNoteSyncController.forIsolatedTest(
    repository,
    dllPath: libraryPath,
    centerCaPem: Uint8List.fromList(utf8.encode(config['caPem'] as String)),
    bindIp: config['bindIp'] as String?,
    loginTestOrigin: config['origin'] as String,
    onRuntimeStatus: (value) {
      runtimeStatus = value;
      if (config['resumeTest'] != true) return;
      // Observe the ordinary status callback without polling or waking a pump.
      resumeTrace.add({
        'atMs': DateTime.now().millisecondsSinceEpoch,
        for (final key in [
          'localDiscovery',
          'boundEndpoints',
          'dispatchReport',
          'sentCount',
          'receivedCount',
          'routeObservations',
        ])
          key: value[key],
      });
    },
    onCheckpointReady: config['resumeTest'] == true
        ? (action) => checkpoint = action
        : null,
  );
  final ui = NoteSyncWindowUi(binding, controller, Directory(control));
  Map<String, Object?> status() => {
    'registered': controller.registered,
    'deviceId': controller.deviceId,
    'pendingCount': controller.pendingCount,
    'waitingAuthorization': controller.waitingAuthorization,
    'waitingRecovery': controller.waitingRecovery,
    'conflictCount': controller.conflictCount,
    'failure': controller.failure,
    'localDiscovery': runtimeStatus['localDiscovery'],
    'centerState': runtimeStatus['centerState'],
    'dispatchReport': runtimeStatus['dispatchReport'],
    'lastSourceFailure': runtimeStatus['lastSourceFailure'],
    'boundEndpoints': runtimeStatus['boundEndpoints'],
    if (config['resumeTest'] == true) ...{
      'routes': runtimeStatus['routeObservations'],
      'sentCount': runtimeStatus['sentCount'],
      'pendingBatches': [
        for (final row in runtimeStatus['outgoing'] as List? ?? const [])
          row['batchId'],
      ],
    },
    'targets': [
      for (final t in controller.targets)
        {
          'deviceId': t.deviceId,
          'installationId': t.installationId,
          'spaceId': t.spaceId,
        },
    ],
  };
  try {
    final init = Stopwatch()..start();
    await controller.initialize();
    if (const bool.fromEnvironment('NOTE_TRACE_SYNC_START')) {
      debugPrint(
        'NoteFixture init ${init.elapsedMilliseconds}ms '
        'registered=${controller.registered} attached=${runtimeStatus['attached'] == true}',
      );
    }
    if (!controller.registered && !windowUi) {
      if (config['createIdentity'] != true) {
        throw StateError('Expected the original Note installation to reopen');
      }
      // The isolated center completes the normal account approval before
      // returning the challenge. A restart must use that same identity.
      final login = await controller.beginLogin();
      if (login == null || !await controller.pollLogin(login.id)) {
        throw StateError('Test account did not approve this installation');
      }
      await controller.renameDevice(config['name'] as String);
    }
    runApp(
      RepaintBoundary(
        key: ui.boundary,
        child: NoteSyncScope(
          controller: controller,
          child: NotesApp(repository: repository),
        ),
      ),
    );
    await binding.waitUntilFirstFrameRasterized;
    if (config['resumeTest'] == true) ui.traceSemantics();
    if (windowUi) {
      await ui.open();
      if (!controller.registered) {
        await ui.register(config['origin'] as String, config['name'] as String);
      }
      await ui.capture('window-ready');
    }
    final profile = (await NoteSyncProfileStore.forProvider(repository.store)
        .read())!;
    await jsonFile('$control/ready.json', {
      ...status(),
      'pid': pid,
      'applicationId': 'com.donglan.dongrannote',
      'spaceId': 'library',
      'installationId': profile.installationId,
      'abi': loadNoteSyncSdk(packagedLibraryPath: libraryPath).abiVersion,
      'windowUi': windowUi,
    });
    var next = 1;
    while (true) {
      final file = File('$control/request-$next.json');
      if (!await file.exists()) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        continue;
      }
      final request = jsonDecode(await file.readAsString()) as Map;
      if (request['id'] != next) throw StateError('unexpected command order');
      if (const bool.fromEnvironment('NOTE_TRACE_WINDOW_SEMANTICS')) {
        stderr.writeln('NoteAX op: $next ${request['op']}');
      }
      var stopping = false;
      try {
        Object? value;
        switch (request['op']) {
          case 'createUiNote':
            if (!windowUi) throw StateError('visible window required');
            await ui.createNote(request['title'] as String);
            value = <String, dynamic>{};
          case 'openUiNote':
            if (!windowUi) throw StateError('visible window required');
            await ui.openNote(request['title'] as String);
            value = <String, dynamic>{};
          case 'openResumePage':
            value = await ui.openResumePage(
              request['folderId'] as String,
              request['noteId'] as String,
            );
          case 'inspectResumePage':
            value = await ui.readResumePage('after-resume');
          case 'continueResumePage':
            value = await ui.continueResumePage();
          case 'readImage':
            value = await _readImage(repository, request['assetId'] as String);
          case 'seed':
            final folder = await repository.createFolder('同步资料');
            final asset = await repository.putAsset(
              await _fixtureImage(),
              filename: '原图.png',
              mimeType: 'image/png',
            );
            await repository.saveNotebook(
              Notebook(
                id: 'sync-note',
                title: '原稿',
                folderId: folder.id,
                pages: [
                  NotePage(
                    id: 'page',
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
                        position: request['spaceObjects'] == true
                            ? const Offset(120, 92)
                            : Offset.zero,
                        width: request['spaceObjects'] == true ? 260 : 100,
                        text: '完整中文正文',
                      ),
                      NoteObject(
                        id: 'image',
                        type: ObjectType.image,
                        position: request['spaceObjects'] == true
                            ? const Offset(44, 160)
                            : Offset.zero,
                        assetId: asset.id,
                      ),
                    ],
                  ),
                ],
              ),
            );
            await repository.saveNotebook(
              Notebook(
                id: 'independent-note',
                title: '独立原稿',
                pages: [NotePage(id: 'other-page')],
              ),
            );
            value = {
              'noteId': 'sync-note',
              'otherId': 'independent-note',
              'folderId': folder.id,
              'assetId': asset.id,
            };
          case 'edit':
            final id = request['noteId'] as String;
            final note = await repository.loadNotebook(id);
            await repository.saveNotebook(
              note.copyWith(
                title: request['title'] as String,
                updatedAt: DateTime.now().toUtc(),
                pages: request.containsKey('text')
                    ? [
                        for (final page in note.pages)
                          page.copyWith(
                            objects: [
                              for (final object in page.objects)
                                object.id == 'text'
                                    ? object.copyWith(
                                        text: request['text'] as String,
                                      )
                                    : object,
                              if (request['addInk'] == true &&
                                  page.id == 'page')
                                ..._crossStrokes(),
                            ],
                          ),
                      ]
                    : note.pages,
              ),
            );
            value = <String, dynamic>{};
          case 'removeObject':
            final note = await repository.loadNotebook(
              request['noteId'] as String,
            );
            await repository.saveNotebook(
              note.copyWith(
                updatedAt: DateTime.now().toUtc(),
                pages: [
                  for (final page in note.pages)
                    page.copyWith(
                      objects: page.objects
                          .where((o) => o.id != request['objectId'])
                          .toList(),
                    ),
                ],
              ),
            );
            value = <String, dynamic>{};
          case 'createDisposable':
            final folder = await repository.createFolder('删除验收');
            await repository.saveNotebook(
              Notebook(
                id: 'deletion-note',
                title: '删除验收',
                folderId: folder.id,
                pages: [NotePage(id: 'deletion-page')],
              ),
            );
            value = {'noteId': 'deletion-note', 'folderId': folder.id};
          case 'renameFolder':
            await repository.renameFolder(
              request['folderId'] as String,
              request['name'] as String,
            );
            value = <String, dynamic>{};
          case 'trash':
            await repository.trashLibraryItems(
              folderIds: [request['folderId'] as String],
            );
            value = <String, dynamic>{};
          case 'purge':
            await repository.purgeTrashedItems(
              folderIds: [request['folderId'] as String],
            );
            value = <String, dynamic>{};
          case 'catalog':
            if (windowUi) {
              await ui.refresh();
            } else {
              await controller.refresh();
            }
            value = [
              for (final d in controller.devices)
                {
                  'deviceId': d.deviceId,
                  'installationId': d.installationId,
                  'applicationId': d.applicationId,
                  'name': d.name,
                  'platform': d.platform,
                },
            ];
          case 'targets':
            final installations = (request['installations'] as List)
                .cast<String>();
            if (windowUi) {
              await ui.targets(installations);
            } else {
              await controller.setTargets(installations.toSet());
            }
            value = status();
          case 'approve':
            if (windowUi) {
              await ui.approve(request['installationId'] as String);
            } else {
              await controller.approve(request['installationId'] as String);
            }
            value = status();
          case 'status':
            value = status();
          case 'checkpoint':
            if (checkpoint == null) {
              throw StateError('resume acceptance must be explicitly enabled');
            }
            await checkpoint!();
            value = status();
          case 'foregroundAfterSuspension':
            if (config['resumeTest'] != true) {
              throw StateError('resume acceptance must be explicitly enabled');
            }
            final traceStart = resumeTrace.length;
            await controller.foregroundExecutionOpportunity(
              afterSuspension: true,
            );
            value = {
              ...status(),
              'foregroundEndpoints': [
                for (final row in resumeTrace.skip(traceStart))
                  ...?row['boundEndpoints'] as List?,
              ],
            };
          case 'send':
            if (windowUi) {
              await ui.synchronize();
            } else {
              await controller.synchronize();
            }
            value = status();
          case 'capture':
            value = {'path': await ui.capture(request['name'] as String)};
          case 'snapshot':
            final catalog = await repository.captureSyncCatalog();
            value = {
              'notes': [
                for (final n in repository.catalogEntries)
                  (await repository.loadNotebook(n.id)).toJson(),
              ],
              'folders': repository.folders.map((f) => f.toJson()).toList(),
              'assets': catalog.assets.values.map((a) => a.toJson()).toList(),
              'proofCount': (await repository.store.keys())
                  .where((k) => k.startsWith('sync/applied-v1/'))
                  .length,
              'conflictCount': controller.conflictCount,
            };
          case 'stop':
            await controller.close();
            await repository.flushOrThrow();
            await repository.close();
            if (resumeTrace.isNotEmpty) {
              await jsonFile('$control/resume-trace.json', resumeTrace);
            }
            stopping = true;
            value = {};
          default:
            throw UnsupportedError('unknown isolated command');
        }
        await jsonFile('$control/response-$next.json', {
          'id': next,
          'ok': true,
          'value': value,
        });
      } catch (error, stack) {
        if (windowUi) await ui.capture('operation-failed-$next');
        await jsonFile('$control/response-$next.json', {
          'id': next,
          'ok': false,
          'error': '$error',
          'stack': '$stack',
        });
      }
      next++;
      if (stopping) exit(0);
    }
  } catch (error) {
    await jsonFile('$control/ready.json', {'error': '$error'});
    await controller.close();
    await repository.close();
    exit(1);
  }
}

// Two unmistakable new strokes on the original page, not a second notebook.
Iterable<NoteObject> _crossStrokes() sync* {
  for (final (id, from, to) in [
    ('locked-ink-1', 190.0, 278.0),
    ('locked-ink-2', 278.0, 190.0),
  ]) {
    yield NoteObject(
      id: id,
      type: ObjectType.ink,
      color: 0xff7353c5,
      strokeWidth: 5,
      points: [InkPoint(245, from, time: 10), InkPoint(333, to, time: 18)],
    );
  }
}
