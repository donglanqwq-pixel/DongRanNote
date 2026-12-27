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
import 'package:lightweight_notes/ui/menu_motion.dart';
import 'package:lightweight_notes/data/library_repository.dart';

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
  Completer<List<NoteFileRecipient>>? recipientGate;
  @override
  bool get supportsFileDelivery => true;
  @override
  bool get supportsAccountManagement => true;
  @override
  Future<void> refresh() async {
    refreshes++;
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
    await (FontLoader('packages/lucide_icons_flutter/Lucide')..addFont(
          rootBundle.load('packages/lucide_icons_flutter/assets/lucide.ttf'),
        ))
        .load();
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
        child: child!,
      ),
      home: RepaintBoundary(
        key: capture,
        child: Scaffold(
          body: SafeArea(child: NoteSyncPanel(controller: controller)),
        ),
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

void main() {
  testWidgets('account and file recipients replace all library sync controls', (
    tester,
  ) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final controller = _Account();
    await _mount(tester, controller);
    expect(find.text('发送到设备'), findsOneWidget);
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
      tester.view.physicalSize = const Size(1100, 760);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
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
}
