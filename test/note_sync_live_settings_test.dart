// Opt-in real SDK acceptance. It renders in flutter_tester without creating a
// desktop window, using only the isolated HTTPS center and paths from the tool.
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/page_block_store.dart';
import 'package:lightweight_notes/platform/native_sync_sdk.dart';
import 'package:lightweight_notes/platform/note_sync_controller.dart';
import 'package:lightweight_notes/platform/note_sync_profile_store.dart';
import 'package:lightweight_notes/platform/note_sync_runtime_identity.dart';
import 'package:lightweight_notes/ui/note_sync_status.dart'
    show noteSyncRelayStatus;
import 'package:lightweight_notes/platform/note_sync_controller_io.dart';
import 'package:lightweight_notes/platform/storage_io.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/library_screen.dart';
import 'package:lightweight_notes/ui/note_screenshot.dart';
import 'package:lightweight_notes/ui/settings_screen.dart';

import 'support/font_fixtures.dart';

void main() {
  final configPath = Platform.environment['NOTE_SYNC_LIVE_CONFIG'];
  if (configPath != null) {
    LiveTestWidgetsFlutterBinding().framePolicy =
        LiveTestWidgetsFlutterBindingFramePolicy.onlyPumps;
  }
  testWidgets(
    'isolated enrollment then real settings select approve and synchronize',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final config = (await tester.runAsync(
        () async => jsonDecode(await File(configPath!).readAsString()) as Map,
      ))!;
      final root = Directory(config['root'] as String).absolute;
      final visualRoot = Directory(
        'artifacts/reports/verification/dev80/sdk132/visual/live-${root.uri.pathSegments.where((part) => part.isNotEmpty).last}',
      );
      final paths = (await tester.runAsync(
        () => Future.wait([
          root.resolveSymbolicLinks(),
          Directory('build/verification/note-sync-normal-runtime')
              .resolveSymbolicLinks(),
        ]),
      ))!;
      expect(
        paths.first.toLowerCase().startsWith(
          '${paths.last.toLowerCase()}${Platform.pathSeparator}',
        ),
        isTrue,
      );
      tester.view.physicalSize = const Size(1120, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      late LibraryRepository aRepo, bRepo;
      late WindowsNoteSyncController a, b;
      Map<String, dynamic> bStatus = {}, aStatus = {};
      var reportedDisconnect = false;
      final relayTrace = <String>[];
      var tracingRelay = false;
      late WindowsNoteSyncController Function(LibraryRepository) reopen;
      await tester.runAsync(() async {
        Future<LibraryRepository> open(String name) async =>
            LibraryRepository.openCatalog(
              store: await PageBlockStore.open(
                await FileKeyValueStore.open(
                  Directory('${root.path}/$name/data'),
                ),
              ),
            );
        aRepo = await open('a');
        bRepo = await open('b');
        WindowsNoteSyncController controller(LibraryRepository repo) =>
            WindowsNoteSyncController.forIsolatedTest(
              repo,
              dllPath: config['sdk'] as String,
              centerCaPem: Uint8List.fromList(
                utf8.encode(config['caPem'] as String),
              ),
              bindIp: config['bindIp'] as String,
              onRuntimeStatus: (status) {
                if (identical(repo, bRepo)) {
                  bStatus = status;
                  reportedDisconnect |=
                      (status['lastError'] as String?)?.contains('重新连接') ==
                      true;
                }
                if (identical(repo, aRepo)) {
                  aStatus = status;
                  if (tracingRelay) {
                    final next =
                        'batch=${status['relayDestination']?['sequence']} '
                        'recovery=${status['waitingRecovery']} '
                        'dispatch=${status['dispatchReport']}';
                    if (relayTrace.isEmpty || relayTrace.last != next) {
                      relayTrace.add(next);
                    }
                  }
                }
              },
              loginTestOrigin: config['origin'] as String,
            );
        reopen = controller;
        a = controller(aRepo);
        b = controller(bRepo);
        await a.initialize();
        await b.initialize();
        await (FontLoader('sans-serif')
              ..addFont(loadFontFixture('assets/fonts/NotoSansSC-Regular.ttf')))
            .load();
        await (FontLoader('packages/lucide_icons_flutter/Lucide')..addFont(
              rootBundle.load(
                'packages/lucide_icons_flutter/assets/lucide.ttf',
              ),
            ))
            .load();
      });
      addTearDown(() async {
        await tester.runAsync(() async {
          await a.close();
          await b.close();
          await aRepo.close();
          await bRepo.close();
        });
        a.dispose();
        b.dispose();
      });
      Future<void> waitFor(bool Function() condition, String label) async {
        final deadline = DateTime.now().add(const Duration(seconds: 30));
        while (!condition()) {
          if (DateTime.now().isAfter(deadline)) {
            fail(
              '$label; A=${a.failure} B=${b.failure}; active=${a.pendingCount}/${b.pendingCount}; in=${a.incomingCount}/${b.incomingCount}; A driver=${aStatus['dispatchReport']} B driver=${bStatus['dispatchReport']}'
              '${tracingRelay ? '\n${relayTrace.join('\n')}' : ''}',
            );
          }
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 50)),
          );
          await tester.pump(const Duration(milliseconds: 50));
        }
        await tester.pump(const Duration(milliseconds: 500));
        debugPrint('Live sync check: $label');
      }

      final boundary = GlobalKey();
      Future<void> openSettings() async {
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildNoteTheme(Brightness.light),
              home: NoteSyncScope(
                controller: a,
                child: SettingsScreen(repository: aRepo),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(
          find.byKey(const ValueKey('note-sync-open')),
          300,
        );
        await tester.tap(find.byKey(const ValueKey('note-sync-open')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('note-sync-back')), findsOneWidget);
      }

      await openSettings();
      // Only the loopback fixture account approves these PKCE requests.
      Future<void> login(WindowsNoteSyncController target) async {
        final request = (await target.beginLogin())!;
        expect(await target.pollLogin(request.id), isTrue);
      }

      await tester.runAsync(() => login(a));
      expect(a.failure, isNull);
      await tester.pumpAndSettle();
      await tester.runAsync(() => login(b));
      await waitFor(() => a.registered && !a.busy, 'isolated SDK enrollment');
      await tester.tap(find.byKey(const ValueKey('note-sync-refresh')));
      await waitFor(() => !a.busy && a.devices.isNotEmpty, 'live roster');
      final peer = a.devices.single;
      expect(find.text(peer.name), findsOneWidget);
      expect(find.text('使用移动数据自动同步'), findsNothing);
      expect(find.text('本机：${a.deviceName}'), findsOneWidget);
      expect(find.textContaining('#'), findsNothing);
      final peerIdentity = (
        peer.deviceId,
        peer.applicationId,
        peer.installationId,
        peer.spaceId,
      );
      final sendControl = find.byKey(
        ValueKey(('note-sync-send', peerIdentity)),
      );
      await tester.ensureVisible(sendControl);
      await tester.runAsync(() => aRepo.createNotebook('选择目标前已有笔记'));
      await tester.tap(sendControl);
      await waitFor(
        () => !a.busy && a.targets.isNotEmpty,
        'UI target selection',
      );
      expect(a.targets.single.installationId, peer.installationId);
      expect(a.writableInstallations, isEmpty);
      final deviceLabel = tester.getRect(
        find.descendant(
          of: find.byKey(ValueKey(('note-sync-target', peerIdentity))),
          matching: find.text(peer.name),
        ),
      );
      final sendLabel = tester.getRect(find.text('发送到此设备'));
      expect(sendLabel.left, greaterThan(deviceLabel.right));
      expect((sendLabel.center.dy - deviceLabel.center.dy).abs(), lessThan(8));
      final check = tester.getRect(
        find.descendant(of: sendControl, matching: find.byType(Checkbox)),
      );
      expect(sendLabel.left - check.right, inInclusiveRange(0, 8));
      final peerBox = tester.getRect(
        find
            .descendant(
              of: find.byKey(ValueKey(('note-sync-target', peerIdentity))),
              matching: find.byType(DecoratedBox),
            )
            .first,
      );
      expect(
        peerBox.right - tester.getRect(sendControl).right,
        inInclusiveRange(10, 16),
      );
      final permissionButton = tester.getRect(
        find.widgetWithText(OutlinedButton, '允许写入'),
      );
      expect(permissionButton.height, greaterThanOrEqualTo(44));
      expect(tester.getSize(sendControl).height, greaterThanOrEqualTo(44));
      expect(peerBox.right - permissionButton.right, inInclusiveRange(10, 16));
      expect(
        peerBox.bottom - permissionButton.bottom,
        inInclusiveRange(10, 16),
      );
      final info = find.byTooltip('连接信息');
      final refresh = find.byKey(const ValueKey('note-sync-refresh'));
      expect(
        tester.getRect(info).right,
        lessThanOrEqualTo(tester.getRect(refresh).left),
      );
      expect(find.text('连接信息'), findsNothing);
      await tester.tap(info);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text(config['origin'] as String), findsOneWidget);
      expect(find.textContaining(a.deviceId!), findsOneWidget);
      await tester.tap(find.text('关闭').last);
      await tester.pumpAndSettle();
      expect(find.text(config['origin'] as String), findsNothing);
      await tester.runAsync(() async {
        await b.refresh();
        await b.setTargets({b.devices.single.installationId});
        await b.approve(b.devices.single.installationId);
      });
      Future<void> capture(String name) async {
        expect(tester.takeException(), isNull);
        await tester.runAsync(() async {
          final rendered =
              await (boundary.currentContext!.findRenderObject()!
                      as RenderRepaintBoundary)
                  .toImage(pixelRatio: 1);
          try {
            final bytes = (await rendered.toByteData(
              format: ui.ImageByteFormat.png,
            ))!;
            final file = File('${visualRoot.path}/$name.jpg');
            await file.parent.create(recursive: true);
            await file.writeAsBytes(
              image.encodeJpg(
                image.decodePng(bytes.buffer.asUint8List())!,
                quality: 92,
              ),
            );
          } finally {
            rendered.dispose();
          }
        });
      }

      await capture('live-selected-unapproved');
      await tester.tap(find.text('允许写入'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('允许${peer.name}写入整个资料库？'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(a.writableInstallations, isEmpty);
      await tester.tap(find.text('允许写入'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('允许写入').last);
      await waitFor(
        () => !a.busy && a.writableInstallations.contains(peer.installationId),
        'explicit UI space approval',
      );
      expect(find.text('已允许'), findsOneWidget);
      await capture('live-approved');
      await waitFor(
        () => bRepo.catalogEntries.any((n) => n.title == '选择目标前已有笔记'),
        'pre-existing notes delivered after grant',
      );
      await waitFor(() => a.pendingCount == 0, 'initial snapshot receipt');
      await tester.runAsync(
        () => aRepo.saveNotebook(
          Notebook(
            id: 'live-ui-note',
            title: '真实设置到SDK',
            pages: [
              NotePage(
                id: 'page',
                objects: [
                  NoteObject(id: 'text', type: ObjectType.text, text: '完整链路中文'),
                ],
              ),
            ],
          ),
        ),
      );
      // Initial save must reach the other library without a manual pulse.
      await waitFor(
        () =>
            !a.busy && bRepo.catalogEntries.any((n) => n.id == 'live-ui-note'),
        'UI synchronize and actual remote business commit',
      );
      await waitFor(
        () => a.pendingCount == 0,
        'native applied acknowledgement',
      );
      final received = await tester.runAsync(
        () => bRepo.loadNotebook('live-ui-note'),
      );
      expect(received!.title, '真实设置到SDK');
      expect(received.pages.single.objects.single.text, '完整链路中文');
      expect(a.failure, isNull);
      await capture('live-synchronized');
      await tester.tap(find.byKey(const ValueKey('note-sync-back')));
      await tester.pumpAndSettle();
      // No button presses after closing settings. Both the first change
      // and the last revision of a burst must reach the other library.
      // A client disappearing during the TLS handshake must not stop
      // the listener, leave the dialog locked, or require a manual refresh.
      reportedDisconnect = false;
      await tester.runAsync(() async {
        final ep = (bStatus['boundEndpoints'] as List).single as Map;
        expect(ep['address'], config['bindIp']);
        final socket = await Socket.connect(
          ep['address'] as String,
          ep['port'] as int,
        );
        socket.destroy();
      });
      final elapsed = Stopwatch()..start();
      final original = (await tester.runAsync(
        () => aRepo.loadNotebook('live-ui-note'),
      ))!;
      await tester.runAsync(() async {
        for (var i = 1; i <= 3; i++) {
          await aRepo.saveNotebook(original.copyWith(title: '自动同步 $i'));
        }
      });
      await waitFor(
        () => bRepo.catalogEntry(original.id)?.title == '自动同步 3',
        'automatic burst reaches the other library without the dialog',
      );
      final forwardMs = elapsed.elapsedMilliseconds;
      expect(
        reportedDisconnect,
        isFalse,
        reason: 'A single abandoned handshake is not a failed batch',
      );
      expect(b.failure, isNull);
      await waitFor(() => a.pendingCount == 0, 'automatic forward receipt');
      expect(a.sentCount, greaterThanOrEqualTo(3));
      expect(b.receivedCount, greaterThanOrEqualTo(3));
      expect(b.incomingCount, 0);
      expect(b.pendingCount, 0, reason: 'No echo batch to the original sender');
      expect(b.sentCount, 0);
      elapsed.reset();
      await tester.runAsync(() async {
        final remote = await bRepo.loadNotebook(original.id);
        await bRepo.saveNotebook(remote.copyWith(title: '自动回传'));
      });
      await waitFor(
        () => aRepo.catalogEntry(original.id)?.title == '自动回传',
        'reverse change without manual sync',
      );
      final reverseMs = elapsed.elapsedMilliseconds;
      await waitFor(() => b.pendingCount == 0, 'automatic reverse receipt');
      expect(b.sentCount, 1);
      expect(a.receivedCount, 1);
      await tester.runAsync(() async {
        await a.renameDevice('改名后的电脑');
        await b.refresh();
        expect(b.devices.single.name, '改名后的电脑');
        await b.close();
        // Exercise an explicit pause from a peer SDK, not an inference from
        // closing a window. Only the isolated recipient owns this identity.
        final profiles = NoteSyncProfileStore.forProvider(bRepo.store);
        final profile = (await profiles.read())!;
        expect(profile.installationId, peer.installationId);
        final identity = await NoteSyncRuntimeIdentity.open(
          core: loadNoteSyncSdk(packagedLibraryPath: config['sdk'] as String),
          profile: profile,
          root: profiles.directory.path,
          create: false,
          testCa: Uint8List.fromList(utf8.encode(config['caPem'] as String)),
        );
        try {
          await identity.refresh();
          final ttl = identity.center.setSyncServicePaused(
            groupId: utf8.decode(
              identity.center.copy(NativeCenterField.groupId)!,
            ),
            paused: true,
            audience: [a.deviceId!],
          );
          expect(ttl, inInclusiveRange(1, 90000));
        } finally {
          identity.closeCenter();
        }
        final edit = await aRepo.loadNotebook(original.id);
        await aRepo.saveNotebook(edit.copyWith(title: '断网期间的修改'));
      });
      await waitFor(
        () => a.pendingCount > 0,
        'persistent task during disconnect',
      );
      await waitFor(
        () =>
            a.pendingConditionFor(peer) ==
                NoteSyncQueueCondition.servicePaused &&
            a.waitingSyncRelay != null,
        'verified pause for this installation and original pending batch',
      );
      expect(noteSyncRelayStatus(a), '对端暂停');
      expect(File('${root.path}/relay-accepted').existsSync(), isFalse);
      elapsed.reset();
      await tester.runAsync(() async {
        b.dispose();
        b = reopen(bRepo);
        await b.initialize();
      });
      await waitFor(
        () => bRepo.catalogEntry(original.id)?.title == '断网期间的修改',
        'automatic delivery after receiver restart',
      );
      final recoveryMs = elapsed.elapsedMilliseconds;
      await waitFor(
        () => a.pendingCount == 0,
        'reopened receiver applied the original batch',
      );
      expect(a.pendingConditionFor(peer), isNull);
      // Device management must exercise the same Flutter controls as daily use.
      await tester.tap(find.byKey(const ValueKey('note-sync-open')));
      await tester.pumpAndSettle();
      Future<void> managePeer() async {
        final manage = find.text('管理');
        await tester.ensureVisible(manage);
        await tester.tap(manage);
        await tester.pumpAndSettle();
      }

      await managePeer();
      await tester.tap(find.text('备注'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, '隔离测试平板');
      await tester.tap(find.text('确定'));
      await waitFor(
        () => !a.busy && a.aliasFor(peer) == '隔离测试平板',
        'local alias through management UI',
      );
      await managePeer();
      expect(find.text('隔离测试平板'), findsOneWidget);
      await tester.runAsync(() async {
        await b.refresh();
        expect(b.devices.single.name, '改名后的电脑');
      });
      await managePeer();
      await tester.tap(find.text('撤回写入'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('撤回').last);
      await waitFor(
        () => !a.busy && !a.writableInstallations.contains(peer.installationId),
        'independent write revocation',
      );
      await managePeer();
      expect(a.targets.single.installationId, peer.installationId);
      await tester.runAsync(() => bRepo.createNotebook('撤回后不得写入'));
      await waitFor(
        () => b.waitingAuthorization > 0,
        'revoked source must wait for fresh authorization',
      );
      expect(aRepo.catalogEntries.any((n) => n.title == '撤回后不得写入'), isFalse);
      await capture('live-write-revoked');
      await tester.tap(find.text('允许写入'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('允许写入').last);
      await waitFor(
        () => !a.busy && a.writableInstallations.contains(peer.installationId),
        'fresh UI approval recorded for original source',
      );
      await capture('live-write-reapproved');
      await waitFor(
        () => aRepo.catalogEntries.any((n) => n.title == '撤回后不得写入'),
        'fresh UI approval resumes original source',
      );
      await waitFor(() => b.pendingCount == 0, 'reapproved source receipt');
      debugPrint('Live sync check: closing receiver before removal');
      await tester.runAsync(() async {
        await b.close();
        final edit = await aRepo.loadNotebook(original.id);
        await aRepo.saveNotebook(edit.copyWith(title: '移除前未送达'));
      });
      await waitFor(() => a.pendingCount > 0, 'queued target before removal');
      await managePeer();
      await tester.tap(find.text('移除设备'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('移除').last);
      await waitFor(
        () => !a.busy && a.removedDevices.isNotEmpty && a.pendingCount == 0,
        'device removal cancels its undelivered batches',
      );
      expect(a.targets, isEmpty);
      expect(a.writableInstallations, isEmpty);
      expect(aRepo.catalogEntry(original.id)?.title, '移除前未送达');
      await capture('live-device-removed');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(() async {
        await a.close();
        a.dispose();
        a = reopen(aRepo);
        await a.initialize();
        b.dispose();
        b = reopen(bRepo);
        await b.initialize();
        await a.refresh();
      });
      expect(a.removedDevices, hasLength(1));
      expect(a.targets, isEmpty);
      expect(a.writableInstallations, isEmpty);
      expect(a.pendingCount, 0);
      expect(a.aliasFor(peer), '隔离测试平板');
      expect(bRepo.catalogEntry(original.id)?.title, '断网期间的修改');
      await openSettings();
      await tester.tap(find.text('已移除'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('恢复'));
      await waitFor(
        () => !a.busy && a.removedDevices.isEmpty,
        'restore only returns device to roster',
      );
      expect(a.targets, isEmpty);
      expect(a.writableInstallations, isEmpty);
      await tester.runAsync(() async {
        final edit = await aRepo.loadNotebook(original.id);
        await aRepo.saveNotebook(edit.copyWith(title: '恢复后尚未选择'));
        await bRepo.createNotebook('恢复后仍需写入批准');
      });
      await waitFor(
        () => b.waitingAuthorization > 0,
        'restored device still cannot write without approval',
      );
      // Observe normal dispatch, not only the synchronous restore callback.
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(seconds: 2)),
      );
      await tester.pump();
      expect(a.pendingCount, 0);
      expect(bRepo.catalogEntry(original.id)?.title, '断网期间的修改');
      expect(aRepo.catalogEntries.any((n) => n.title == '恢复后仍需写入批准'), isFalse);
      await capture('live-device-restored-unapproved');
      await tester.ensureVisible(sendControl);
      await tester.tap(sendControl);
      await waitFor(
        () => !a.busy && a.targets.isNotEmpty,
        'restored target selected again through UI',
      );
      expect(a.writableInstallations, isEmpty);
      await tester.tap(find.text('允许写入'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('允许写入').last);
      await waitFor(
        () => aRepo.catalogEntries.any((n) => n.title == '恢复后仍需写入批准'),
        'restored device fresh write approval',
      );
      await tester.runAsync(() => aRepo.createNotebook('重新选择后的后续传输'));
      await waitFor(
        () => bRepo.catalogEntries.any((n) => n.title == '重新选择后的后续传输'),
        'newly committed notebook delivered after reselection',
      );
      await waitFor(
        () => a.pendingCount == 0 && b.pendingCount == 0,
        'restored pair applied receipts',
      );
      expect(aRepo.catalogEntry(original.id)?.title, '恢复后尚未选择');
      await capture('live-device-restored-synchronized');
      await tester.tap(find.byKey(const ValueKey('note-sync-back')));
      await tester.pumpAndSettle();
      Future<void> editOffline(String id, String title, String text) async {
        final note = await aRepo.loadNotebook(id);
        final page = note.pages.first;
        await aRepo.saveNotebook(
          note.copyWith(
            title: title,
            pages: [
              page.copyWith(
                objects: [
                  ...page.objects,
                  NoteObject(
                    id: 'body-$id',
                    type: ObjectType.text,
                    position: const Offset(40, 210),
                    width: 515,
                    height: 240,
                    fontSize: 100,
                    text: text,
                  ),
                ],
              ),
              ...note.pages.skip(1),
            ],
          ),
        );
      }

      await tester.runAsync(() async {
        await b.close();
        await editOffline(original.id, '退出前的本地修改', '微积分');
      });
      await waitFor(
        () => a.waitingSyncRelay != null,
        'explicit approval needed after failed direct routes',
      );
      // Distinct committed content can enter the same SDK store while its
      // earlier batch still waits. Do not infer the offered batch from order.
      final firstQueued = a.pendingTargets
          .expand((row) => row.queuedBatchIds)
          .toSet();
      expect(firstQueued, isNotEmpty);
      final secondNoteId = aRepo.catalogEntries
          .singleWhere((note) => note.title == '重新选择后的后续传输')
          .id;
      await tester.runAsync(
        () => editOffline(secondNoteId, '中继前的第二笔独立修改', '线性代数'),
      );
      await waitFor(() {
        final ids = a.pendingTargets
            .expand((row) => row.queuedBatchIds)
            .toSet();
        return a.waitingSyncRelay != null &&
            ids.length >= 2 &&
            ids.difference(firstQueued).isNotEmpty;
      }, 'two distinct queued batches in the same real SDK store');
      expect(File('${root.path}/relay-accepted').existsSync(), isFalse);
      final offered = a.waitingSyncRelay!;
      final queuedBeforeApproval = a.pendingTargets
          .expand((row) => row.queuedBatchIds)
          .toSet()
          .toList();
      final destination = a.relayDestination;
      expect(destination, isNotNull);
      expect(destination!.target.route, peer.route);
      expect(aStatus['waitingSyncRelay'], offered.token);
      final details = Map<String, dynamic>.from(
        aStatus['relayDestination'] as Map,
      );
      final offeredBatchId = details['batchId'] as String;
      expect(details['deviceId'], peer.deviceId);
      expect(details['sequence'], destination.sequence);
      expect(destination.sequence, greaterThan(0));
      expect(
        a.pendingTargets
            .singleWhere((row) => row.target.route == peer.route)
            .queuedBatchIds,
        contains(offeredBatchId),
      );
      await waitFor(
        () =>
            a.pendingConditionFor(peer) ==
            NoteSyncQueueCondition.relayAvailable,
        'real SDK reports a valid relay preflight for the current batch',
      );
      expect(a.waitingSyncRelay, offered);
      expect(a.relayDestination, destination);
      expect(File('${root.path}/relay-accepted').existsSync(), isFalse);
      final preflights = (await tester.runAsync(
        () async => jsonDecode(
          await File('${root.path}/relay-preflights.json').readAsString(),
        ) as List,
      ))!;
      final expectedTarget = {
        'deviceId': peer.deviceId,
        'applicationId': peer.applicationId,
        'installationId': peer.installationId,
      };
      expect(
        preflights.cast<Map>().where(
          (row) =>
              row['batchId'] == offeredBatchId &&
              row['responseBatchId'] == offeredBatchId &&
              row['status'] == 200 &&
              row['eligible'] == true &&
              (row['validForMs'] as num? ?? 0) > 0 &&
              row['spaceId'] == peer.spaceId &&
              mapEquals(
                Map<String, dynamic>.from(row['target'] as Map),
                expectedTarget,
              ) &&
              mapEquals(
                Map<String, dynamic>.from(row['responseTarget'] as Map),
                expectedTarget,
              ),
        ),
        isNotEmpty,
        reason: 'Availability must come from the exact original batch and installation',
      );
      await tester.tap(find.byKey(const ValueKey('note-sync-open')));
      await tester.pumpAndSettle();
      expect(find.text('可用中继'), findsWidgets);
      expect(find.text('等待直连'), findsNothing);
      expect(a.waitingSyncRelay, offered);
      expect(a.relayDestination, destination);
      final command = find.byKey(const ValueKey('note-sync-command'));
      expect(
        find.descendant(
          of: command,
          matching: find.byKey(const ValueKey('note-sync-relay-target')),
        ),
        findsOneWidget,
      );
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('note-sync-relay-target')))
            .data,
        a.labelFor(destination.target),
      );
      expect(
        find.descendant(
          of: command,
          matching: find.text('批次 ${destination.sequence}'),
        ),
        findsOneWidget,
      );
      await capture('live-relay');
      final sentBeforeRelay = a.sentCount;
      tracingRelay = true;
      final admissionTime = Stopwatch()..start();
      final relayButton = find.widgetWithText(FilledButton, '中继');
      expect(tester.widget<FilledButton>(relayButton).onPressed, isNotNull);
      expect(a.waitingSyncRelay, offered);
      await tester.tap(relayButton);
      // The SDK can temporarily hide the same offer during a direct retry.
      // Only actual center custody proves the approval took effect.
      final accepted = File('${root.path}/relay-accepted');
      await waitFor(
        () => !a.busy && accepted.existsSync(),
        'center accepted explicitly approved batch before receiver restart',
      );
      expect(a.waitingSyncRelay, isNot(offered));
      admissionTime.stop();
      debugPrint('Relay admission: ${admissionTime.elapsedMilliseconds} ms');
      expect(
        admissionTime.elapsed,
        lessThan(const Duration(seconds: 30)),
        reason: 'Approval must not stall until the LAN hint expires',
      );
      tracingRelay = false;
      final admissions = (await tester.runAsync(
        () async => jsonDecode(
          await File('${root.path}/relay-admissions.json').readAsString(),
        ) as List,
      ))!;
      expect(admissions, isNotEmpty);
      expect(admissions.map((row) => (row as Map)['batchId']).toSet(), {
        offeredBatchId,
      }, reason: 'One click must not admit the other queued batch to relay');
      for (final row in admissions.cast<Map>()) {
        expect(row['target'], {
          'deviceId': peer.deviceId,
          'applicationId': peer.applicationId,
          'installationId': peer.installationId,
        });
        expect(row['spaceId'], peer.spaceId);
        expect(
          row['transferId'],
          isA<String>().having((id) => id.isNotEmpty, 'not empty', isTrue),
        );
      }
      expect(
        a.pendingCount,
        greaterThan(0),
        reason: 'Relay custody is not a business proof',
      );
      await tester.runAsync(() async {
        b.dispose();
        b = reopen(bRepo);
        await b.initialize();
      });
      await waitFor(
        () =>
            bRepo.catalogEntry(original.id)?.title == '退出前的本地修改' &&
            bRepo.catalogEntry(secondNoteId)?.title == '中继前的第二笔独立修改',
        'recipient applied both queued contents after relay and direct recovery',
      );
      await waitFor(() => a.pendingCount == 0, 'relay acknowledgement');
      // Reopening B creates a new runtime with counters starting at zero.
      // Repository changes can precede its published receipt/status update.
      await waitFor(
        () => a.sentCount - sentBeforeRelay >= 2 && b.receivedCount >= 2,
        'sender receipts and reopened receiver counters published',
      );
      // The account request started on entry must not remain parked behind
      // the failed direct connection or hide authorization management.
      await waitFor(
        () => find
            .byKey(const ValueKey('note-account-toggle'))
            .evaluate()
            .isNotEmpty,
        'account details usable after approving during direct retry',
      );
      expect(find.text('读取账号…'), findsNothing);
      await capture('live-after-approval');
      // Catalog titles alone cannot demonstrate that the right page arrived.
      await tester.runAsync(() async {
        final first = await bRepo.loadNotebook(original.id);
        final second = await bRepo.loadNotebook(secondNoteId);
        expect(first.pages.first.objects.map((o) => o.text), ['完整链路中文', '微积分']);
        expect(second.pages.first.objects.single.text, '线性代数');
      });
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: NoteSyncScope(
            controller: b,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildNoteTheme(Brightness.light),
              builder: (context, child) => NoteScreenshotHost(child: child!),
              home: LibraryScreen(repository: bRepo),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('退出前的本地修改'), findsOneWidget);
      expect(find.text('中继前的第二笔独立修改'), findsOneWidget);
      await capture('live-received-books');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(() async {
        await b.close();
        final edit = await aRepo.loadNotebook(original.id);
        await aRepo.saveNotebook(edit.copyWith(title: '退出前的另一笔'));
      });
      await waitFor(
        () => a.waitingSyncRelay != null,
        'next task still needs a new relay approval',
      );
      expect(a.waitingSyncRelay, isNot(offered));
      await tester.runAsync(() async {
        await expectLater(a.approveSyncRelay(offered), throwsStateError);
      });
      expect(a.waitingSyncRelay, isNotNull);
      await waitFor(() => a.pendingCount > 0, 'offline pending batch');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(() async {
        await a.close();
        a.dispose();
        a = reopen(aRepo);
        await a.initialize();
        expect(a.targets.single.installationId, peer.installationId);
        expect(a.pendingCount, greaterThan(0));
        final oldDevice = a.deviceId;
        await a.exitSync();
        expect(a.registered, isFalse);
        expect(a.targets, isEmpty);
        expect(a.pendingCount, 0);
        expect((await aRepo.loadNotebook(original.id)).title, '退出前的另一笔');
        await a.refresh();
        expect(a.registered, isFalse);
        await login(a);
        expect(a.deviceId, isNot(oldDevice));
        expect(a.targets, isEmpty);
        expect(a.writableInstallations, isEmpty);
        expect(a.pendingCount, 0);
      });
      expect(tester.takeException(), isNull);
      await tester.runAsync(
        () => File('${root.path}/live-settings-result.json').writeAsString(
          jsonEncode({
            'passed': true,
            'desktopWindowOpened': false,
            'fontFixture': 'NotoSansSC-Regular.ttf',
            'fixtureEnrollment': true,
            'explicitPauseThenDirectResume': true,
            'localAliasUiAndPersistence': true,
            'writeRevocationAndReapprovalUi': true,
            'removeCancelledUndeliveredAndPersisted': true,
            'restoreWithoutGrantOrSelection': true,
            'reselectedReapprovedTransferUi': true,
            'automaticForwardMs': forwardMs,
            'automaticReverseMs': reverseMs,
            'explicitRelayAndStaleToken': true,
            'relayDestinationWithMultipleQueuedBatches': {
              'batchId': offeredBatchId,
              'sequence': destination.sequence,
              'admissionMs': admissionTime.elapsedMilliseconds,
              'targetInstallationId': destination.target.installationId,
              'queuedBeforeApproval': queuedBeforeApproval,
              'centerAdmissions': admissions,
              'centerPreflightsBeforeApproval': preflights,
              'bothContentsAppliedAndAcknowledged': true,
            },
            'automaticReconnectMs': recoveryMs,
            'recoveredHandshakeFailure': true,
            'roster': true,
            'selectionDidNotApprove': true,
            'cancelDidNotApprove': true,
            'explicitUiApproval': true,
            'uiSyncRemoteCommitted': true,
            'firstSaveAutomatic': true,
            'exitOfflineQueueKeptLocal': true,
            'sdkApplied': a.pendingCount == 0,
          }),
          encoding: utf8,
          flush: true,
        ),
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
    skip: !Platform.isWindows || configPath == null,
    timeout: const Timeout(Duration(minutes: 5)),
  );
}
