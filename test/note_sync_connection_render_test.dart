import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/platform/note_sync_controller.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/note_sync_panel.dart';

import 'note_sync_dialog_test.dart' show FakeSyncController;
import 'support/font_fixtures.dart';

const _first = NoteSyncDevice(
  deviceId: 'same-desktop',
  name: '书桌电脑',
  platform: 'windows',
  applicationId: 'note',
  installationId: 'first-installation',
);
const _second = NoteSyncDevice(
  deviceId: 'same-desktop',
  name: '书桌电脑',
  platform: 'windows',
  applicationId: 'note',
  installationId: 'second-installation',
);
const _routeLabels = ['刚刚直连', '刚经中继', '附件未通', '直连未通'];

class _ConnectionSync extends FakeSyncController {
  _ConnectionSync() {
    registered = true;
    devices = [_first, _second];
    targets = [...devices];
    writableInstallations = devices.map((d) => d.installationId).toSet();
  }

  final observations =
      <(String, String, String, String), NoteSyncRouteObservation>{};
  final management = <(NoteSyncDevice, NotePeerAction)>[];

  @override
  NoteSyncRouteObservation? recentRouteFor(NoteSyncDevice device) =>
      observations[device.route];

  @override
  Future<void> managePeer(
    NoteSyncDevice device,
    NotePeerAction action, {
    String alias = '',
    NoteSyncPendingTarget? pending,
  }) async {
    management.add((device, action));
  }

  void observe(
    NoteSyncDevice device,
    NoteSyncRouteKind kind, {
    bool expired = false,
  }) {
    observations[device.route] = (
      kind: kind,
      observedAt: DateTime.now().subtract(Duration(seconds: expired ? 16 : 0)),
    );
    notifyListeners();
  }
}

Finder _card(NoteSyncDevice device) =>
    find.byKey(ValueKey(('note-sync-target', device.route)));
Finder _within(NoteSyncDevice device, String label) =>
    find.descendant(of: _card(device), matching: find.text(label));

void _expectNoRoute(NoteSyncDevice device) {
  for (final label in _routeLabels) {
    expect(_within(device, label), findsNothing);
  }
}

