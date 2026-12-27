// File-command harness only. Business writes and transport remain production code.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:globalsend_native/globalsend_native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/note_sync_profile.dart';
import 'package:lightweight_notes/platform/note_sync_controller.dart';
import 'package:lightweight_notes/platform/note_sync_host.dart';
import 'package:lightweight_notes/platform/note_sync_profile_store.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/settings_screen.dart';
import 'package:lightweight_notes/ui/library_screen.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';
import 'package:lightweight_notes/ui/input_tool_button.dart';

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
    this.setDevicePointerEvents,
  });
  final WidgetTester tester;
  final LibraryRepository repository;
  final NoteSyncController controller;
  final Map<String, dynamic> config;
  final Map<String, dynamic> Function() runtimeStatus;
  final Future<Map<String, dynamic>> Function()? runtimeEnvironment;
  final Map<String, Object?> Function(bool)? setDevicePointerEvents;
  final bootNonce = newId('boot');
  final navigator = GlobalKey<NavigatorState>();
  bool closed = false;

  Future<T> io<T>(Future<T> Function() operation) async =>
      (await tester.runAsync(operation)) as T;

  Future<void> waitFor(bool Function() condition, String label) async {
    final until = DateTime.now().add(const Duration(seconds: 60));
    while (!condition()) {
      if (DateTime.now().isAfter(until)) {
        throw StateError('$label timed out: ${status()}');
      }
      await io(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pump(const Duration(milliseconds: 400));
    if (controller.failure != null) throw StateError(controller.failure!);
  }

  Future<void> tap(Finder finder) async {
    await tester.ensureVisible(finder);
    await waitFor(() {
      if (finder.evaluate().length != 1) return false;
      final widgets = [
        finder.evaluate().single.widget,
        ...find
            .ancestor(
              of: finder,
              matching: find.byWidgetPredicate(
                (w) =>
                    w is ButtonStyleButton ||
                    w is IconButton ||
                    w is SwitchListTile,
              ),
            )
            .evaluate()
            .map((e) => e.widget),
      ];
      return widgets.every(
            (w) => switch (w) {
              ButtonStyleButton() => w.onPressed != null,
              IconButton() => w.onPressed != null,
              SwitchListTile() => w.onChanged != null,
              _ => true,
            },
          ) &&
          finder.hitTestable().evaluate().isNotEmpty;
    }, 'enabled visible UI control');
    await tester.tap(finder);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  Future<void> mountAndRegister() async {
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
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
    if (config['independentLogin'] != true ||
        Uri.parse(config['loginTestOrigin'] as String).host != '127.0.0.1') {
      throw StateError(
        'Mixed fixture requires isolated loopback account login',
      );
    }
    if (!controller.registered) {
      await tap(find.text('扫码登录'));
      await waitFor(
        () => controller.registered && !controller.busy,
        'independent QR login',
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
    'uiErrors': [
      for (final e
          in find
              .descendant(
                of: find.byKey(const ValueKey('note-sync-error-presence')),
                matching: find.byType(Text),
              )
              .evaluate())
        if ((e.widget as Text).data case final String text) text,
    ],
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
      case 'gestureGeometry':
      case 'deviceInput':
        if (!Platform.isAndroid || setDevicePointerEvents == null) {
          throw StateError(
            'Device gestures are only enabled in the Android test entry',
          );
        }
        Map<String, Object?>? inputObservation =
            request['op'] == 'deviceInput' && request['enabled'] != true
            ? setDevicePointerEvents!(false)
            : null;
        // Cleanup remains available if navigation removed the original canvas.
        if (request['op'] == 'deviceInput' &&
            request['enabled'] != true &&
            (find.byType(NoteCanvas).evaluate().isEmpty ||
                find.byKey(const ValueKey('toolbar-drag-handle')).evaluate().isEmpty)) {
          return {'deviceInputObservation': inputObservation};
        }
        final canvasFinder = find.byType(NoteCanvas).first;
        final handle = find.byKey(const ValueKey('toolbar-drag-handle'));
        final canvasRect = tester.getRect(canvasFinder);
        final center = tester.getCenter(handle);
        final dpr = tester.view.devicePixelRatio;
        final canvasState = tester.state<NoteCanvasState>(canvasFinder);
        final contentBottom =
            tester.getTopLeft(canvasFinder) +
            canvasState.pageToScreen(const Offset(0, 600));
        if (request['op'] == 'deviceInput' && request['enabled'] == true) {
          inputObservation = setDevicePointerEvents!(true);
        }
        return {
          'handlePhysical': [center.dx * dpr, center.dy * dpr],
          'canvasPhysical': [
            canvasRect.left * dpr,
            canvasRect.top * dpr,
            canvasRect.right * dpr,
            canvasRect.bottom * dpr,
          ],
          'devicePixelRatio': dpr,
          'sixObjectBottomPhysical': contentBottom.dy * dpr,
          'deviceInputObservation': ?inputObservation,
        };
      case 'writeUiStroke':
        if (!Platform.isAndroid || setDevicePointerEvents == null) {
          throw StateError('Stylus fixture is Android-only');
        }
        setDevicePointerEvents!(false);
        final pen = find.byTooltip('书写笔');
        await tester.ensureVisible(pen);
        final penButton = tester.widget<InputToolButton>(
          find.widgetWithText(InputToolButton, '书写笔').evaluate().isNotEmpty
              ? find.widgetWithText(InputToolButton, '书写笔')
              : find.byWidgetPredicate(
                  (w) => w is InputToolButton && w.label == '书写笔',
                ),
        );
        if (penButton.propertiesActive) {
          throw StateError(
            'Close existing pen properties before gesture acceptance',
          );
        }
        if (!penButton.pencilSelected) {
          final select = await tester.startGesture(
            tester.getCenter(pen),
            kind: ui.PointerDeviceKind.stylus,
          );
          await select.up();
          await tester.pump(const Duration(milliseconds: 300));
        }
        final finder = find.byType(NoteCanvas).first;
        final canvas = tester.widget<NoteCanvas>(finder);
        final before = {
          for (final o in canvas.editor.page.objects)
            o.id: jsonEncode(o.toJson()),
        };
        if (before.length != 5) {
          throw StateError('Complete lifecycle five-object page required');
        }
        final state = tester.state<NoteCanvasState>(finder);
        final origin = tester.getTopLeft(finder);
        final points = [
          for (var i = 0; i < 9; i++)
            origin + state.pageToScreen(Offset(280 + i * 7, 540 + i * 3)),
        ];
        if (points.any(
          (p) => !tester.getRect(finder).deflate(12).contains(p),
        )) {
          throw StateError('Stroke is outside the visible original page');
        }
        final gesture = await tester.startGesture(
          points.first,
          kind: ui.PointerDeviceKind.stylus,
        );
        try {
          for (final point in points.skip(1)) {
            await gesture.moveTo(point);
            await tester.pump(const Duration(milliseconds: 20));
          }
        } finally {
          await gesture.up();
        }
        await waitFor(
          () => canvas.editor.page.objects.length == 6,
          'real canvas stroke committed',
        );
        for (final o in canvas.editor.page.objects.where(
          (o) => before.containsKey(o.id),
        )) {
          if (jsonEncode(o.toJson()) != before[o.id]) {
            throw StateError('Gesture changed an original object');
          }
        }
        final added = canvas.editor.page.objects.singleWhere(
          (o) => !before.containsKey(o.id),
        );
        if (added.type != ObjectType.ink || added.points.length < 2) {
          throw StateError('No real ink geometry');
        }
        return {
          'input': 'WidgetTester stylus PointerEvents through NoteCanvas',
          'added': added.toJson(),
          'page': await command({'op': 'readPage'}),
        };
      case 'openNote':
        // Enter through the actual library card, not a constructed editor.
        navigator.currentState!.popUntil((route) => route.isFirst);
        unawaited(
          navigator.currentState!.push<void>(
            MaterialPageRoute(
              builder: (_) => NoteSyncScope(
                controller: controller,
                child: LibraryScreen(repository: repository),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final note = await io(
          () => repository.loadNotebook(request['noteId'] as String),
        );
        if (find.text(note.title).evaluate().isEmpty && note.folderId != null) {
          final folder = repository.folders.singleWhere(
            (f) => f.id == note.folderId,
          );
          await tap(find.text(folder.name).last);
        }
        await tap(find.text(note.title).last);
        await waitFor(
          () => find.byType(NoteCanvas).evaluate().isNotEmpty,
          'library card opens original page',
        );
        return command({'op': 'readPage'});
      case 'readPage':
        final canvas = tester.widget<NoteCanvas>(find.byType(NoteCanvas).first);
        final images = await io(() async {
          final original = Uint8List.sublistView(
            await rootBundle.load('assets/branding/app-icon.png'),
          );
          final evidence = <Map<String, Object?>>[];
          for (final object in canvas.editor.page.objects.where(
            (o) => o.type == ObjectType.image,
          )) {
            final bytes = await repository.readAsset(object.assetId!);
            if (bytes == null || !listEquals(bytes, original)) {
              throw StateError(
                'Rendered page PNG differs from the packaged original',
              );
            }
            final codec = await ui.instantiateImageCodec(bytes);
            try {
              final frame = await codec.getNextFrame();
              try {
                evidence.add({
                  'objectId': object.id,
                  'assetId': object.assetId,
                  'width': frame.image.width,
                  'height': frame.image.height,
                  'bytesBase64': base64Encode(bytes),
                  'originalBytesMatch': true,
                });
              } finally {
                frame.image.dispose();
              }
            } finally {
              codec.dispose();
            }
          }
          return evidence;
        });
        return {
          'notebook': canvas.editor.notebook.toJson(),
          'pageId': canvas.editor.page.id,
          'via': 'rendered-NoteCanvas-original-editor',
          'images': images,
        };
      case 'closeNote':
        if (find.byType(NoteCanvas).evaluate().isNotEmpty) {
          await tester.binding.handlePopRoute();
          await waitFor(
            () => find.byType(NoteCanvas).evaluate().isEmpty,
            'system back leaves editor after saving',
          );
        }
        navigator.currentState!.popUntil((route) => route.isFirst);
        await tester.pumpAndSettle();
        return status();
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
      case 'allowMobile':
        if (!Platform.isAndroid) {
          throw StateError('Mobile policy is Android test-package only');
        }
        final row = find.widgetWithText(SwitchListTile, '使用移动数据自动同步');
        await tester.ensureVisible(row);
        if (!tester.widget<SwitchListTile>(row).value) {
          await tap(row);
          await waitFor(
            () => tester.widget<SwitchListTile>(row).value,
            'mobile preference saved through UI',
          );
        }
        return status();
      case 'listenerReady':
        await waitFor(
          () =>
              runtimeStatus()['runtimeReady'] == true &&
              (runtimeStatus()['boundEndpoints'] as List? ?? []).isNotEmpty,
          'original listener ready',
        );
        return status();
      case 'selectTarget':
      case 'approveTarget':
        final peer = controller.devices.singleWhere(
          (d) => d.installationId == request['installationId'],
        );
        final identity = (
          peer.deviceId,
          peer.applicationId,
          peer.installationId,
          peer.spaceId,
        );
        if (request['op'] == 'selectTarget' &&
            !controller.targets.any(
              (d) => d.installationId == peer.installationId,
            )) {
          await tap(find.byKey(ValueKey(('note-sync-send', identity))));
          await waitFor(
            () =>
                !controller.busy &&
                controller.targets.any(
                  (d) => d.installationId == peer.installationId,
                ),
            'UI target selection',
          );
        }
        if (request['op'] == 'approveTarget' &&
            !controller.writableInstallations.contains(peer.installationId)) {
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
      case 'revise':
        await io(() async {
          final note = await repository.loadNotebook(
            request['noteId'] as String,
          );
          await repository.saveNotebook(
            note.copyWith(
              title: request['title'] as String,
              updatedAt: DateTime.now().toUtc(),
              pages: [
                note.pages.first.copyWith(
                  objects: [
                    ...note.pages.first.objects,
                    NoteObject(
                      id: request['objectId'] as String,
                      type: ObjectType.text,
                      position: Offset(
                        44,
                        request['objectId'] == 'home-edit' ? 224 : 284,
                      ),
                      width: 507,
                      height: 48,
                      fontSize: 22,
                      text: request['text'] as String,
                    ),
                  ],
                ),
                ...note.pages.skip(1),
              ],
            ),
          );
        });
        return status();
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
    final abi = GlobalSendNative.open(
      config['sdk'] as String? ?? 'libglobalsend_sdk.so',
    ).abiVersion;
    if (abi != 0x00010086) {
      throw StateError('Mixed acceptance requires actual SDK ABI 1.134: $abi');
    }
    final profile = (await io(
      () => NoteSyncProfileStore.forProvider(repository.store).read(),
    ))!;
    await io(
      () => mixedJsonFile('$control/ready.json', {
        ...status(),
        'runId': config['runId'],
        'sdkAbi': abi,
        'bootNonce': bootNonce,
        'pid': pid,
        'applicationId': NoteSyncProfile.applicationId,
        'platform': Platform.operatingSystem,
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
          'status': status(),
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
    Uint8List.sublistView(
      await rootBundle.load('assets/branding/app-icon.png'),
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
              position: const Offset(44, 154),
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
              position: const Offset(44, 92),
              width: 507,
              height: 48,
              fontSize: 22,
              text: 'Android与Windows完整中文正文',
            ),
            NoteObject(
              id: 'image',
              type: ObjectType.image,
              assetId: asset.id,
              position: const Offset(44, 352),
              width: 144,
              height: 144,
            ),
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
