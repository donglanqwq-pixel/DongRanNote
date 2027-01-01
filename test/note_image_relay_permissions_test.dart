import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/platform/note_sync_controller.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/note_sync_panel.dart';

import 'support/file_account_controller.dart';
import 'support/font_fixtures.dart';
import 'support/test_frame.dart';

const _first = NoteSyncDevice(
  deviceId: 'phone',
  name: '随身手机',
  platform: 'android',
  applicationId: noteGlobalSendApplicationId,
  installationId: 'alpha1-one',
);
const _second = NoteSyncDevice(
  deviceId: 'phone',
  name: '随身手机',
  platform: 'android',
  applicationId: noteGlobalSendApplicationId,
  installationId: 'alpha2-two',
);
const _note = NoteSyncDevice(
  deviceId: 'phone',
  name: '随身手机',
  platform: 'android',
  applicationId: 'com.donglan.note',
  installationId: 'note-phone',
);

class _RelayAccount extends FakeFileAccountController {
  _RelayAccount() {
    registered = true;
    devices = [_note];
  }

  @override
  bool supportsImageRelay = true;
  @override
  List<NoteSyncDevice> imageRelayDevices = [_first, _second];
  @override
  String? imageRelayError;
  final enabled = <String>{};
  final changes = <(String, bool)>[];
  int noteChanges = 0;
  Completer<void>? gate;
  bool fail = false;

  void changed() => notifyListeners();

  @override
  bool get supportsLibraryExchange => true;
  @override
  bool get supportsFileDelivery => true;
  @override
  Future<List<NoteFileRecipient>> fileRecipients() async => [];
  @override
  Future<void> setLibraryExchange(NoteSyncDevice device, bool enabled) async {
    noteChanges++;
  }

  @override
  bool imageRelayEnabled(NoteSyncDevice device) =>
      enabled.contains(device.installationId);
  @override
  Future<void> setImageRelay(NoteSyncDevice device, bool value) async {
    changes.add((device.installationId, value));
    await gate?.future;
    if (fail) throw StateError('未能保存图片接力权限，请重试');
    if (value) {
      enabled.add(device.installationId);
    } else {
      enabled.remove(device.installationId);
    }
    notifyListeners();
  }

  @override
  Future<void> refresh() async {
    imageRelayError = null;
    notifyListeners();
  }
}

Finder _toggle(NoteSyncDevice device) =>
    find.byKey(ValueKey(('note-image-relay-toggle', device.route)));

