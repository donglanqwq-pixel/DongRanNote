import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/platform/note_sync_controller.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/note_dialog.dart';
import 'package:lightweight_notes/ui/note_sync_panel.dart';

import 'note_sync_dialog_test.dart' show FakeSyncController;
import 'support/font_fixtures.dart';

const _current = NoteSyncDevice(
  deviceId: 'device-local-a10001',
  name: 'DongLan',
  platform: 'windows',
  applicationId: 'note',
  installationId: 'install-local-b10001',
);
const _old = NoteSyncDevice(
  deviceId: 'device-phone-a20002',
  name: 'DongLan',
  platform: 'android',
  applicationId: 'note',
  installationId: 'install-old-b20002',
);
// A second installation on the same device must remain independently addressable.
const _active = NoteSyncDevice(
  deviceId: 'device-phone-a20002',
  name: 'DongLan',
  platform: 'android',
  applicationId: 'note',
  installationId: 'install-active-b30003',
);

const _unknown = NoteSyncDevice(
  deviceId: 'device-tablet-a40004',
  name: 'DongLan',
  platform: 'ios',
  applicationId: 'note',
  installationId: 'install-tablet-b40004',
);

class _AccountSync extends FakeSyncController {
  _AccountSync() {
    registered = true;
    deviceId = _current.deviceId;
    deviceName = _current.name;
    devices = [_active];
    final now = DateTime.now();
    final yesterday = DateTime(now.year, now.month, now.day - 1, 14, 20);
    final today = DateTime(now.year, now.month, now.day, 9, 18);
    final currentTime = DateTime(now.year, now.month, now.day, 7, 1);
    entries = [
      // Deliberately not arranged in display order.
      for (final device in [_unknown, _active, _current, _old])
        NoteAppAuthorization(
          device: device,
          createdAt: DateTime(2020, 2, 3, 4, 5),
          lastActiveAt: identical(device, _unknown)
              ? null
              : identical(device, _old)
              ? yesterday
              : identical(device, _current)
              ? currentTime
              : today,
          current: identical(device, _current),
          canRevoke: !identical(device, _current),
        ),
    ];
  }

  @override
  bool get supportsAccountManagement => true;
  @override
  String get installationId => _current.installationId;
  @override
  final removedDevices = <NoteSyncDevice>[_old];
  @override
  String? aliasFor(NoteSyncDevice device) => identical(device, _old)
      ? '旧手机'
      : identical(device, _active)
      ? '日用手机'
      : null;

  NoteAppAuthorization get oldAuthorization =>
      entries.singleWhere((entry) => identical(entry.device, _old));

  final session = Object();
  late List<NoteAppAuthorization> entries;
  NoteSyncAccount? presentedAccount;
  final revoked = <(NoteSyncAccount, NoteAppAuthorization)>[];
  bool refuseRevoke = false;

  @override
  Future<NoteSyncAccount> accountAuthorizations() async {
    return presentedAccount = NoteSyncAccount(
      username: '授权测试账号',
      installations: List.of(entries),
      session: session,
    );
  }

  @override
  Future<void> revokeAppAuthorization(
    NoteSyncAccount account,
    NoteAppAuthorization authorization, {
    NoteSyncPendingTarget? pending,
  }) async {
    expect(account, same(presentedAccount));
    expect(authorization, same(oldAuthorization));
    expect(authorization.device, same(_old));
    if (refuseRevoke) throw StateError('测试撤销失败');
    revoked.add((account, authorization));
    entries = entries
        .where((entry) => !identical(entry, authorization))
        .toList();
    notifyListeners();
  }
}

class _AmbiguousSync extends _AccountSync {
  _AmbiguousSync({required this.known}) {
    removedDevices.clear();
  }
  final bool known;
  int reads = 0;
  @override
  String? aliasFor(NoteSyncDevice device) => null;