void main() {
  final visualRun = DateTime.now().microsecondsSinceEpoch;
  for (final (layout, size, scale, brightness, platform) in [
    (
      'narrow-large-dark',
      const Size(320, 760),
      1.6,
      Brightness.dark,
      TargetPlatform.android,
    ),
    (
      'narrow-large-light',
      const Size(320, 760),
      1.6,
      Brightness.light,
      TargetPlatform.android,
    ),
    (
      'phone-large-dark',
      const Size(390, 844),
      1.6,
      Brightness.dark,
      TargetPlatform.android,
    ),
    (
      'phone-large-light',
      const Size(390, 844),
      1.6,
      Brightness.light,
      TargetPlatform.android,
    ),
    (
      'wide-light',
      const Size(1120, 900),
      1.0,
      Brightness.light,
      TargetPlatform.windows,
    ),
    (
      'wide-dark',
      const Size(1120, 900),
      1.0,
      Brightness.dark,
      TargetPlatform.windows,
    ),
  ]) {
    testWidgets('installation route evidence and actions $layout', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = platform;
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
        await (FontLoader('NotoSansSC')
              ..addFont(loadFontFixture('assets/fonts/NotoSansSC-Regular.ttf')))
            .load();
        await (FontLoader('packages/lucide_icons_flutter/Lucide')..addFont(
              rootBundle.load(
                'packages/lucide_icons_flutter/assets/lucide.ttf',
              ),
            ))
            .load();
      });
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final notebook = await repo.createNotebook('连接证据回归');
      final sync = _ConnectionSync();
      final boundaryKey = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundaryKey,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: buildNoteTheme(brightness),
            home: Builder(
              builder: (context) => Scaffold(
                body: SafeArea(
                  child: TextButton(
                    onPressed: () =>
                        showNoteSyncPanel(context, sync, repository: repo),
                    child: const Text('打开同步'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开同步'));
      await tester.pumpAndSettle();
      expect(find.byType(NoteSyncPanel), findsOneWidget);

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
              'artifacts/reports/verification/dev80/sdk132/visual/connection-$visualRun/$layout-$state.jpg',
            );
            await file.parent.create(recursive: true);
            await file.writeAsBytes(image.encodeJpg(bitmap, quality: 90));
          } finally {
            rendered.dispose();
          }
        });
      }

      void checkStatusBounds(String label) {
        final bounds = tester.getRect(_within(_first, label));
        final card = tester.getRect(_card(_first));
        expect(bounds.left, greaterThanOrEqualTo(card.left + 12));
        expect(bounds.right, lessThanOrEqualTo(card.right - 12));
        expect(bounds.left, greaterThanOrEqualTo(8));
        expect(bounds.right, lessThanOrEqualTo(size.width - 8));
        expect(bounds.top, greaterThanOrEqualTo(30));
        expect(bounds.bottom, lessThanOrEqualTo(size.height - 24));
      }

      _expectNoRoute(_first);
      _expectNoRoute(_second);
      await tester.ensureVisible(_card(_first));
      await tester.pumpAndSettle();
      await capture('unknown-static');
      // Queue conditions belong to the precise installation, not its name.
      sync.pendingConditions[_first.route] =
          NoteSyncQueueCondition.servicePaused;
      sync.observe(_first, NoteSyncRouteKind.direct);
      await tester.pump();
      await capture('paused-motion-000ms');
      await tester.pump(const Duration(milliseconds: 110));
      await capture('paused-motion-110ms');
      await tester.pumpAndSettle();
      expect(_within(_first, '对端暂停'), findsOneWidget);
      expect(_within(_first, '刚刚直连'), findsNothing);
      expect(_within(_second, '对端暂停'), findsNothing);
      await tester.ensureVisible(_within(_first, '对端暂停'));
      await tester.pumpAndSettle();
      checkStatusBounds('对端暂停');
      await capture('paused-static');
      sync.pendingConditions.clear();
      sync.observations.clear();
      sync.notifyListeners();
      await tester.pumpAndSettle();
      for (final (kind, label) in [
        (NoteSyncRouteKind.direct, '刚刚直连'),
        (NoteSyncRouteKind.relay, '刚经中继'),
        (NoteSyncRouteKind.attachmentUnreachable, '附件未通'),
        (NoteSyncRouteKind.directAttemptFailed, '直连未通'),
      ]) {
        sync.observe(_first, kind);
        await tester.pump();
        await capture('${kind.name}-motion-000ms');
        await tester.pump(const Duration(milliseconds: 110));
        await capture('${kind.name}-motion-110ms');
        await tester.pumpAndSettle();
        expect(_within(_first, label), findsOneWidget);
        _expectNoRoute(_second);
        await tester.ensureVisible(_within(_first, label));
        await tester.pumpAndSettle();
        checkStatusBounds(label);
        await capture('${kind.name}-static');
        sync.observe(_first, kind, expired: true);
        await tester.pumpAndSettle();
        _expectNoRoute(_first);
        _expectNoRoute(_second);
      }
      await capture('expired-static');
      sync.observe(_first, NoteSyncRouteKind.direct);
      await tester.pumpAndSettle();
      sync.observe(_first, NoteSyncRouteKind.relay);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 65));
      expect(_within(_first, '刚刚直连'), findsOneWidget);
      await capture('replace-out');
      await tester.pump(const Duration(milliseconds: 100));
      await capture('replace-in');
      await tester.pumpAndSettle();
      expect(_within(_first, '刚经中继'), findsOneWidget);
      expect(_within(_first, '刚刚直连'), findsNothing);
      sync.observe(_first, NoteSyncRouteKind.relay, expired: true);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 110));
      await capture('exit-motion');
      sync.observe(_first, NoteSyncRouteKind.direct);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 76));
      await capture('reverse-motion');
      await tester.pumpAndSettle();
      expect(_within(_first, '刚刚直连'), findsOneWidget);
      expect(_within(_first, '刚经中继'), findsNothing);
      _expectNoRoute(_second);
      sync.observations.clear();
      sync.notifyListeners();
      await tester.pumpAndSettle();
      _expectNoRoute(_first);
      _expectNoRoute(_second);

      // Waiting/approving a relay request is not evidence of a relay exchange.
      final request = (session: Object(), token: 79);
      sync.waitingSyncRelay = request;
      sync.relayDestination = (target: _second, sequence: 79);
      sync.notifyListeners();
      await tester.pumpAndSettle();
      expect(_within(_second, '等待直连'), findsOneWidget);
      _expectNoRoute(_first);
      _expectNoRoute(_second);
      sync.pendingConditions[_second.route] =
          NoteSyncQueueCondition.relayAvailable;
      sync.notifyListeners();
      await tester.pump();
      await capture('relay-available-motion-000ms');
      await tester.pump(const Duration(milliseconds: 110));
      await capture('relay-available-motion-110ms');
      await tester.pumpAndSettle();
      expect(_within(_second, '可用中继'), findsOneWidget);
      expect(_within(_first, '可用中继'), findsNothing);
      expect(_within(_second, '等待直连'), findsNothing);
      await tester.ensureVisible(_within(_second, '可用中继'));
      await tester.pumpAndSettle();
      await capture('relay-available-static');
      // Expiry removes availability; a new request must not inherit it.
      sync.pendingConditions.clear();
      sync.notifyListeners();
      await tester.pumpAndSettle();
      expect(_within(_second, '等待直连'), findsOneWidget);
      expect(find.text('可用中继'), findsNothing);
      await capture('relay-preflight-expired');
      final send = find.byKey(const ValueKey('note-sync-now'));
      await tester.ensureVisible(send);
      await tester.pumpAndSettle();
      await tester.tap(send);
      await tester.pumpAndSettle();
      expect(sync.approvedRelay, request);
      expect(find.text('刚经中继'), findsNothing);
      await capture('relay-approved-no-evidence');
      sync.waitingSyncRelay = null;
      sync.relayDestination = null;
      sync.notifyListeners();
      await tester.pumpAndSettle();

      // Evidence on the first install cannot disable the second install's
      // management. A cancelled removal must preserve the original selection.
      sync.observe(_first, NoteSyncRouteKind.direct);
      await tester.pumpAndSettle();
      final manage = find.byKey(ValueKey(('note-sync-manage', _second.route)));
      await tester.ensureVisible(manage);
      await tester.pumpAndSettle();
      final press = await tester.startGesture(tester.getCenter(manage));
      sync.observe(_first, NoteSyncRouteKind.directAttemptFailed);
      await tester.pump();
      await press.up();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 110));
      await capture('manage-motion-110ms');
      await tester.pumpAndSettle();
      final remove = _within(_second, '移除设备');
      await tester.ensureVisible(remove);
      await tester.pumpAndSettle();
      expect(remove.hitTestable(), findsOneWidget);
      expect(_within(_second, '撤回写入'), findsOneWidget);
      _expectNoRoute(_second);
      await capture('manage-static');
      await tester.tap(remove);
      await tester.pumpAndSettle();
      expect(find.text('移除「书桌电脑」？'), findsOneWidget);
      await capture('remove-confirm-static');
      await tester.tap(find.text('取消').last);
      await tester.pumpAndSettle();
      expect(sync.management, isEmpty);
      expect(sync.targets.map((d) => d.route), [_first.route, _second.route]);
      expect(sync.writableInstallations, {
        _first.installationId,
        _second.installationId,
      });
      expect(sync.cancellations, isEmpty);
      expect(repo.catalogEntry(notebook.id)?.title, '连接证据回归');
      expect(tester.takeException(), isNull);
      await tester.tap(find.byKey(const ValueKey('note-sync-back')));
      await tester.pumpAndSettle();
      expect(find.byType(NoteSyncPanel), findsNothing);
      expect(find.text('打开同步'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await repo.close();
    });
  }
}
