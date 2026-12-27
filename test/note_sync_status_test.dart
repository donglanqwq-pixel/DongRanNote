import 'dart:io';
import 'dart:ui' as ui;

import 'support/font_fixtures.dart';

import 'package:flutter/rendering.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:image/image.dart' as image;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/platform/note_sync_controller.dart';
import 'package:lightweight_notes/platform/native_dialogs.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/note_menu.dart' show NoteGlassSurface;
import 'package:lightweight_notes/ui/settings_screen.dart';
import 'package:lightweight_notes/ui/library_screen.dart';
import 'package:lightweight_notes/data/library_repository.dart';

import 'package:lightweight_notes/ui/note_screenshot.dart';
import 'package:lightweight_notes/ui/note_sync_panel.dart';
import 'package:lightweight_notes/ui/note_sync_status.dart';

import 'note_sync_dialog_test.dart' show FakeSyncController, device;

class _Sync extends FakeSyncController {
  @override
  String? get installationId => 'note-installation-595a3b';
  @override
  int sentCount = 0;
  @override
  int receivedCount = 0;
  @override
  int incomingCount = 0;
  @override
  bool receivingAttachments = false;
  @override
  bool preparingChanges = false;
  @override
  bool waitingMobile = false;
  final relayApprovals = <NoteSyncRelayRequest>[];
  @override
  Future<void> approveSyncRelay(NoteSyncRelayRequest request) async {
    relayApprovals.add(request);
    waitingSyncRelay = null;
    relayDestination = null;
    notifyListeners();
  }

  @override
  final removedDevices = <NoteSyncDevice>[];

  @override
  Future<void> managePeer(
    NoteSyncDevice device,
    NotePeerAction action, {
    NoteSyncPendingTarget? pending,
    String alias = '',
  }) async {
    if (action == NotePeerAction.remove) {
      expect(pending?.queuedBatchIds, ['batch-1']);
      removedDevices.add(device);
      targets.remove(device);
      writableInstallations.remove(device.installationId);
      pendingTargets.clear();
    } else if (action == NotePeerAction.restore) {
      removedDevices.remove(device);
    } else {
      fail('unexpected peer action');
    }
    update();
  }

  void update() => notifyListeners();
}