  @override
  Future<NoteSyncAccount> accountAuthorizations() async {
    reads++;
    final now = DateTime.now();
    final shared = DateTime(now.year, now.month, now.day, 9, 18, 12);
    // Refresh reverses the peers and updates the device the user kept. The UI
    // must ask for a fresh choice rather than carrying the old selection over.
    final order = reads == 1
        ? [_current, _old, _active]
        : [_active, _current, _old];
    entries = [
      for (final device in order)
        if (!revoked.any((record) => identical(record.$2.device, device)))
          NoteAppAuthorization(
            device: device,
            createdAt: DateTime(2020, 2, 3),
            lastActiveAt: identical(device, _current)
                ? null
                : identical(device, _active) && reads > 1
                ? shared.add(const Duration(seconds: 30))
                : known
                ? shared
                : null,
            current: identical(device, _current),
            canRevoke: !identical(device, _current),
          ),
    ];
    return super.accountAuthorizations();
  }
}

Future<void> _captureJpeg(
  WidgetTester tester,
  GlobalKey key,
  String fileName,
) async {
  expect(tester.takeException(), isNull);
  await tester.runAsync(() async {
    final boundary =
        key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final rendered = await boundary.toImage(pixelRatio: 1);
    try {
      final png = await rendered.toByteData(format: ui.ImageByteFormat.png);
      final bitmap = image.decodePng(png!.buffer.asUint8List())!;
      final file = File('artifacts/reports/verification/activity43/ui/$fileName.jpg');
      await file.parent.create(recursive: true);
      await file.writeAsBytes(image.encodeJpg(bitmap, quality: 92));
    } finally {
      rendered.dispose();
    }
  });
}

Finder _revoke(NoteSyncDevice device) =>
    find.byKey(ValueKey(('note-revoke-app', device.installationId)));

