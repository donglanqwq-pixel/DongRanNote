import 'dart:io';
import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/platform/note_sync_controller.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/note_sync_panel.dart';
import 'package:lightweight_notes/ui/library_screen.dart';
import 'package:lightweight_notes/ui/settings_screen.dart';
import 'package:lightweight_notes/ui/menu_motion.dart';
import 'package:lightweight_notes/data/library_repository.dart';

import 'support/test_view.dart';
import 'support/file_account_controller.dart';
import 'support/font_fixtures.dart';

const _device = NoteSyncDevice(
  deviceId: 'phone',
  name: '随身手机',
  platform: 'android',
  applicationId: 'note',
  installationId: 'phone-install',
);
const _recipient = NoteFileRecipient(
  deviceId: 'phone',
  name: '随身手机',
  platform: 'android',
  applicationId: noteGlobalSendApplicationId,
  installationId: 'gs-phone',
);

class _Account extends FakeFileAccountController {
  _Account() {
    registered = true;
  }
  int refreshes = 0;
  int reads = 0;
  @override
  List<NoteFileRecipient> cachedFileRecipients = const [];
  Completer<List<NoteFileRecipient>>? recipientGate;
  @override
  bool get supportsFileDelivery => true;
  @override
  bool get supportsAccountManagement => true;
  @override
  Future<void> refresh() async {
    refreshes++;
    cachedFileRecipients = await fileRecipients();
  }

  @override
  Future<List<NoteFileRecipient>> fileRecipients() async {
    reads++;
    return recipientGate?.future ?? Future.value([_recipient]);
  }

  @override
  Future<NoteSyncAccount> accountAuthorizations() async => NoteSyncAccount(
    username: '测试账号',
    session: this,
    installations: [
      NoteAppAuthorization(
        device: _device,
        createdAt: DateTime(2026),
        lastActiveAt: DateTime(2026, 12, 27, 18, 20),
        current: false,
        canRevoke: true,
      ),
    ],
  );
}

Future<void> _mount(
  WidgetTester tester,
  NoteSyncController controller, {
  Size size = const Size(1100, 760),
  double scale = 1,
  Brightness brightness = Brightness.light,
  GlobalKey? capture,
  bool settle = true,
}) async {
  await tester.runAsync(() async {
    final bytes = await loadFontFixture('assets/fonts/NotoSansSC-Regular.ttf');
    await (FontLoader('sans-serif')..addFont(Future.value(bytes))).load();
    await loadTestFonts([FixtureFont.lucide]);
  });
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
  if (settle) await tester.pumpAndSettle();
}

class _Login extends _Account {
  _Login() {
    registered = false;
  }
  int begins = 0;
  @override
  bool get supportsIndependentLogin => true;
  @override
  Future<NoteLoginRequest?> beginLogin() async {
    begins++;
    return const NoteLoginRequest("pair-one", "https://example.test");
  }
}

const _tablet = NoteSyncDevice(
  deviceId: 'tablet',
  name: '阅读平板',
  platform: 'ipados',
  applicationId: 'note',
  installationId: 'tablet-install',
);

class _ExchangeAccount extends _Account {
  _ExchangeAccount() {
    devices = [_device, _tablet];
  }
  final states = <String, NoteExchangeState>{};
  final changes = <(String, bool)>[];
  Completer<void>? exchangeGate;
  bool failExchange = false;

  @override
  bool get supportsLibraryExchange => true;
  @override
  NoteExchangeState exchangeState(NoteSyncDevice device) =>
      states[device.installationId] ?? NoteExchangeState.off;
  @override
  Future<void> setLibraryExchange(NoteSyncDevice device, bool enabled) async {
    changes.add((device.installationId, enabled));
    await exchangeGate?.future;
    if (failExchange) throw StateError('设置未完成，请重试');
    states[device.installationId] = enabled
        ? NoteExchangeState.waiting
        : NoteExchangeState.off;
    notifyListeners();
  }
}

Finder _exchangeToggle(NoteSyncDevice device) =>
    find.byKey(ValueKey(('note-exchange-toggle', device.route)));