Future<void> _mount(
  WidgetTester tester,
  _RelayAccount controller, {
  Size size = const Size(1000, 900),
  double scale = 1,
  Brightness brightness = Brightness.light,
  GlobalKey? capture,
}) async {
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.runAsync(
    () => loadTestFonts([FixtureFont.genericSans, FixtureFont.lucide]),
  );
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  await tester.pumpWidget(
    MaterialApp(
      theme: buildNoteTheme(brightness, seed: defaultThemeSeed),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: TextScaler.linear(scale),
          padding: const EdgeInsets.only(top: 28, bottom: 20),
        ),
        child: RepaintBoundary(key: capture, child: child!),
      ),
      home: Scaffold(
        body: SafeArea(child: NoteSyncPanel(controller: controller)),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _invite(WidgetTester tester, NoteSyncDevice device) async {
  await tester.ensureVisible(_toggle(device));
  await tester.tap(_toggle(device));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('relay grants identify installations and stay independent', (
    tester,
  ) async {
    final controller = _RelayAccount();
    await _mount(tester, controller);
    expect(
      tester.getTopLeft(find.text('笔记同步')).dy,
      lessThan(tester.getTopLeft(find.text('图片接力')).dy),
    );
    expect(
      tester.getTopLeft(find.text('图片接力')).dy,
      lessThan(tester.getTopLeft(find.text('发送设备')).dy),
    );
    expect(tester.widget<Switch>(_toggle(_first)).value, isFalse);
    expect(tester.widget<Switch>(_toggle(_second)).value, isFalse);
    expect(find.text('随身手机 · Android · 安装 alpha1'), findsOneWidget);
    expect(find.text('随身手机 · Android · 安装 alpha2'), findsOneWidget);
    await _invite(tester, _first);
    expect(find.text('允许图片接力邀请？'), findsOneWidget);
    expect(find.textContaining('编辑图片或选取一页，每次仍需确认'), findsOneWidget);
    expect(find.textContaining('不会授予笔记库访问权限'), findsOneWidget);
    expect(find.textContaining('安装 alpha1'), findsNWidgets(2));
    await tester.tap(find.widgetWithText(FilledButton, '允许邀请'));
    await tester.pumpAndSettle();
    expect(controller.changes, [('alpha1-one', true)]);
    expect(controller.noteChanges, 0);
    expect(tester.widget<Switch>(_toggle(_first)).value, isTrue);
    expect(tester.widget<Switch>(_toggle(_second)).value, isFalse);
    final noteToggle = find.byKey(
      ValueKey(('note-exchange-toggle', _note.route)),
    );
    expect(tester.widget<Switch>(noteToggle).value, isFalse);
    await _invite(tester, _first);
    expect(find.text('允许图片接力邀请？'), findsNothing);
    expect(controller.changes.last, ('alpha1-one', false));
    expect(tester.takeException(), isNull);
  });

  testWidgets('cancelling or losing the authorized installation never grants', (
    tester,
  ) async {
    final controller = _RelayAccount();
    await _mount(tester, controller);
    await _invite(tester, _first);
    await tester.tap(find.widgetWithText(TextButton, '取消'));
    await tester.pumpAndSettle();
    expect(controller.changes, isEmpty);
    await _invite(tester, _first);
    controller.imageRelayDevices = [_second];
    controller.changed();
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '允许邀请'));
    await tester.pumpAndSettle();
    expect(controller.changes, isEmpty);
    expect(_toggle(_first), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('confirmation from an old account cannot enable a new account', (
    tester,
  ) async {
    final controller = _RelayAccount();
    await _mount(tester, controller);
    await _invite(tester, _first);
    controller.installationId = 'new-account-installation';
    controller.changed();
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '允许邀请'));
    await tester.pumpAndSettle();
    expect(controller.changes, isEmpty);
    expect(tester.widget<Switch>(_toggle(_first)).value, isFalse);
    await _invite(tester, _first);
    expect(find.text('允许图片接力邀请？'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, '取消'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'pending and failed changes report actual state and refresh recovers',
    (tester) async {
      final controller = _RelayAccount()..gate = Completer<void>();
      await _mount(tester, controller);
      await _invite(tester, _first);
      await tester.tap(find.widgetWithText(FilledButton, '允许邀请'));
      await tester.pumpAndSettle();
      expect(tester.widget<Switch>(_toggle(_first)).value, isFalse);
      expect(tester.widget<Switch>(_toggle(_first)).onChanged, isNull);
      expect(tester.widget<Switch>(_toggle(_second)).onChanged, isNotNull);
      expect(find.text('正在设置…'), findsOneWidget);
      controller.fail = true;
      controller.gate!.complete();
      await tester.pumpAndSettle();
      expect(find.text('未能保存图片接力权限，请重试'), findsOneWidget);
      expect(tester.widget<Switch>(_toggle(_first)).value, isFalse);
      controller.imageRelayError = '图片接力监听未启动，请刷新设备重试';
      controller.changed();
      await tester.pumpAndSettle();
      expect(find.text(controller.imageRelayError!), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('note-sync-refresh')));
      await tester.pumpAndSettle();
      expect(find.text('未能保存图片接力权限，请重试'), findsNothing);
      expect(find.text('图片接力监听未启动，请刷新设备重试'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('relay group requires both an active account and support', (
    tester,
  ) async {
    final controller = _RelayAccount()..supportsImageRelay = false;
    await _mount(tester, controller);
    expect(find.text('图片接力'), findsNothing);
    controller.supportsImageRelay = true;
    controller.changed();
    await tester.pumpAndSettle();
    expect(find.text('图片接力'), findsOneWidget);
    controller.registered = false;
    controller.changed();
    await tester.pumpAndSettle();
    expect(find.text('图片接力'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  for (final narrow in [false, true]) {
    testWidgets(
      'relay layout ${narrow ? 'narrow dark large type' : 'wide light'}',
      (tester) async {
        final capture = GlobalKey();
        await _mount(
          tester,
          _RelayAccount(),
          size: narrow ? const Size(360, 900) : const Size(1100, 900),
          scale: narrow ? 1.8 : 1,
          brightness: narrow ? Brightness.dark : Brightness.light,
          capture: capture,
        );
        await tester.ensureVisible(_toggle(_first));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        if (const bool.fromEnvironment('IMAGE_RELAY_CAPTURE')) {
          await tester.runAsync(
            () => saveTestFrame(
              capture,
              'artifacts/reports/image-relay/permissions-${narrow ? 'narrow-dark-large' : 'wide-light'}.jpg',
              jpegQuality: 78,
            ),
          );
        }
        await _invite(tester, _first);
        expect(find.text('允许图片接力邀请？'), findsOneWidget);
        expect(tester.takeException(), isNull);
        if (const bool.fromEnvironment('IMAGE_RELAY_CAPTURE')) {
          await tester.runAsync(
            () => saveTestFrame(
              capture,
              'artifacts/reports/image-relay/permissions-confirm-${narrow ? 'narrow-dark-large' : 'wide-light'}.jpg',
              jpegQuality: 78,
            ),
          );
        }
        await tester.tap(find.widgetWithText(TextButton, '取消'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      },
    );
  }
}