void main() {
  for (final known in [true, false]) {
    testWidgets(
      'Ambiguous authorization refresh requires reselection ${known ? "same-second" : "unknown"}',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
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
        final sync = _AmbiguousSync(known: known);
        final key = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: key,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildNoteTheme(Brightness.light),
              home: Builder(
                builder: (context) => Scaffold(
                  body: TextButton(
                    onPressed: () => showNoteSyncPanel(context, sync),
                    child: const Text('打开同步'),
                  ),
                ),
              ),
            ),
          ),
        );
        Future<void> tap(Finder finder) async {
          await tester.ensureVisible(finder);
          await tester.pumpAndSettle();
          await tester.tap(finder);
          await tester.pumpAndSettle();
        }

        Finder recent(NoteSyncDevice device) => find.descendant(
          of: find.byKey(ValueKey(device.installationId)),
          matching: find.textContaining('最近连接'),
        );
        final prefix = known ? 'ambiguous-same-second' : 'ambiguous-unknown';
        await tap(find.text('打开同步'));
        await tap(find.byKey(const ValueKey('note-account-toggle')));
        if (known) {
          expect(tester.widget<Text>(recent(_old)).data, '最近连接 今天 09:18:12');
        } else {
          expect(recent(_old), findsNothing);
        }
        await tap(_revoke(_old));
        expect(find.text('在要保留的设备上打开同步页，再回来刷新。'), findsOneWidget);
        expect(find.text('撤销'), findsNothing);
        await _captureJpeg(tester, key, '$prefix-guidance');
        // The user can still choose to proceed, then cancel the real confirmation.
        await tap(find.text('继续确认'));
        expect(find.text('撤销'), findsOneWidget);
        await tap(find.text('取消'));
        expect(sync.revoked, isEmpty);
        await tap(_revoke(_old));
        await tap(find.text('刷新'));
        expect(find.byType(NoteDialog), findsNothing);
        expect(sync.revoked, isEmpty);
        expect(sync.reads, 2);
        if (known) {
          expect(tester.widget<Text>(recent(_old)).data, '最近连接 今天 09:18:12');
          expect(tester.widget<Text>(recent(_active)).data, '最近连接 今天 09:18:42');
        } else {
          expect(recent(_old), findsNothing);
          expect(tester.widget<Text>(recent(_active)).data, '最近连接 今天 09:18');
        }
        await tester.ensureVisible(_revoke(_old));
        await tester.pumpAndSettle();
        await _captureJpeg(tester, key, '$prefix-refreshed');
        final original = sync.oldAuthorization;
        await tap(_revoke(_old));
        expect(find.text('继续确认'), findsNothing);
        await tap(find.text('撤销'));
        expect(sync.revoked.single.$2, same(original));
        expect(sync.revoked.single.$2.device, same(_old));
        expect(_revoke(_old), findsNothing);
        expect(_revoke(_active), findsOneWidget);
        expect(sync.registered, isTrue);
        expect(
          sync.revoked.any((entry) => identical(entry.$2.device, _active)),
          isFalse,
        );
      },
    );
  }
  for (final (layout, size, scale, brightness) in [
    ('phone', const Size(390, 844), 1.0, Brightness.light),
    ('desktop', const Size(1120, 900), 1.0, Brightness.dark),
    ('narrow', const Size(320, 712), 1.6, Brightness.dark),
    ('landscape', const Size(844, 390), 1.0, Brightness.light),
  ]) {
    testWidgets('Account authorization path $layout', (tester) async {
      debugDefaultTargetPlatformOverride = layout == 'desktop'
          ? TargetPlatform.windows
          : TargetPlatform.android;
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
      final sync = _AccountSync();
      final boundaryKey = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundaryKey,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: buildNoteTheme(brightness),
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () => showNoteSyncPanel(context, sync),
                  child: const Text('打开同步'),
                ),
              ),
            ),
          ),
        ),
      );

      Future<void> capture(String state) =>
          _captureJpeg(tester, boundaryKey, '$layout-$state');

      Future<void> tapVisible(Finder finder) async {
        await tester.ensureVisible(finder);
        await tester.pumpAndSettle();
        await tester.tap(finder);
        await tester.pumpAndSettle();
      }

      await tapVisible(find.text('打开同步'));
      expect(find.byType(NoteSyncPanel), findsOneWidget);
      expect(find.text('授权测试账号'), findsOneWidget);
      final toggle = find.byKey(const ValueKey('note-account-toggle'));
      expect(toggle, findsOneWidget);
      expect(_revoke(_old), findsNothing);
      final activeCard = find.byKey(
        ValueKey(('note-sync-target', _active.route)),
      );
      expect(
        find.descendant(
          of: activeCard,
          matching: find.textContaining('最近连接 今天 09:18'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: activeCard, matching: find.textContaining('昨天')),
        findsNothing,
      );
      await capture('collapsed');
      await tester.ensureVisible(toggle);
      await tester.tap(toggle);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await capture('expanding');
      await tester.pumpAndSettle();
      expect(_revoke(_current), findsNothing);
      expect(_revoke(_old), findsOneWidget);
      expect(_revoke(_active), findsOneWidget);
      expect(_revoke(_unknown), findsOneWidget);
      void expectNoIdentifiersOrRegistrationDate() {
        for (final device in [_current, _old, _active, _unknown]) {
          expect(find.textContaining(device.deviceId), findsNothing);
          expect(find.textContaining(device.installationId), findsNothing);
          expect(
            find.textContaining(device.deviceId.split('-').last),
            findsNothing,
          );
          expect(
            find.textContaining(device.installationId.split('-').last),
            findsNothing,
          );
        }
        expect(find.textContaining('2020'), findsNothing);
        expect(find.textContaining('04:05'), findsNothing);
        expect(find.textContaining('07:01'), findsNothing);
      }

      expectNoIdentifiersOrRegistrationDate();
      expect(find.textContaining('本机'), findsWidgets);
      expect(find.textContaining('旧手机'), findsWidgets);
      expect(find.textContaining('日用手机'), findsWidgets);
      expect(find.textContaining('本地移除'), findsWidgets);
      Finder recent(NoteSyncDevice device, String value) => find.descendant(
        of: find.byKey(ValueKey(device.installationId)),
        matching: find.textContaining('最近连接 $value'),
      );
      expect(recent(_old, '昨天 14:20'), findsOneWidget);
      expect(recent(_active, '今天 09:18'), findsOneWidget);
      for (final device in [_current, _unknown]) {
        final row = find.byKey(ValueKey(device.installationId));
        expect(row, findsOneWidget);
        expect(
          find.descendant(of: row, matching: find.textContaining('最近连接')),
          findsNothing,
        );
      }
      expect(find.textContaining('Android'), findsWidgets);
      expect(find.textContaining('iOS'), findsWidgets);
      final localMarker = find.descendant(
        of: find.byKey(ValueKey(_current.installationId)),
        matching: find.textContaining('本机'),
      );
      expect(localMarker, findsOneWidget);
      for (final (state, content) in [
        ('expanded-local', localMarker),
        ('expanded-old', recent(_old, '昨天 14:20')),
        ('expanded-active', recent(_active, '今天 09:18')),
        ('expanded-unknown', _revoke(_unknown)),
      ]) {
        await tester.ensureVisible(content);
        await tester.pumpAndSettle();
        expect(content.hitTestable(), findsOneWidget);
        await capture(state);
      }

      Future<void> openConfirmation() async {
        await tapVisible(_revoke(_old));
        expectNoIdentifiersOrRegistrationDate();
        // Scope to the modal route so background rows cannot satisfy context.
        final confirmation = find.byType(NoteDialog);
        expect(confirmation, findsOneWidget);
        for (final text in ['旧手机', '本地移除', '最近连接 昨天 14:20']) {
          expect(
            find.descendant(
              of: confirmation,
              matching: find.textContaining(text),
            ),
            findsWidgets,
          );
        }
        expect(find.text('撤销'), findsOneWidget);
      }

      await openConfirmation();
      await capture('confirmation');
      await tapVisible(find.text('取消').last);
      expect(sync.revoked, isEmpty);
      expect(sync.entries, hasLength(4));
      expect(sync.removedDevices, [_old]);

      // One representative failure exercises retention and an explicit retry.
      if (layout == 'phone') {
        sync.refuseRevoke = true;
        await openConfirmation();
        await tapVisible(find.text('撤销'));
        expect(sync.revoked, isEmpty);
        expect(sync.entries, hasLength(4));
        expect(find.textContaining('测试撤销失败'), findsWidgets);
        await capture('failure');
        sync.refuseRevoke = false;
      }
      await openConfirmation();
      final originalAccount = sync.presentedAccount;
      final originalAuthorization = sync.oldAuthorization;
      await tapVisible(find.text('撤销'));
      expect(sync.revoked, hasLength(1));
      expect(sync.revoked.single.$1, same(originalAccount));
      expect(sync.revoked.single.$2, same(originalAuthorization));
      expect(_revoke(_old), findsNothing);
      expect(_revoke(_active), findsOneWidget);
      expect(_revoke(_current), findsNothing);
      expect(
        sync.entries.map((entry) => entry.device),
        unorderedEquals([_current, _active, _unknown]),
      );
      expect(_revoke(_unknown), findsOneWidget);
      expectNoIdentifiersOrRegistrationDate();
      expect(sync.removedDevices, [_old]);
      expect(sync.registered, isTrue);
      expect(find.text('授权测试账号'), findsOneWidget);
      await tester.ensureVisible(_revoke(_active));
      await tester.pumpAndSettle();
      await capture('revoked');
      await tapVisible(toggle);
      expect(_revoke(_active), findsNothing);
      await capture('finished');
    });
  }
}