void main() {
  final visualRun = DateTime.now().microsecondsSinceEpoch;
  for (final (layout, size, scale) in [
    ('phone', const Size(390, 844), 1.0),
    ('narrow', const Size(320, 712), 1.6),
    ('landscape', const Size(844, 390), 1.0),
    ('tablet', const Size(820, 1180), 1.0),
    ('desktop', const Size(1120, 900), 1.0),
  ]) {
    for (final brightness in Brightness.values) {
      testWidgets('Sync events $layout ${brightness.name}', (tester) async {
        debugDefaultTargetPlatformOverride = switch (layout) {
          'desktop' => TargetPlatform.windows,
          'tablet' => TargetPlatform.iOS,
          _ => TargetPlatform.android,
        };
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        tester.view.padding = const FakeViewPadding(
          top: 30,
          bottom: 24,
          left: 8,
          right: 8,
        );
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPadding);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await tester.runAsync(() async {
          await (FontLoader('NotoSansSC')..addFont(
                loadFontFixture('assets/fonts/NotoSansSC-Regular.ttf'),
              ))
              .load();
          await (FontLoader('packages/lucide_icons_flutter/Lucide')..addFont(
                rootBundle.load(
                  'packages/lucide_icons_flutter/assets/lucide.ttf',
                ),
              ))
              .load();
        });
        final boundaryKey = GlobalKey();

        final sync = _Sync()
          ..registered = true
          ..sentCount = 4;
        final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
        await repo.createNotebook('课堂笔记');
        await repo.saveSettings({'toolbarDock': 'bottom'});
        if (size.width < 600) await repo.createFolder('课堂资料');
        var hits = 0;
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundaryKey,
            child: NoteSyncScope(
              controller: sync,
              child: MaterialApp(
                debugShowCheckedModeBanner: false,
                theme: buildNoteTheme(brightness),
                builder: (context, child) => NoteScreenshotHost(child: child!),
                home: Listener(
                  onPointerDown: (_) => hits++,
                  behavior: HitTestBehavior.opaque,
                  child: LibraryScreen(repository: repo),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        Future<void> capture(String state) async {
          expect(tester.takeException(), isNull);
          await tester.runAsync(() async {
            final boundary =
                boundaryKey.currentContext!.findRenderObject()!
                    as RenderRepaintBoundary;
            final rendered = await boundary.toImage(pixelRatio: 1);
            try {
              final png = await rendered.toByteData(
                format: ui.ImageByteFormat.png,
              );
              final bitmap = image.decodePng(png!.buffer.asUint8List())!;
              final file = File(
                'artifacts/reports/verification/dev80/sdk132/visual/status-$visualRun/$layout-${brightness.name}-$state.jpg',
              );
              await file.parent.create(recursive: true);
              await file.writeAsBytes(image.encodeJpg(bitmap, quality: 92));
            } finally {
              rendered.dispose();
            }
          });
        }

        final surface = find.descendant(
          of: find.byType(NoteSyncStatusBar),
          matching: find.byType(NoteGlassSurface),
        );
        Finder readout(String text) =>
            find.descendant(of: surface, matching: find.text(text));
        void checkHeader({bool stacked = false}) {
          final rect = tester.getRect(surface);
          final controls = tester.getRect(find.byTooltip('导入'));
          expect(rect.top, greaterThan(30));
          expect(rect.left, greaterThanOrEqualTo(8));
          expect(rect.right, lessThanOrEqualTo(size.width - 8));
          expect(rect.bottom, lessThan(size.height * .35));
          if (layout == 'narrow' || stacked) {
            expect(rect.top, greaterThan(controls.bottom));
            if (stacked) {
              final count = find
                  .ancestor(
                    of: find.text('0 项'),
                    matching: find.byType(Container),
                  )
                  .first;
              expect(
                tester.getRect(count).right,
                lessThanOrEqualTo(controls.left - 8),
              );
            }
            expect(
              rect.bottom,
              lessThan(tester.getTopLeft(find.byTooltip('搜索')).dy),
            );
          } else {
            expect(rect.right, lessThan(controls.left));
            expect(rect.center.dy, closeTo(controls.center.dy, 1));
          }
          final labels = tester.widgetList<Text>(
            find.descendant(of: surface, matching: find.byType(Text)),
          );
          final words = labels
              .where((t) => t.key != const ValueKey('library-relay-device'))
              .map((t) => t.data!)
              .join()
              .replaceAll(RegExp(r'[\d ·]'), '');
          expect(words.length, lessThanOrEqualTo(4));
        }

        expect(surface, findsNothing);
        sync
          ..pendingCount = 3
          ..incomingCount = 2
          ..update();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(surface, findsOneWidget);
        if (layout == 'phone' || layout == 'narrow') await capture('enter');
        await tester.pumpAndSettle();
        expect(readout('2'), findsOneWidget);
        expect(readout('3'), findsOneWidget);
        expect(find.bySemanticsLabel('接收 2'), findsOneWidget);
        expect(find.bySemanticsLabel('待发 3'), findsOneWidget);
        checkHeader();
        final rect = tester.getRect(surface);
        await capture('both');
        await tester.tapAt(rect.center);
        expect(hits, 1);
        if (size.shortestSide < 600) {
          for (final name in ['打开导航', '导入', '搜索', '排序', '列表视图', '新建笔记']) {
            // Tooltip wraps the ink, not the extra Material input padding.
            final target = tester.getSize(
              find
                  .ancestor(
                    of: find.byTooltip(name),
                    matching: find.byType(
                      name == '新建笔记' ? FloatingActionButton : IconButton,
                    ),
                  )
                  .first,
            );
            expect(target.shortestSide, greaterThanOrEqualTo(44), reason: name);
          }
          void matchStatus(String id) {
            final bounds = tester.getRect(
              find.byKey(ValueKey('library-$id-surface')),
            );
            expect(bounds.height, closeTo(rect.height, 1), reason: id);
          }

          expect(
            tester.getSize(
              find.byKey(const ValueKey('library-create-surface')),
            ),
            const Size.square(56),
          );
          matchStatus('import');
          if (size.width < 600) matchStatus('tools');
          final select = find.byKey(const ValueKey('library-select'));
          await tester.tap(select);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 96));
          await capture('select-enter');
          await tester.pumpAndSettle();
          await tester.tap(find.text('全选'));
          await tester.pumpAndSettle();
          matchStatus('selection');
          expect(find.text('删除').hitTestable(), findsOneWidget);
          await capture('selected');
          await tester.tap(select);
          await tester.pumpAndSettle();
          await tester.tap(find.byTooltip('导入'));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 144));
          await capture('anchor');
          await tester.pumpAndSettle();
          expect(find.text('导入 PDF').hitTestable(), findsOneWidget);
          await capture('import');
          await tester.tapAt(Offset(24, size.height - 40));
          await tester.pumpAndSettle();
          expect(find.text('导入 PDF'), findsNothing);
          final search = find.byTooltip('搜索');
          // Tap inside the input margin but outside the painted glyph.
          await tester.tapAt(tester.getCenter(search) + const Offset(0, 19));
          await tester.pumpAndSettle();
          expect(find.byType(TextFormField), findsOneWidget);
          await capture('search');
          await tester.tap(search);
          await tester.pumpAndSettle();
          await tester.tap(find.byTooltip('列表视图'));
          await tester.pumpAndSettle();
          await tester.tap(find.byTooltip('网格视图'));
          await tester.pumpAndSettle();
        }
        Future<void> checkEditorIndicator() async {
          await tester.tap(find.text('课堂笔记'));
          await tester.pumpAndSettle();
          expect(find.text('待发 3'), findsNothing);
          final entry = find.byTooltip('同步状态');
          expect(entry, findsOneWidget);
          // The phone pins More while the preceding tools scroll at full size.
          await tester.ensureVisible(entry);
          await tester.pumpAndSettle();
          expect(entry.hitTestable(), findsOneWidget);
          expect(
            tester.getCenter(entry).dx,
            lessThan(tester.getCenter(find.byTooltip('更多工具')).dx),
          );
          await capture('editor-icon');
          await tester.longPress(entry);
          await tester.pumpAndSettle();
          expect(find.text('待发 3'), findsOneWidget);
          expect(find.text('接收 2'), findsOneWidget);
          await capture('editor-menu');
          await tester.tap(entry);
          await tester.pumpAndSettle();
          final panel = showNoteSyncPanel(tester.element(entry), sync);
          await tester.pumpAndSettle();
          expect(entry, findsNothing);
          await capture('editor-dialog');
          await tester.tap(find.byKey(const ValueKey('note-sync-back')));
          await tester.pumpAndSettle();
          await panel;
          expect(entry, findsOneWidget);
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
          expect(find.byType(LibraryScreen), findsOneWidget);
        }

        await checkEditorIndicator();
        sync
          ..conflictCount = 1
          ..update();
        await tester.pumpAndSettle();
        checkHeader();
        expect(readout('冲突'), findsOneWidget);
        expect(readout('1'), findsOneWidget);
        await capture('conflict');
        if (size.width < 600) {
          sync
            ..incomingCount = 0
            ..update();
          await tester.pumpAndSettle();
          checkHeader();
          expect(readout('3'), findsOneWidget);
          await capture('pending-conflict');
          await tester.tap(find.text('课堂资料'));
          await tester.pumpAndSettle();
          checkHeader(stacked: true);
          await capture('folder');
          await tester.tap(find.byTooltip('打开导航'));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const ValueKey('library-sync')));
          await tester.pumpAndSettle();
          expect(find.byType(NoteSyncPanel), findsOneWidget);
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
          expect(find.byType(NoteSyncPanel), findsNothing);
          expect(find.text('课堂资料'), findsWidgets);
          await tester.tap(find.byTooltip('打开导航'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('主文件夹').first);
          await tester.pumpAndSettle();
          checkHeader();
          sync
            ..pendingCount = 0
            ..conflictCount = 0
            ..update();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 100));
          await capture('exit');
          sync
            ..pendingCount = 3
            ..conflictCount = 1
            ..update();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 60));
          await capture('reverse');
          await tester.pumpAndSettle();
          expect(surface, findsOneWidget);
          checkHeader();
        }
        sync
          ..conflictCount = 0
          ..incomingCount = 0
          ..receivedCount = 2
          ..pendingTargets = [
            const NoteSyncPendingTarget(target: device, receivedCount: 3),
          ]
          ..update();
        await tester.pumpAndSettle();
        expect(readout('待确认'), findsOneWidget);
        expect(readout('3'), findsOneWidget);
        checkHeader();
        expect(find.text('已同步'), findsNothing);
        sync
          ..pendingCount = 0
          ..pendingTargets = []
          ..update();
        await tester.pumpAndSettle();
        expect(surface, findsNothing, reason: 'No success on cancellation');
        sync
          ..waitingRecovery = 1
          ..receivedCount = 3
          ..update();
        await tester.pumpAndSettle();
        expect(readout('待恢复'), findsOneWidget);
        expect(readout('同步异常'), findsNothing);
        expect(noteSyncStatus(sync), '待恢复 1');
        await capture('recovery');
        sync
          ..failure = '发送失败'
          ..update();
        await tester.pumpAndSettle();
        expect(readout('同步异常'), findsOneWidget);
        expect(noteSyncStatus(sync), '同步异常');
        await tester.tap(find.byKey(const ValueKey('library-sync-status')));
        await tester.pumpAndSettle();
        expect(find.text('发送失败'), findsOneWidget);
        expect(find.text('待恢复 1'), findsOneWidget);
        await capture('failure-recovery');
        sync
          ..failure = null
          ..update();
        await tester.pumpAndSettle();
        expect(find.text('发送失败'), findsNothing);
        await tester.tap(find.byKey(const ValueKey('note-sync-back')));
        await tester.pumpAndSettle();
        expect(readout('待恢复'), findsOneWidget);
        sync
          ..waitingRecovery = 0
          ..receivingAttachments = true
          ..update();
        await tester.pumpAndSettle();
        expect(readout('接收附件'), findsOneWidget);
        checkHeader();
        sync
          ..receivingAttachments = false
          ..incomingCount = 1
          ..update();
        await tester.pumpAndSettle();
        sync
          ..incomingCount = 0
          ..receivedCount = 4;
        sync.update();
        await tester.pumpAndSettle();
        expect(find.text('已同步'), findsOneWidget);
        await capture('done');
        await tester.pump(const Duration(seconds: 1));
        sync.update();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 1100));
        await tester.pumpAndSettle();
        expect(surface, findsNothing);
        sync
          ..sentCount = 5
          ..update();
        await tester.pumpAndSettle();
        expect(find.text('已同步'), findsOneWidget);
        sync
          ..pendingCount = 1
          ..waitingMobile = true
          ..update();
        await tester.pumpAndSettle();
        expect(readout('手动同步'), findsOneWidget);
        checkHeader();
        await capture('manual');
        sync.waitingMobile = false;
        const old = NoteSyncDevice(
          name: 'Android 手机',
          platform: 'android',
          deviceId: 'phone-345abc',
          applicationId: 'note',
          installationId: 'note-installation-c92fab',
        );
        const phone = NoteSyncDevice(
          name: 'DongLan',
          platform: 'android',
          deviceId: 'phone-89a043',
          applicationId: 'note',
          installationId: 'note-installation-130daa',
        );
        final offer = (session: Object(), token: 41);
        sync
          ..pendingCount = 21
          ..waitingRecovery = 1
          ..devices = [old, phone]
          ..targets = [old, phone]
          ..writableInstallations = {old.installationId, phone.installationId}
          ..pendingTargets = const [
            NoteSyncPendingTarget(
              target: old,
              queuedCount: 19,
              queuedBatchIds: ['previous'],
            ),
            NoteSyncPendingTarget(
              target: phone,
              queuedCount: 2,
              queuedBatchIds: ['current'],
            ),
          ]
          ..relayDestination = (target: phone, sequence: 127)
          ..waitingSyncRelay = offer
          ..update();
        await tester.pumpAndSettle();
        expect(find.text('等待直连'), findsOneWidget);
        expect(readout('21'), findsOneWidget);
        expect(readout('同步异常'), findsNothing);
        expect(noteSyncStatus(sync), '等待直连');
        expect(readout(phone.name), findsOneWidget);
        expect(readout(old.name), findsNothing);
        expect(
          tester
              .renderObject<RenderParagraph>(readout(phone.name))
              .didExceedMaxLines,
          isFalse,
        );
        checkHeader();
        await capture('relay');
        for (final (condition, label) in [
          (NoteSyncQueueCondition.relayAvailable, '可用中继'),
          (NoteSyncQueueCondition.servicePaused, '对端暂停'),
        ]) {
          sync.pendingConditions[phone.route] = condition;
          sync.update();
          await tester.pump();
          await capture('${condition.name}-home-motion-000ms');
          await tester.pump(const Duration(milliseconds: 110));
          await capture('${condition.name}-home-motion-110ms');
          await tester.pumpAndSettle();
          expect(readout(label), findsOneWidget);
          expect(readout(phone.name), findsOneWidget);
          expect(noteSyncStatus(sync), label);
          checkHeader();
          await capture('${condition.name}-home-static');
        }
        sync.pendingConditions.clear();
        sync.update();
        await tester.pumpAndSettle();
        expect(readout('等待直连'), findsOneWidget);
        expect(readout('可用中继'), findsNothing);
        expect(readout('对端暂停'), findsNothing);
        const ipad = NoteSyncDevice(
          name: 'iPad',
          platform: 'ios',
          deviceId: 'tablet',
          applicationId: 'note',
          installationId: 'tablet-install',
        );
        sync
          ..relayDestination = (target: ipad, sequence: 128)
          ..update();
        await tester.pumpAndSettle();
        expect(readout('iPad'), findsOneWidget);
        checkHeader();
        expect(
          tester
              .renderObject<RenderParagraph>(readout('iPad'))
              .didExceedMaxLines,
          isFalse,
        );
        expect(readout(phone.name), findsNothing);
        if (layout == 'phone') {
          expect(tester.getSize(surface).height, closeTo(32, 1));
        }
        await capture('relay-ipad');
        const longName = NoteSyncDevice(
          name: '客厅的平板电脑和随身携带的手写笔记设备',
          platform: 'ios',
          deviceId: 'tablet',
          applicationId: 'note',
          installationId: 'tablet-install',
        );
        sync
          ..relayDestination = (target: longName, sequence: 128)
          ..update();
        await tester.pumpAndSettle();
        checkHeader();
        expect(readout('等待直连'), findsOneWidget);
        expect(find.bySemanticsLabel('${longName.name}，等待直连'), findsOneWidget);
        await capture('relay-long');
        sync
          ..relayDestination = null
          ..update();
        await tester.pumpAndSettle();
        expect(readout('iPad'), findsNothing);
        expect(readout(old.name), findsNothing);
        expect(readout(phone.name), findsNothing);
        sync
          ..relayDestination = (target: phone, sequence: 127)
          ..update();
        await tester.pumpAndSettle();
        if (layout == 'phone' || layout == 'desktop') {
          await tester.tap(find.text('课堂笔记'));
          await tester.pumpAndSettle();
          final icon = find.byTooltip('同步状态');
          await tester.ensureVisible(icon);
          await tester.pumpAndSettle();
          await tester.longPress(icon);
          await tester.pumpAndSettle();
          expect(find.textContaining('DongLan · Android'), findsOneWidget);
          expect(find.textContaining('89a043'), findsNothing);
          expect(find.textContaining('批次 127'), findsOneWidget);
          await capture('editor-relay');
          await tester.tap(icon);
          await tester.pumpAndSettle();
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
        }
        final shortcut = find.byKey(const ValueKey('library-sync-status'));
        expect(tester.getSize(shortcut).shortestSide, greaterThanOrEqualTo(44));
        await tester.tap(shortcut);
        await tester.pumpAndSettle();
        expect(find.byType(NoteSyncPanel), findsOneWidget);
        expect(find.text('批次 127'), findsOneWidget);
        expect(find.text('待恢复 1'), findsOneWidget);
        void checkRelayDestination() {
          for (final key in [
            const ValueKey('note-sync-command'),
            ValueKey(('note-sync-target', phone.route)),
          ]) {
            expect(
              find.descendant(of: find.byKey(key), matching: find.text('等待直连')),
              findsOneWidget,
            );
          }
        }

        checkRelayDestination();
        await capture('relay-recovery');
        for (final (condition, label) in [
          (NoteSyncQueueCondition.relayAvailable, '可用中继'),
          (NoteSyncQueueCondition.servicePaused, '对端暂停'),
        ]) {
          sync.pendingConditions[phone.route] = condition;
          sync.update();
          await tester.pump();
          await capture('${condition.name}-panel-motion-000ms');
          await tester.pump(const Duration(milliseconds: 110));
          await capture('${condition.name}-panel-motion-110ms');
          await tester.pumpAndSettle();
          for (final key in [
            const ValueKey('note-sync-command'),
            ValueKey(('note-sync-target', phone.route)),
          ]) {
            expect(
              find.descendant(of: find.byKey(key), matching: find.text(label)),
              findsOneWidget,
            );
          }
          expect(sync.relayApprovals, isEmpty);
          expect(find.widgetWithText(FilledButton, '中继'), findsOneWidget);
          await capture('${condition.name}-panel-static');
        }
        sync.pendingConditions.clear();
        sync.update();
        await tester.pumpAndSettle();
        checkRelayDestination();
        expect(sync.relayApprovals, isEmpty);
        sync
          ..waitingRecovery = 0
          ..update();
        await tester.pumpAndSettle();
        expect(find.text('待恢复 1'), findsNothing);
        await tester.tap(find.byKey(const ValueKey('note-sync-back')));
        await tester.pumpAndSettle();
        expect(shortcut, findsOneWidget);
        if (size.width < 880) {
          await tester.tap(find.byTooltip('打开导航'));
          await tester.pumpAndSettle();
        }
        final nav = find.byKey(const ValueKey('library-sync'));
        if (nav.evaluate().isEmpty) {
          await tester.scrollUntilVisible(
            nav,
            150,
            scrollable: find
                .descendant(
                  of: find.byType(Drawer),
                  matching: find.byType(Scrollable),
                )
                .first,
          );
        }
        await tester.ensureVisible(nav);
        await tester.pumpAndSettle();
        await tester.tap(nav);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 165));
        await capture('panel-opening');
        await tester.pumpAndSettle();
        expect(find.byType(Dialog), findsNothing);
        final panel = find.byKey(const ValueKey('note-sync-page'));
        expect(tester.getRect(panel).top, 30);
        expect(tester.getRect(panel).right, size.width - 8);
        if (size.width >= 880) {
          expect(nav.hitTestable(), findsOneWidget);
          expect(tester.getRect(panel).left, 238);
        } else {
          expect(tester.getRect(panel).left, 8);
        }
        expect(surface, findsNothing);
        checkRelayDestination();
        final relayTarget = find.byKey(
          const ValueKey('note-sync-relay-target'),
        );
        expect(tester.widget<Text>(relayTarget).data, phone.name);
        expect(find.text('批次 127'), findsOneWidget);
        await capture('approve');
        expect(sync.relayApprovals, isEmpty);
        await tester.tap(find.byKey(const ValueKey('note-sync-now')));
        await tester.pumpAndSettle();
        expect(sync.relayApprovals, [offer]);
        expect(sync.synchronizations, 0);
        sync
          ..devices = [old, phone]
          ..targets = [old, phone]
          ..pendingTargets = [
            const NoteSyncPendingTarget(
              target: old,
              queuedCount: 1,
              queuedBatchIds: ['batch-1'],
            ),
          ]
          ..writableInstallations = {old.installationId, phone.installationId}
          ..update();
        await tester.pumpAndSettle();
        await capture('two-phones');
        if (layout == 'desktop' || layout == 'narrow') {
          await tester.tap(find.byKey(const ValueKey('note-sync-info')));
          await tester.pumpAndSettle();
          expect(find.text('安装 ID：${sync.installationId}'), findsOneWidget);
          await capture('installation-info');
          await tester.tap(find.text('关闭'));
          await tester.pumpAndSettle();
        }
        if (layout == 'desktop') {
          tester.view.physicalSize = const Size(1366, 768);
          await tester.pumpAndSettle();
          expect(
            tester.getCenter(find.text(old.name)).dx,
            greaterThan(tester.getCenter(find.text('本机')).dx),
          );
          expect(
            tester.getCenter(find.text(old.name)).dy,
            lessThan(tester.getCenter(find.text(phone.name)).dy),
          );
          tester.view.physicalSize = const Size(1920, 1080);
          await tester.pumpAndSettle();
          expect(
            tester.getCenter(find.text(old.name)).dy,
            closeTo(tester.getCenter(find.text(phone.name)).dy, 1),
          );
          await capture('two-columns');
          tester.view.physicalSize = size;
          await tester.pumpAndSettle();
        }
        final manage = find.byKey(ValueKey(('note-sync-manage', old.route)));
        await tester.ensureVisible(manage);
        await tester.tap(manage);
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('移除设备'));
        await tester.pumpAndSettle();
        await capture('manage-old');
        MethodCall? confirmation;
        if (layout == 'tablet') {
          final messenger = tester.binding.defaultBinaryMessenger;
          messenger.setMockMethodCallHandler(NativeDialogs.channel, (
            call,
          ) async {
            confirmation = call;
            return true;
          });
          addTearDown(
            () =>
                messenger.setMockMethodCallHandler(NativeDialogs.channel, null),
          );
        }
        await tester.tap(find.text('移除设备'));
        await tester.pumpAndSettle();
        if (layout == 'tablet') {
          expect(confirmation?.arguments['action'], '移除');
          expect(confirmation?.arguments['body'], contains('取消 1 项待发'));
        } else {
          expect(find.textContaining('取消 1 项待发'), findsOneWidget);
          await tester.tap(find.text('移除').last);
          await tester.pumpAndSettle();
        }
        expect(sync.targets, [phone]);
        expect(sync.writableInstallations, {phone.installationId});
        await tester.ensureVisible(find.text('已移除'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('已移除'));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('恢复'));
        await tester.pumpAndSettle();
        await capture('removed');
        await tester.tap(find.text('恢复'));
        await tester.pumpAndSettle();
        expect(find.text('已移除'), findsNothing);
        expect(sync.targets, [phone]);
        expect(sync.writableInstallations, {phone.installationId});
        if (layout == 'desktop') {
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        } else {
          await tester.tap(find.byKey(const ValueKey('note-sync-back')));
        }
        await tester.pumpAndSettle();
        expect(find.byType(NoteSyncPanel), findsNothing);
        expect(find.byTooltip('导入'), findsOneWidget);
        if (layout == 'phone') {
          tester.view.viewInsets = const FakeViewPadding(bottom: 300);
          addTearDown(tester.view.resetViewInsets);
        }
        sync
          ..pendingCount = 1
          ..waitingNetwork = true
          ..update();
        await tester.pumpAndSettle();
        expect(find.text('已同步'), findsNothing);
        expect(find.text('等待网络'), findsOneWidget);
        if (layout == 'phone') {
          expect(tester.getRect(surface).bottom, lessThan(544));
          await capture('keyboard');
        }
        if (layout == 'phone') {
          tester.view.resetViewInsets();
          await tester.pumpAndSettle();
          await tester.tap(find.byTooltip('打开导航'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('同步').first);
          await tester.pumpAndSettle();
          sync.busy = true;
          sync.update();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
          await tester.tap(find.byKey(const ValueKey('note-sync-back')));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 500));
          await tester.pump();
          expect(find.byType(NoteSyncPanel), findsNothing);
          sync.busy = false;
          sync.update();
          await tester.pumpAndSettle();
          await tester.tap(find.byTooltip('打开导航'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('设置'));
          await tester.pumpAndSettle();
          expect(find.byType(SettingsScreen), findsOneWidget);
          final toggle = find.text('使用移动数据自动同步');
          await tester.scrollUntilVisible(
            toggle,
            350,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.ensureVisible(toggle);
          await tester.pumpAndSettle();
          expect(repo.settings['mobileDataAutoSync'] ?? false, isFalse);
          await capture('mobile-default');
          await tester.tap(toggle);
          await tester.pumpAndSettle();
          expect(repo.settings['mobileDataAutoSync'], true);
        }
        sync
          ..registered = false
          ..update();
        await tester.pumpAndSettle();
        expect(surface, findsNothing);
      });
    }
  }
}