Future<void> _captureExchange(
  WidgetTester tester,
  GlobalKey capture,
  String name,
) async {
  if (!const bool.fromEnvironment('NOTE_RENDER_EVIDENCE')) return;
  final boundary =
      capture.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1);
    try {
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      final file = File('build/ui-evidence/library-exchange/$name.png');
      await file.parent.create(recursive: true);
      await file.writeAsBytes(bytes!.buffer.asUint8List());
    } finally {
      image.dispose();
    }
  });
}

void main() {
  testWidgets('account and file recipients replace all library sync controls', (
    tester,
  ) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final controller = _Account();
    await _mount(tester, controller);
    expect(find.text('同步与发送'), findsOneWidget);
    expect(find.text('随身手机'), findsOneWidget);
    for (final text in ['立即同步', '允许写入', '资料库同步', '冲突', '使用移动数据自动同步']) {
      expect(find.textContaining(text), findsNothing);
    }
    await tester.tap(find.byKey(const ValueKey('note-sync-refresh')));
    await tester.pumpAndSettle();
    expect(controller.refreshes, 1);
    expect(controller.reads, 2);
    await tester.tap(find.byKey(const ValueKey('note-account-toggle')));
    await tester.pumpAndSettle();
    expect(find.text('撤销授权'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('note-sync-info')));
    await tester.pumpAndSettle();
    expect(find.text('退出账号'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'login transitions retain outgoing controls without reissuing login',
    (tester) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final controller = _Login();
      await _mount(tester, controller);
      await tester.tap(find.text('扫码登录'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 110));
      final outgoing = find.byKey(const ValueKey('note-login-methods'));
      expect(outgoing, findsOneWidget);
      expect(
        find.ancestor(
          of: outgoing,
          matching: find.byWidgetPredicate(
            (widget) => widget is NoteMotionInteraction && !widget.enabled,
          ),
        ),
        findsWidgets,
      );
      expect(controller.begins, 1);
      await tester.pump(const Duration(milliseconds: 240));
      expect(outgoing, findsNothing);
      expect(find.byKey(const ValueKey('note-login-qr')), findsOneWidget);
      await tester.tap(find.text('取消登录'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      expect(find.byKey(const ValueKey('note-login-qr')), findsOneWidget);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('note-login-methods')), findsOneWidget);
      expect(controller.begins, 1);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('device loading error list and empty retain outgoing frames', (
    tester,
  ) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final controller = _Account()
      ..recipientGate = Completer<List<NoteFileRecipient>>();
    await _mount(tester, controller, settle: false);
    await tester.pump();
    // Reach visible loading before sampling its exit; an entry reversed at
    // zero opacity has no painted loading frame to retain.
    await tester.pump(const Duration(milliseconds: 240));
    expect(find.byKey(const ValueKey('recipients-loading')), findsOneWidget);
    controller.recipientGate!.completeError(
      StateError('isolated read failure'),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byKey(const ValueKey('recipients-loading')), findsOneWidget);
    expect(find.byKey(const ValueKey('recipients-error')), findsOneWidget);
    await tester.pumpAndSettle();
    expect(controller.reads, 1);
    controller.recipientGate = Completer<List<NoteFileRecipient>>();
    await tester.tap(find.text('重试'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 90));
    final error = find.byKey(const ValueKey('recipients-error'));
    expect(error, findsOneWidget);
    expect(
      find.ancestor(
        of: error,
        matching: find.byWidgetPredicate(
          (widget) => widget is NoteMotionInteraction && !widget.enabled,
        ),
      ),
      findsWidgets,
    );
    controller.recipientGate!.complete([_recipient]);
    await tester.pumpAndSettle();
    expect(find.text('随身手机'), findsOneWidget);
    controller.recipientGate = Completer<List<NoteFileRecipient>>();
    await tester.tap(find.byKey(const ValueKey('note-sync-refresh')));
    await tester.pump();
    controller.recipientGate!.complete([]);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 90));
    expect(find.byKey(const ValueKey('recipients-list')), findsOneWidget);
    expect(find.byKey(const ValueKey('recipients-empty')), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('recipients-list')), findsNothing);
    expect(controller.reads, 3);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'library sidebar opens sending page and returns to local notebooks',
    (tester) async {
      tester.useView(const Size(1100, 760));
      final repository = await LibraryRepository.open(
        store: MemoryKeyValueStore(),
      );
      await repository.saveSettings({libraryBackgroundSettingKey: null});
      await repository.createNotebook('本机笔记');
      final controller = _Account();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildNoteTheme(Brightness.light),
          home: NoteSyncScope(
            controller: controller,
            child: LibraryScreen(repository: repository),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('library-send-devices')));
      await tester.pumpAndSettle();
      expect(find.byType(NoteSyncPanel), findsOneWidget);
      expect(find.text('随身手机'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('note-sync-back')));
      await tester.pumpAndSettle();
      expect(find.text('本机笔记'), findsOneWidget);
      expect(find.byType(NoteSyncPanel), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await repository.close();
    },
  );

  for (final entry in [
    ('narrow-large-light', const Size(360, 800), 1.8, Brightness.light),
    ('wide-dark', const Size(1100, 760), 1.0, Brightness.dark),
  ]) {
    testWidgets('sending account page ${entry.$1}', (tester) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final capture = GlobalKey();
      await _mount(
        tester,
        _Account(),
        size: entry.$2,
        scale: entry.$3,
        brightness: entry.$4,
        capture: capture,
      );
      await tester.tap(find.byKey(const ValueKey('note-account-toggle')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      if (const bool.fromEnvironment('NOTE_RENDER_EVIDENCE')) {
        final boundary =
            capture.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        await tester.runAsync(() async {
          final image = await boundary.toImage(pixelRatio: 1);
          try {
            final bytes = await image.toByteData(
              format: ui.ImageByteFormat.png,
            );
            final file = File('build/ui-evidence/local-only82/${entry.$1}.png');
            await file.parent.create(recursive: true);
            await file.writeAsBytes(bytes!.buffer.asUint8List());
          } finally {
            image.dispose();
          }
        });
      }
    });
  }
  testWidgets(
    'library exchange confirms exact device and can stop independently',
    (tester) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final controller = _ExchangeAccount();
      await _mount(tester, controller);
      expect(find.text('笔记同步'), findsOneWidget);
      expect(tester.widget<Switch>(_exchangeToggle(_device)).value, isFalse);
      await tester.tap(_exchangeToggle(_device));
      await tester.pumpAndSettle();
      expect(find.text('开启笔记同步？'), findsOneWidget);
      expect(find.textContaining('两端均开启后'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(controller.changes, isEmpty);
      await tester.tap(_exchangeToggle(_device));
      await tester.pumpAndSettle();
      await tester.tap(find.text('开启同步'));
      await tester.pumpAndSettle();
      expect(controller.changes, [('phone-install', true)]);
      expect(find.text('等待对端'), findsOneWidget);
      expect(find.text('已同步'), findsNothing);
      await tester.tap(_exchangeToggle(_device));
      await tester.pumpAndSettle();
      expect(controller.changes.last, ('phone-install', false));
      expect(tester.widget<Switch>(_exchangeToggle(_tablet)).value, isFalse);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('pending exchange leaves refresh back and other devices usable', (
    tester,
  ) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final controller = _ExchangeAccount()..exchangeGate = Completer<void>();
    await _mount(tester, controller);
    await tester.tap(_exchangeToggle(_device));
    await tester.pumpAndSettle();
    await tester.tap(find.text('开启同步'));
    await tester.pumpAndSettle();
    expect(tester.widget<Switch>(_exchangeToggle(_device)).onChanged, isNull);
    expect(
      tester.widget<Switch>(_exchangeToggle(_tablet)).onChanged,
      isNotNull,
    );
    expect(
      tester
          .widget<IconButton>(find.byKey(const ValueKey('note-sync-back')))
          .onPressed,
      isNotNull,
    );
    await tester.tap(find.byKey(const ValueKey('note-sync-refresh')));
    await tester.pumpAndSettle();
    expect(controller.refreshes, 1);
    controller.failExchange = true;
    controller.exchangeGate!.complete();
    await tester.pumpAndSettle();
    expect(find.text('设置未完成，请重试'), findsOneWidget);
    expect(
      tester.widget<Switch>(_exchangeToggle(_device)).onChanged,
      isNotNull,
    );
    expect(tester.widget<Switch>(_exchangeToggle(_device)).value, isFalse);
    expect(tester.takeException(), isNull);
  });

  for (final entry in [
    ('narrow-light', const Size(360, 800), 1.0, Brightness.light),
    ('narrow-large-dark', const Size(360, 800), 1.8, Brightness.dark),
    ('wide-light', const Size(1100, 760), 1.0, Brightness.light),
    ('wide-large-dark', const Size(1100, 900), 1.8, Brightness.dark),
  ]) {
    testWidgets('library exchange layout ${entry.$1}', (tester) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final controller = _ExchangeAccount()
        ..states['phone-install'] = NoteExchangeState.connected
        ..states['tablet-install'] = NoteExchangeState.conflict;
      final capture = GlobalKey();
      await _mount(
        tester,
        controller,
        size: entry.$2,
        scale: entry.$3,
        brightness: entry.$4,
        capture: capture,
      );
      final heading = find.text(
        entry.$1 == 'narrow-large-dark' ? '同步\n与发送' : '同步与发送',
      );
      expect(heading, findsOneWidget);
      expect(tester.widget<Text>(heading).semanticsLabel, '同步与发送');
      expect(find.text('已连接'), findsOneWidget);
      expect(find.text('已同步'), findsNothing);
      expect(
        tester.getTopLeft(find.byKey(const ValueKey('note-sync-back'))).dy,
        greaterThanOrEqualTo(28),
      );
      await _captureExchange(tester, capture, '${entry.$1}-top');
      await tester.ensureVisible(_exchangeToggle(_tablet));
      await tester.pumpAndSettle();
      await _captureExchange(tester, capture, '${entry.$1}-devices');
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(_exchangeToggle(_device));
      await tester.tap(_exchangeToggle(_device));
      await tester.pumpAndSettle();
      await tester.tap(_exchangeToggle(_device));
      await tester.pumpAndSettle();
      await _captureExchange(tester, capture, '${entry.$1}-confirmation');
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
    });
  }
  testWidgets('settings cross-device entry opens sync and send page', (
    tester,
  ) async {
    tester.useView(const Size(1100, 900));
    final repository = await LibraryRepository.open(
      store: MemoryKeyValueStore(),
    );
    final controller = _ExchangeAccount();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildNoteTheme(Brightness.light),
        home: NoteSyncScope(
          controller: controller,
          child: SettingsScreen(repository: repository),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('note-sync-open')),
      400,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('跨设备'), findsOneWidget);
    expect(find.text('同步与发送'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('note-sync-open')));
    await tester.pumpAndSettle();
    expect(find.byType(NoteSyncPanel), findsOneWidget);
    expect(find.text('笔记同步'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await repository.close();
  });
  for (final brightness in Brightness.values) {
    testWidgets(
      'same-name installations confirm exact peer ${brightness.name}',
      (tester) async {
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        const first = NoteSyncDevice(
          deviceId: 'same-phone',
          name: '随身手机',
          platform: 'android',
          applicationId: 'note',
          installationId: 'abcdef01',
        );
        const second = NoteSyncDevice(
          deviceId: 'same-phone',
          name: '随身手机',
          platform: 'android',
          applicationId: 'note',
          installationId: 'abcdef02',
        );
        final controller = _ExchangeAccount()
          ..devices = [first, second, _tablet];
        final capture = GlobalKey();
        await _mount(
          tester,
          controller,
          size: const Size(360, 800),
          scale: 1.8,
          brightness: brightness,
          capture: capture,
        );
        const firstLabel = '随身手机 · Android · 安装 abcdef01';
        const secondLabel = '随身手机 · Android · 安装 abcdef02';
        expect(find.text(firstLabel), findsOneWidget);
        expect(find.text(secondLabel), findsOneWidget);
        expect(find.text('阅读平板 · iPadOS'), findsOneWidget);
        await tester.ensureVisible(_exchangeToggle(second));
        await tester.pumpAndSettle();
        await _captureExchange(
          tester,
          capture,
          'same-name-${brightness.name}-list',
        );
        await tester.tap(_exchangeToggle(second));
        await tester.pumpAndSettle();
        expect(find.text('开启笔记同步？'), findsOneWidget);
        expect(find.textContaining('$secondLabel\n两端均开启后'), findsOneWidget);
        await _captureExchange(
          tester,
          capture,
          'same-name-${brightness.name}-confirmation',
        );
        expect(tester.takeException(), isNull);
        await tester.tap(find.text('开启同步'));
        await tester.pumpAndSettle();
        expect(controller.changes, [('abcdef02', true)]);
        expect(tester.widget<Switch>(_exchangeToggle(first)).value, isFalse);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
