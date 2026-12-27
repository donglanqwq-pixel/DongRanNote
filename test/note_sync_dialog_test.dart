import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'support/font_fixtures.dart';

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:image/image.dart' as image;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/platform/note_sync_controller.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/menu_motion.dart';
import 'package:lightweight_notes/ui/note_menu.dart' show NoteGlassSurface;
import 'package:lightweight_notes/ui/note_sync_panel.dart';
import 'package:lightweight_notes/ui/settings_screen.dart';
import 'package:lightweight_notes/data/library_repository.dart';

const device = NoteSyncDevice(
  deviceId: 'device-2',
  name: '书桌电脑',
  platform: 'windows',
  applicationId: 'note',
  installationId: 'install-2',
);

Finder sendControl(NoteSyncDevice target) => find.byKey(
  ValueKey((
    'note-sync-send',
    (
      target.deviceId,
      target.applicationId,
      target.installationId,
      target.spaceId,
    ),
  )),
);
Finder sendCheckbox(NoteSyncDevice target) =>
    find.descendant(of: sendControl(target), matching: find.byType(Checkbox));

class FakeSyncController extends NoteSyncController {
  @override
  bool supportsLocalAssociation = true;

  @override
  bool supported = true;
  @override
  bool loading = false;
  @override
  bool busy = false;
  @override
  bool registered = false;
  @override
  String? origin;
  @override
  String? deviceId = 'device-1';
  @override
  String? failure;
  @override
  List<NoteSyncDevice> devices = [device];
  @override
  List<NoteSyncDevice> targets = [];
  @override
  List<NoteSyncPendingTarget> pendingTargets = [];
  @override
  NoteSyncRelayRequest? waitingSyncRelay;
  @override
  NoteRelayDestination? relayDestination;
  final pendingConditions =
      <(String, String, String, String), NoteSyncQueueCondition>{};
  @override
  NoteSyncQueueCondition? pendingConditionFor(NoteSyncDevice device) =>
      pendingConditions[device.route];
  NoteSyncRelayRequest? approvedRelay;
  final cancellations = <NoteSyncPendingTarget>[];
  @override
  Future<void> cancelPending(NoteSyncPendingTarget pending) async {
    cancellations.add(pending);
  }

  @override
  Future<void> approveSyncRelay(NoteSyncRelayRequest request) async {
    approvedRelay = request;
  }

  @override
  Set<String> writableInstallations = {};
  @override
  int pendingCount = 0;
  @override
  int waitingAuthorization = 0;
  @override
  int waitingRecovery = 0;
  @override
  bool waitingNetwork = false;
  @override
  int conflictCount = 0;
  @override
  String? deviceName = '书房电脑';
  bool refuseRename = false;
  @override
  Future<void> renameDevice(String name) async {
    if (refuseRename) throw StateError('改名失败');
    deviceName = name;
    notifyListeners();
  }

  int exits = 0;
  @override
  Future<void> exitSync() async {
    exits++;
    registered = false;
    targets = [];
    pendingCount = 0;
    notifyListeners();
  }

  int configurations = 0,
      approvals = 0,
      synchronizations = 0,
      targetChanges = 0;
  NoteSyncEnrollment? enrolledMode;
  String? submittedSecret;
  Completer<void>? gate;
  bool failConfigure = false;
  int associations = 0;
  bool associationApproved = true;
  bool failAssociate = false;
  @override
  Future<bool> associateWithLocalGlobalSend() async {
    associations++;
    await gate?.future;
    if (failAssociate) throw StateError('关联失败，请重试');
    if (!associationApproved) return false;
    origin = 'https://sync.example.test';
    registered = true;
    notifyListeners();
    return true;
  }

  @override
  Future<void> initialize() async {}
  @override
  Future<void> configure({
    required String origin,
    required String prefix,
    required NoteSyncEnrollment mode,
    required String name,
    required String secret,
  }) async {
    configurations++;
    await gate?.future;
    if (failConfigure) throw StateError('登记失败');
    this.origin = origin;
    enrolledMode = mode;
    submittedSecret = secret;
    registered = true;
    notifyListeners();
  }

  @override
  Future<void> refresh() async {
    devices = [];
    notifyListeners();
  }

  @override
  Future<void> setTargets(Set<String> installationIds) async {
    targetChanges++;
    targets = [if (installationIds.contains(device.installationId)) device];
    notifyListeners();
  }

  @override
  Future<void> approve(String installationId) async {
    approvals++;
    writableInstallations.add(installationId);
    notifyListeners();
  }

  @override
  Future<void> synchronize() async {
    synchronizations++;
    await gate?.future;
  }

  @override
  Future<List<NoteSyncConflict>> listConflicts() async => const [
    NoteSyncConflict(
      id: 'c',
      objectId: '笔记 A',
      type: 'note',
      localRevision: 'local-content',
      remoteRevision: 'remote-content',
      baseRevision: 'base-content',
      sourceDevice: '书桌电脑',
      timestampMillis: 1,
    ),
  ];
  @override
  Future<NoteSyncVersionFile> exportVersion(String contentId) async =>
      NoteSyncVersionFile(
        Uint8List(0),
        '$contentId.dlnote',
        'application/octet-stream',
      );
  @override
  Future<void> close() async {}
}

class _InterruptedLogin extends FakeSyncController {
  _InterruptedLogin() {
    supportsLocalAssociation = false;
  }

  @override
  bool get supportsIndependentLogin => true;
  @override
  bool get initializationFailed => failure != null;
  @override
  bool get canExitSync => initializationFailed;

  @override
  Future<NoteLoginRequest?> beginLogin() async {
    failure = '本机同步身份校验失败（读取 20）';
    notifyListeners();
    throw StateError(failure!);
  }

  @override
  Future<void> exitSync() async {
    failure = null;
    await super.exitSync();
  }
}

Finder _commandStatus(String text) => find.descendant(
  of: find.byKey(const ValueKey('note-sync-command')),
  matching: find.text(text),
);

void main() {
  final visualRun = DateTime.now().microsecondsSinceEpoch;
  Future<void> open(
    WidgetTester tester,
    FakeSyncController controller, {
    bool narrow = false,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildNoteTheme(Brightness.light),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => showNoteSyncPanel(context, controller),
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
  }

  testWidgets('Escape returns from the settings sync page', (tester) async {
    await open(tester, FakeSyncController());
    expect(find.byType(NoteSyncPanel), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(NoteSyncPanel), findsNothing);
    expect(find.text('打开'), findsOneWidget);
  });

  testWidgets('failed pre-login identity allows only confirmed local reset', (
    tester,
  ) async {
    final controller = _InterruptedLogin();
    await open(tester, controller);
    final reset = find.byKey(const ValueKey('note-sync-reset'));
    expect(reset, findsNothing);
    for (final login in ['扫码登录', '账号密码登录']) {
      await tester.tap(find.text(login));
      await tester.pumpAndSettle();
      expect(find.text(controller.failure!), findsOneWidget);
      expect(reset, findsOneWidget);
      await tester.tap(reset);
      await tester.pumpAndSettle();
      expect(find.text('重置本机同步？'), findsOneWidget);
      await tester.tap(find.text(login == '扫码登录' ? '取消' : '重置'));
      await tester.pumpAndSettle();
      expect(controller.exits, login == '扫码登录' ? 0 : 1);
    }
    expect(reset, findsNothing);
    expect(find.text('扫码登录'), findsOneWidget);
    expect(find.text('账号密码登录'), findsOneWidget);
  });

  testWidgets(
    'rename through connection details preserves the old name on failure and permits retry',
    (tester) async {
      final controller = FakeSyncController()..registered = true;
      await open(tester, controller);
      for (final fail in [true, false]) {
        controller.refuseRename = fail;
        await tester.tap(find.byTooltip('连接信息'));
        await tester.pumpAndSettle();
        expect(find.text('书房电脑'), findsOneWidget);
        await tester.tap(find.byTooltip('修改本机名称'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField), '书桌旁的手机');
        await tester.tap(find.text('确定'));
        await tester.pumpAndSettle();
        expect(find.text('改名失败'), fail ? findsOneWidget : findsNothing);
        expect(controller.deviceName, fail ? '书房电脑' : '书桌旁的手机');
      }
      await tester.tap(find.byTooltip('连接信息'));
      await tester.pumpAndSettle();
      expect(find.text('书桌旁的手机'), findsOneWidget);
    },
  );

  testWidgets('leaving sync requires confirmation and permits GS association', (
    tester,
  ) async {
    final controller = FakeSyncController()
      ..registered = true
      ..pendingCount = 2;
    await open(tester, controller);
    for (final confirm in [false, true]) {
      await tester.tap(find.byTooltip('连接信息'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('退出同步'));
      await tester.pumpAndSettle();
      expect(find.textContaining('保留本地笔记'), findsOneWidget);
      await tester.tap(find.text(confirm ? '退出' : '取消'));
      await tester.pumpAndSettle();
      expect(controller.exits, confirm ? 1 : 0);
      expect(controller.pendingCount, confirm ? 0 : 2);
    }
    await tester.tap(find.text('关联 GlobalSend'));
    await tester.pumpAndSettle();
    expect(controller.associations, 1);
    expect(controller.registered, isTrue);
  });

  testWidgets(
    'settings entry requires a supported scope and reports real state',
    (tester) async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final controller = FakeSyncController()
        ..registered = true
        ..pendingCount = 3;
      Future<void> settings({bool scope = true}) async {
        final page = SettingsScreen(repository: repo);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildNoteTheme(Brightness.light),
            home: scope
                ? NoteSyncScope(controller: controller, child: page)
                : page,
          ),
        );
        await tester.pumpAndSettle();
      }

      await settings(scope: false);
      expect(find.byKey(const ValueKey('note-sync-open')), findsNothing);
      controller.supported = false;
      await settings();
      expect(find.byKey(const ValueKey('note-sync-open')), findsNothing);
      controller.supported = true;
      await settings();
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('note-sync-open')),
        300,
      );
      expect(find.text('待发 3'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('note-sync-open')));
      await tester.pumpAndSettle();
      expect(find.byType(NoteSyncPanel), findsOneWidget);
      expect(controller.approvals, 0);
    },
  );
  testWidgets(
    'device group makes send and receive distinct, hides connection identifiers and keeps page navigation',
    (tester) async {
      final controller = FakeSyncController()
        ..registered = true
        ..origin = 'https://sync.example.test';
      await open(tester, controller);
      expect(find.text('书桌电脑'), findsOneWidget);
      expect(find.text('Windows'), findsOneWidget);
      expect(find.text('windows'), findsNothing);
      expect(find.text('发送到此设备'), findsOneWidget);
      expect(find.text('接收对方修改'), findsOneWidget);
      expect(find.text('https://sync.example.test'), findsNothing);
      expect(find.text('本机：device-1'), findsNothing);
      final dialog = tester.widget<NoteSyncPanel>(find.byType(NoteSyncPanel));
      expect(dialog.controller, same(controller));
      final refresh = find.byKey(const ValueKey('note-sync-refresh'));
      expect(tester.widget<IconButton>(refresh).tooltip, '刷新设备');
      expect(tester.getSize(refresh).width, greaterThanOrEqualTo(44));
      expect(tester.getSize(refresh).height, greaterThanOrEqualTo(44));
      final info = find.byKey(const ValueKey('note-sync-info'));
      expect(tester.getCenter(info).dx, lessThan(tester.getCenter(refresh).dx));
      final send = tester.getRect(sendControl(device));
      final group = tester.getRect(
        find.byKey(
          const ValueKey((
            'note-sync-target',
            ('device-2', 'note', 'install-2', 'library'),
          )),
        ),
      );
      expect(send.right, closeTo(group.right - 12, 1));
      expect(
        tester.getCenter(find.text('书桌电脑')).dy,
        closeTo(send.center.dy, 1),
      );
      expect(send.height, greaterThanOrEqualTo(44));
      final checkboxRect = tester.getRect(sendCheckbox(device));
      final paintRight = checkboxRect.center.dx + Checkbox.width / 2;
      expect(
        tester.getRect(find.text('发送到此设备')).left - paintRight,
        inInclusiveRange(4, 6),
      );
      final receiveGroup = tester.getRect(
        find.byKey(
          const ValueKey((
            'note-sync-receive',
            ('device-2', 'note', 'install-2', 'library'),
          )),
        ),
      );
      final approvalRect = tester.getRect(
        find.widgetWithText(OutlinedButton, '允许写入'),
      );
      expect(approvalRect.right, closeTo(group.right - 12, 1));
      expect(receiveGroup.bottom, closeTo(group.bottom - 25, 1));
      final semantics = tester.ensureSemantics();
      expect(find.bySemanticsLabel('发送到此设备'), findsOneWidget);
      await tester.tap(sendControl(device));
      await tester.pumpAndSettle();
      expect(controller.targetChanges, 1);
      final node = tester.getSemantics(find.bySemanticsLabel('发送到此设备'));
      node.owner!.performAction(node.id, ui.SemanticsAction.tap);
      await tester.pumpAndSettle();
      expect(controller.targetChanges, 2);
      Focus.of(tester.element(find.text('发送到此设备'))).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pumpAndSettle();
      expect(controller.targetChanges, 3);
      semantics.dispose();
      final receive = tester.getCenter(find.text('接收对方修改'));
      final approve = tester.getCenter(
        find.widgetWithText(OutlinedButton, '允许写入'),
      );
      expect(receive.dy, closeTo(approve.dy, 1));
      expect(approve.dx, greaterThan(receive.dx));
      final approveButton = tester.widget<OutlinedButton>(
        find.widgetWithText(OutlinedButton, '允许写入'),
      );
      expect(
        approveButton.style!.foregroundColor!.resolve({}),
        NoteGlassSurface.foregroundOf(
          tester.element(find.byType(NoteSyncPanel)),
        ),
      );
      expect(
        tester.getCenter(find.byKey(const ValueKey('note-sync-back'))).dx,
        lessThan(
          tester.getCenter(find.byKey(const ValueKey('note-sync-now'))).dx,
        ),
      );
      await tester.tap(find.byKey(const ValueKey('note-sync-info')));
      await tester.pumpAndSettle();
      expect(find.text('https://sync.example.test'), findsOneWidget);
      expect(find.text('本机：device-1'), findsOneWidget);
      expect(controller.approvals, 0);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'pending targets preserve original installation and space without selecting missing peers',
    (tester) async {
      const oldSpace = NoteSyncDevice(
        deviceId: 'device-2',
        name: '旧空间',
        platform: 'Windows',
        applicationId: 'note',
        installationId: 'install-2',
        spaceId: 'old-library',
      );
      const removed = NoteSyncDevice(
        deviceId: 'device-3',
        name: '旧平板',
        platform: 'Android',
        applicationId: 'note',
        installationId: 'old-install',
      );
      const applied = NoteSyncDevice(
        deviceId: 'device-4',
        name: '已应用电脑',
        platform: 'Windows',
        applicationId: 'note',
        installationId: 'applied-install',
      );
      const cancelled = NoteSyncDevice(
        deviceId: 'device-5',
        name: '已取消目标',
        platform: 'Windows',
        applicationId: 'note',
        installationId: 'cancelled-install',
      );
      final controller = FakeSyncController()
        ..registered = true
        ..devices = [device, applied]
        ..targets = [removed]
        ..pendingTargets = const [
          NoteSyncPendingTarget(
            target: device,
            queuedCount: 2,
            receivedCount: 1,
          ),
          NoteSyncPendingTarget(target: oldSpace, unknownCount: 3),
          NoteSyncPendingTarget(target: removed, receivedCount: 2),
          // Applied/cancelled targets have no pending counters at the UI boundary.
          NoteSyncPendingTarget(target: applied),
          NoteSyncPendingTarget(target: cancelled),
        ];
      await open(tester, controller);
      expect(find.text('待发 2 · 待应用 1'), findsOneWidget);
      expect(find.text('待核对 3'), findsOneWidget);
      expect(find.text('待应用 2'), findsOneWidget);
      expect(find.text('已取消目标'), findsNothing);
      expect(find.text('已应用电脑'), findsOneWidget);
      expect(find.text('已同步'), findsNothing);
      expect(
        tester.widget<TextButton>(sendControl(oldSpace)).onPressed,
        isNull,
      );
      expect(
        tester
            .widget<OutlinedButton>(
              find.descendant(
                of: find.byKey(
                  ValueKey((
                    'note-sync-target',
                    (
                      oldSpace.deviceId,
                      oldSpace.applicationId,
                      oldSpace.installationId,
                      oldSpace.spaceId,
                    ),
                  )),
                ),
                matching: find.byType(OutlinedButton),
              ),
            )
            .onPressed,
        isNull,
      );
      expect(
        tester.widget<TextButton>(sendControl(device)).onPressed,
        isNotNull,
      );
      expect(tester.widget<Checkbox>(sendCheckbox(removed)).value, isTrue);
      expect(
        tester.widget<TextButton>(sendControl(removed)).onPressed,
        isNotNull,
      );
      await tester.ensureVisible(sendControl(removed));
      await tester.tap(sendControl(removed));
      await tester.pumpAndSettle();
      expect(controller.targets, isEmpty);
      expect(find.text('待应用 2'), findsOneWidget);
      expect(tester.widget<Checkbox>(sendCheckbox(removed)).value, isFalse);
      expect(tester.widget<TextButton>(sendControl(removed)).onPressed, isNull);
      expect(controller.approvals, 0);
      controller.pendingTargets = const [];
      controller.notifyListeners();
      await tester.pumpAndSettle();
      expect(find.text('旧平板'), findsNothing);
      expect(find.text('待核对 3'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'association runs once without manual fields and protects busy exit',
    (tester) async {
      final controller = FakeSyncController()..gate = Completer<void>();
      await open(tester, controller);
      expect(find.byType(TextFormField), findsNothing);
      expect(find.text('关联 GlobalSend'), findsOneWidget);
      final button = find.byKey(const ValueKey('note-sync-configure'));
      await tester.tap(button);
      await tester.pump();
      expect(controller.associations, 1);
      expect(tester.widget<FilledButton>(button).onPressed, isNull);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(find.byType(NoteSyncPanel), findsOneWidget);
      controller.gate!.complete();
      await tester.pumpAndSettle();
      expect(controller.registered, isTrue);
      expect(controller.configurations, 0);
      expect(find.byKey(const ValueKey('note-sync-now')), findsOneWidget);
    },
  );

  testWidgets('declining association keeps unregistered and allows retry', (
    tester,
  ) async {
    final controller = FakeSyncController()..associationApproved = false;
    await open(tester, controller);
    await tester.tap(find.byKey(const ValueKey('note-sync-configure')));
    await tester.pumpAndSettle();
    expect(controller.registered, isFalse);
    expect(controller.associations, 1);
    expect(find.textContaining('失败'), findsNothing);
    controller.associationApproved = true;
    await tester.tap(find.byKey(const ValueKey('note-sync-configure')));
    await tester.pumpAndSettle();
    expect(controller.associations, 2);
    expect(controller.registered, isTrue);
  });

  testWidgets(
    'selection never approves write and refresh retains selected missing installations',
    (tester) async {
      final controller = FakeSyncController()..registered = true;
      await open(tester, controller);
      await tester.tap(sendControl(device));
      await tester.pumpAndSettle();
      expect(controller.targets.single.installationId, device.installationId);
      expect(controller.approvals, 0);
      await tester.tap(find.byKey(const ValueKey('note-sync-refresh')));
      await tester.pumpAndSettle();
      expect(find.text('书桌电脑'), findsOneWidget);
      expect(tester.widget<Checkbox>(sendCheckbox(device)).value, isTrue);
      await tester.tap(find.text('允许写入'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('允许书桌电脑写入整个资料库？'), findsOneWidget);
      expect(controller.approvals, 0);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(controller.approvals, 0);
      await tester.tap(find.text('允许写入'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('允许写入').last);
      await tester.pumpAndSettle();
      expect(controller.approvals, 1);
      expect(find.text('已允许'), findsOneWidget);
    },
  );

  testWidgets(
    'sync blocks duplicate submission but allows closing while work continues',
    (tester) async {
      final controller = FakeSyncController()
        ..registered = true
        ..gate = Completer<void>();
      await open(tester, controller);
      expect(find.text('中继'), findsNothing);
      await tester.tap(find.widgetWithText(FilledButton, '立即同步'));
      await tester.pump();
      expect(controller.synchronizations, 1);
      expect(
        tester
            .widget<FilledButton>(find.byKey(const ValueKey('note-sync-now')))
            .onPressed,
        isNull,
      );
      await tester.tap(find.byKey(const ValueKey('note-sync-back')));
      await tester.pumpAndSettle();
      expect(find.byType(NoteSyncPanel), findsNothing);
      expect(controller.gate!.isCompleted, isFalse);
      controller.gate!.complete();
      await tester.pumpAndSettle();
      expect(controller.synchronizations, 1);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('an open panel follows recovery after an operation fails', (
    tester,
  ) async {
    final controller = FakeSyncController()
      ..failure = '连接已中断'
      ..failAssociate = true;
    await open(tester, controller);
    await tester.tap(find.byKey(const ValueKey('note-sync-configure')));
    await tester.pumpAndSettle();
    expect(controller.associations, 1);
    expect(find.text('连接已中断'), findsOneWidget);
    controller.failure = null;
    controller.notifyListeners();
    await tester.pumpAndSettle();
    expect(find.text('连接已中断'), findsNothing);
  });

  testWidgets('association failure stays inline, retries and clears on exit', (
    tester,
  ) async {
    final controller = FakeSyncController()..failAssociate = true;
    await open(tester, controller);
    await tester.tap(find.byKey(const ValueKey('note-sync-configure')));
    await tester.pumpAndSettle();
    expect(find.text('关联失败，请重试'), findsOneWidget);
    expect(controller.registered, isFalse);
    await tester.tap(find.byKey(const ValueKey('note-sync-back')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    expect(find.textContaining('关联失败'), findsNothing);
    controller.failAssociate = false;
    await tester.tap(find.byKey(const ValueKey('note-sync-configure')));
    await tester.pumpAndSettle();
    expect(controller.associations, 2);
    expect(controller.registered, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'conflicts expose read-only versions in narrow large text without selecting a winner',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.8;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final controller = FakeSyncController()
        ..registered = true
        ..conflictCount = 1;
      await open(tester, controller);
      await tester.ensureVisible(find.text('冲突 1').last);
      await tester.pump();
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('笔记 A'));
      await tester.tap(find.text('笔记 A'));
      await tester.pumpAndSettle();
      expect(find.text('本机版本'), findsOneWidget);
      expect(find.text('对方版本'), findsOneWidget);
      expect(find.text('共同基线'), findsOneWidget);
      expect(find.text('使用此版本'), findsNothing);
      expect(controller.conflictCount, 1);
      expect(tester.takeException(), isNull);
    },
  );
  test(
    'status prioritizes loading, work and failure over registered readiness',
    () {
      final controller = FakeSyncController()..registered = true;
      expect(noteSyncStatus(controller), '未选设备');
      controller.devices = [];
      expect(noteSyncStatus(controller), '未选设备');
      controller.writableInstallations.add(device.installationId);
      expect(noteSyncStatus(controller), '已就绪');
      controller.failure = '执行者已停止';
      expect(noteSyncStatus(controller), '同步异常');
      controller.busy = true;
      expect(noteSyncStatus(controller), '同步中');
      controller.loading = true;
      expect(noteSyncStatus(controller), '加载中');
      controller.loading = false;
      controller.busy = false;
      controller.registered = false;
      expect(noteSyncStatus(controller), '同步异常');
      controller.failure = null;
      expect(noteSyncStatus(controller), '未配置');
      controller.registered = true;
      controller.waitingNetwork = true;
      expect(noteSyncStatus(controller), '等待网络');
      controller.waitingNetwork = false;
      controller.waitingRecovery = 1;
      expect(noteSyncStatus(controller), '待恢复 1');
      controller.waitingRecovery = 0;
      controller.waitingAuthorization = 1;
      expect(noteSyncStatus(controller), '待授权');
      controller.waitingAuthorization = 0;
      controller.conflictCount = 2;
      expect(noteSyncStatus(controller), '冲突 2');
    },
  );

  testWidgets('device management separates new changes from queued work', (
    tester,
  ) async {
    final pending = NoteSyncPendingTarget(
      target: device,
      session: Object(),
      queuedCount: 2,
      queuedBatchIds: const ['first', 'second'],
    );
    final controller = FakeSyncController()
      ..registered = true
      ..targets = [device]
      ..pendingTargets = [pending];
    await open(tester, controller);
    Future<void> press(String label) async {
      final button = find.text(label);
      await tester.ensureVisible(button);
      await tester.pumpAndSettle();
      await tester.tap(button);
      await tester.pumpAndSettle();
    }

    await press('管理');
    await press('取消待发');
    expect(find.text('停止后续发送？'), findsOneWidget);
    expect(
      find.textContaining('「${controller.labelFor(device)}」'),
      findsOneWidget,
    );
    await press('取消');
    expect(controller.targets, [device]);
    expect(controller.cancellations, isEmpty);
    await press('取消待发');
    await press('确认停发');
    expect(controller.targets, isEmpty);
    expect(controller.cancellations, isEmpty);
    expect(find.text('取消 2 项待发？'), findsOneWidget);
    await press('停止发送');
    expect(controller.cancellations, [pending]);
  });

  testWidgets(
    'only a deselected destination can cancel the tasks in its confirmation',
    (tester) async {
      final session = Object();
      NoteSyncPendingTarget snapshot(List<String> queued) =>
          NoteSyncPendingTarget(
            target: device,
            session: session,
            queuedCount: queued.length,
            queuedBatchIds: queued,
            receivedCount: 1,
          );
      final original = snapshot(const ['one', 'two']);
      final controller = FakeSyncController()
        ..registered = true
        ..targets = [device]
        ..devices = []
        ..writableInstallations = {device.installationId}
        ..pendingTargets = [original]
        ..waitingSyncRelay = (session: session, token: 5);
      await open(tester, controller);
      expect(find.text('取消待发'), findsNothing);
      await tester.tap(sendControl(device));
      await tester.pumpAndSettle();
      expect(controller.targets, isEmpty);
      expect(controller.cancellations, isEmpty);
      expect(find.text('待发 2 · 待应用 1'), findsOneWidget);
      await tester.ensureVisible(find.text('取消待发'));
      await tester.tap(find.text('取消待发'));
      await tester.pumpAndSettle();
      expect(find.text('取消 2 项待发？'), findsOneWidget);
      expect(find.textContaining('「书桌电脑」'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(controller.cancellations, isEmpty);
      await tester.tap(find.text('取消待发'));
      await tester.pumpAndSettle();
      controller.pendingTargets = [
        snapshot(const ['one', 'two', 'new']),
      ];
      controller.notifyListeners();
      await tester.pumpAndSettle();
      expect(find.text('取消 2 项待发？'), findsOneWidget);
      await tester.tap(find.text('停止发送'));
      await tester.pumpAndSettle();
      expect(controller.cancellations.single, same(original));
      expect(controller.exits, 0);
      expect(controller.synchronizations, 0);
      expect(controller.approvedRelay, isNull);
      expect(controller.approvals, 0);
      expect(controller.writableInstallations, {device.installationId});
      expect(controller.targetChanges, 1);
      controller.pendingTargets = [snapshot(const [])];
      controller.notifyListeners();
      await tester.pumpAndSettle();
      expect(find.text('待应用 1'), findsOneWidget);
      expect(find.text('取消待发'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'relay follows its batch and target, not the selection or queue order',
    (tester) async {
      const previous = NoteSyncDevice(
        deviceId: 'phone-1',
        name: 'Android 手机',
        platform: 'android',
        applicationId: 'note',
        installationId: 'previous',
      );
      final request = (session: Object(), token: 34);
      final controller = FakeSyncController()
        ..registered = true
        ..devices = [previous, device]
        ..targets = [previous, device]
        ..pendingTargets = const [
          NoteSyncPendingTarget(
            target: previous,
            queuedCount: 8,
            queuedBatchIds: ['old', 'shared'],
          ),
        ]
        ..relayDestination = (target: previous, sequence: 17)
        ..waitingSyncRelay = request;
      await open(tester, controller);
      expect(find.text('本机：书房电脑'), findsOneWidget);
      final label = find.byKey(const ValueKey('note-sync-relay-target'));
      expect(tester.widget<Text>(label).data, previous.name);
      final relay = find.widgetWithText(FilledButton, '中继');
      expect(relay, findsOneWidget);
      expect(find.text('立即同步'), findsNothing);
      expect(controller.approvedRelay, isNull);
      expect(find.text('待发 8'), findsOneWidget);
      await tester.tap(sendControl(previous));
      await tester.pumpAndSettle();
      expect(controller.targets, [device]);
      expect(tester.widget<Text>(label).data, previous.name);
      expect(controller.approvedRelay, isNull);
      controller.pendingTargets = [
        ...controller.pendingTargets,
        const NoteSyncPendingTarget(
          target: device,
          queuedCount: 1,
          queuedBatchIds: ['shared'],
        ),
      ];
      controller.pendingConditions[previous.route] =
          NoteSyncQueueCondition.relayAvailable;
      controller.notifyListeners();
      await tester.pumpAndSettle();
      expect(find.text('可用中继'), findsWidgets);
      final pointer = await tester.startGesture(tester.getCenter(relay));
      final next = (session: request.session, token: 35);
      controller.waitingSyncRelay = next;
      controller.relayDestination = noteRelayDestination(
        pending: controller.pendingTargets,
        batchId: 'shared',
        deviceId: device.deviceId,
        sequence: 23,
      );
      controller.notifyListeners();
      await tester.pumpAndSettle();
      await pointer.up();
      expect(controller.approvedRelay, isNull);
      expect(tester.widget<Text>(label).data, device.name);
      expect(find.text('批次 23'), findsOneWidget);
      expect(_commandStatus('等待直连'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(ValueKey(('note-sync-target', device.route))),
          matching: find.text('等待直连'),
        ),
        findsOneWidget,
      );
      expect(find.text('可用中继'), findsNothing);
      await tester.tap(relay);
      await tester.pumpAndSettle();
      expect(controller.approvedRelay, next);
      expect(controller.synchronizations, 0);
      expect(controller.targetChanges, 1);
      expect(controller.approvals, 0);
      controller.waitingSyncRelay = null;
      controller.notifyListeners();
      await tester.pumpAndSettle();
      expect(relay, findsNothing);
      expect(find.widgetWithText(FilledButton, '立即同步'), findsOneWidget);
    },
  );

  testWidgets(
    'conditional motion retains outgoing widgets, reverses continuously and cancels exiting activation',
    (tester) async {
      final controller = FakeSyncController();
      await open(tester, controller);
      double height(String key) =>
          tester.getSize(find.byKey(ValueKey(key))).height;
      final gesture = await tester.startGesture(
        tester.getCenter(find.byKey(const ValueKey('note-sync-configure'))),
      );
      controller.registered = true;
      controller.notifyListeners();
      await tester.pump();
      expect(find.byType(TextFormField), findsNothing);
      expect(
        NoteMotionInteraction.enabledOf(
          tester.element(find.byKey(const ValueKey('note-sync-configure'))),
        ),
        isFalse,
      );
      await gesture.up();
      await tester.pump(const Duration(milliseconds: 55));
      expect(controller.associations, 0);
      controller.registered = false;
      controller.notifyListeners();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 220));
      expect(find.byType(TextFormField), findsNothing);
      double actionOpacity(String key) => tester
          .widget<FadeTransition>(
            find
                .ancestor(
                  of: find.byKey(ValueKey(key)),
                  matching: find.byType(FadeTransition),
                )
                .first,
          )
          .opacity
          .value;
      controller.registered = true;
      controller.notifyListeners();
      await tester.pump();
      final actionFrames = <Map<String, Object>>[];
      for (final elapsed in [0, 55, 110, 165]) {
        if (elapsed > 0) await tester.pump(const Duration(milliseconds: 55));
        final outgoing = actionOpacity('note-sync-configure');
        final incoming = actionOpacity('note-sync-now');
        expect(
          outgoing == 0 || incoming == 0,
          isTrue,
          reason:
              'Distinct commands must never paint simultaneously at $elapsed ms',
        );
        actionFrames.add({
          'elapsedMs': elapsed,
          'outgoingOpacity': outgoing,
          'incomingOpacity': incoming,
        });
      }
      await tester.pump(const Duration(milliseconds: 55));
      await tester.pump();
      if (find
          .byKey(const ValueKey('note-sync-configure'))
          .evaluate()
          .isNotEmpty) {
        expect(actionOpacity('note-sync-configure'), 0);
      }
      expect(actionOpacity('note-sync-now'), 1);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('note-sync-configure')), findsNothing);
      controller.registered = false;
      controller.notifyListeners();
      await tester.pumpAndSettle();
      controller.failure = '连接中断';
      controller.notifyListeners();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 110));
      final errorHalf = height('note-sync-error-presence');
      expect(errorHalf, greaterThan(0));
      controller.failure = null;
      controller.notifyListeners();
      await tester.pump();
      expect(find.text('连接中断'), findsOneWidget);
      expect(height('note-sync-error-presence'), closeTo(errorHalf, .01));
      await tester.pump(const Duration(milliseconds: 220));
      expect(find.text('连接中断'), findsNothing);
      controller.busy = true;
      controller.notifyListeners();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 110));
      final busyHalf = height('note-sync-busy-presence');
      expect(busyHalf, greaterThan(0));
      controller.busy = false;
      controller.notifyListeners();
      await tester.pump();
      expect(height('note-sync-busy-presence'), closeTo(busyHalf, .01));
      await tester.pumpAndSettle();
      expect(height('note-sync-busy-presence'), 0);
      expect(tester.takeException(), isNull);
      await tester.runAsync(() async {
        final file = File(
          'artifacts/reports/verification/dev80/sdk132/visual/dialog-$visualRun/motion-evidence.json',
        );
        await file.parent.create(recursive: true);
        await file.writeAsString(
          jsonEncode({
            'durationMs': 220,
            'actionFadeThroughFrames': actionFrames,
            'errorHeightAt110ms': errorHalf,
            'busyHeightAt110ms': busyHalf,
            'rapidReverseMaintainsCurrentHeight': true,
            'exitingConfigureMotionInteractionEnabled': false,
            'latePointerUpAssociationCalls': controller.associations,
            'registeredReverseWithoutManualForm': true,
            'completedBusyHeight': height('note-sync-busy-presence'),
          }),
        );
      });
    },
  );

  for (final layout in ['desktop', 'desktop-large', 'phone-large']) {
    for (final brightness in Brightness.values) {
      testWidgets('render $layout ${brightness.name} with safe area', (
        tester,
      ) async {
        final size = layout == 'phone-large'
            ? const Size(390, 844)
            : const Size(1120, 900);
        final scale = layout == 'desktop' ? 1.0 : 1.5;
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
        final controller = FakeSyncController();
        final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
        await repo.saveSettings({'adaptiveEraser': true});
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundaryKey,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildNoteTheme(brightness),
              home: NoteSyncScope(
                controller: controller,
                child: SettingsScreen(repository: repo),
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
                'artifacts/reports/verification/dev80/sdk132/visual/dialog-$visualRun/$layout-${brightness.name}-$state.jpg',
              );
              await file.parent.create(recursive: true);
              await file.writeAsBytes(image.encodeJpg(bitmap, quality: 92));
            } finally {
              rendered.dispose();
            }
          });
        }

        await tester.ensureVisible(find.text('最大放大倍率'));
        await tester.pumpAndSettle();
        await capture('eraser');
        await tester.tap(find.text('2.5×').first);
        await tester.pumpAndSettle();
        await tester.tap(find.text('4×').last);
        await tester.pumpAndSettle();
        expect(repo.settings['eraserMaxMultiplier'], 4.0);
        await tester.scrollUntilVisible(
          find.byKey(const ValueKey('note-sync-open')),
          300,
        );
        await capture('settings-unconfigured');
        controller.failure = '执行者已停止，请重试。';
        controller.notifyListeners();
        await tester.pumpAndSettle();
        expect(find.text('同步异常'), findsOneWidget);
        await capture('settings-failed');
        controller.failure = null;
        controller.notifyListeners();
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('note-sync-open')));
        await tester.pumpAndSettle();
        final dialogContext = tester.element(find.byType(NoteSyncPanel));
        expect(tester.view.padding.top, 30);
        expect(find.byType(Dialog), findsNothing);
        final page = tester.getRect(
          find.byKey(const ValueKey('note-sync-page')),
        );
        expect(page.top, 30);
        expect(page.bottom, size.height - 24);
        expect(page.left, 8);
        expect(page.right, size.width - 8);
        expect(MediaQuery.textScalerOf(dialogContext).scale(10), scale * 10);
        expect(find.byType(TextFormField), findsNothing);
        await capture('unregistered');
        controller.failAssociate = true;
        await tester.tap(find.byKey(const ValueKey('note-sync-configure')));
        await tester.pumpAndSettle();
        await capture('association-error');
        controller.failAssociate = false;
        controller.gate = Completer<void>();
        await tester.tap(find.byKey(const ValueKey('note-sync-configure')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 220));
        await capture('association-busy');
        controller.gate!.complete();
        await tester.pump();
        await capture('registration-motion-000ms');
        await tester.pump(const Duration(milliseconds: 55));
        await capture('registration-motion-055ms');
        await tester.pump(const Duration(milliseconds: 55));
        await capture('registration-motion-110ms');
        await tester.pump(const Duration(milliseconds: 55));
        await capture('registration-motion-165ms');
        await tester.pump(const Duration(milliseconds: 55));
        await capture('registration-motion-220ms');
        await tester.pumpAndSettle();
        expect(controller.registered, isTrue);
        expect(controller.approvals, 0);
        await capture('registered');
        controller.pendingTargets = const [
          NoteSyncPendingTarget(
            target: device,
            queuedCount: 1,
            queuedBatchIds: ['frozen'],
          ),
        ];
        controller.waitingSyncRelay = (session: Object(), token: 42);
        controller.relayDestination = (target: device, sequence: 128);
        controller.notifyListeners();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 110));
        await capture('relay-motion-110ms');
        await tester.pumpAndSettle();
        await capture('relay-target');
        expect(
          find.widgetWithText(FilledButton, '中继').hitTestable(),
          findsOneWidget,
        );
        if (layout != 'phone-large') {
          expect(
            tester.getCenter(_commandStatus('等待直连')).dy,
            closeTo(
              tester.getCenter(find.byKey(const ValueKey('note-sync-now'))).dy,
              1,
            ),
          );
        }
        expect(
          find.byKey(const ValueKey('note-sync-back')).hitTestable(),
          findsOneWidget,
        );
        await tester.ensureVisible(find.text('取消待发'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('取消待发'));
        await tester.pumpAndSettle();
        await capture('cancel-pending');
        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();
        expect(controller.cancellations, isEmpty);
        controller.pendingTargets = [];
        controller.waitingSyncRelay = null;
        controller.notifyListeners();
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('管理'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('管理'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 110));
        await capture('peer-opening');
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('移除设备'));
        await tester.pumpAndSettle();
        await capture('peer-expanded');
        await tester.tap(find.text('移除设备'));
        await tester.pumpAndSettle();
        await capture('peer-remove');
        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('管理'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('管理'));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('连接信息'));
        await tester.pumpAndSettle();
        await capture('details');
        expect(
          tester.getRect(find.text('退出同步')).bottom,
          lessThanOrEqualTo(size.height - 24),
        );
        await tester.tap(find.text('退出同步'));
        await tester.pumpAndSettle();
        await capture('exit');
        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();
        expect(controller.exits, 0);
        if (layout == 'phone-large') {
          expect(tester.takeException(), isNull);
          return;
        }
        final peerRect = tester.getRect(
          find.byKey(
            const ValueKey((
              'note-sync-target',
              ('device-2', 'note', 'install-2', 'library'),
            )),
          ),
        );
        final sendRect = tester.getRect(sendControl(device));
        final nameRect = tester.getRect(find.text('书桌电脑'));
        expect(sendRect.right, closeTo(peerRect.right - 13, 1));
        expect(sendRect.center.dy, closeTo(nameRect.center.dy, 1));
        final checkRect = tester.getRect(sendCheckbox(device));
        final paintGap =
            tester.getRect(find.text('发送到此设备')).left -
            (checkRect.center.dx + Checkbox.width / 2);
        expect(paintGap, inInclusiveRange(4, 6));
        final receiveRect = tester.getRect(
          find.byKey(
            const ValueKey((
              'note-sync-receive',
              ('device-2', 'note', 'install-2', 'library'),
            )),
          ),
        );
        final approveRect = tester.getRect(
          find.widgetWithText(OutlinedButton, '允许写入'),
        );
        expect(approveRect.right, closeTo(peerRect.right - 13, 1));
        expect(receiveRect.bottom, closeTo(peerRect.bottom - 25, 1));
        expect(
          tester.getCenter(find.byKey(const ValueKey('note-sync-info'))).dx,
          lessThan(
            tester
                .getCenter(find.byKey(const ValueKey('note-sync-refresh')))
                .dx,
          ),
        );
        await tester.runAsync(() async {
          await File(
            'artifacts/reports/verification/dev80/sdk132/visual/dialog-$visualRun/$layout-${brightness.name}-alignment.json',
          ).writeAsString(
            jsonEncode({
              'peer': peerRect.toString(),
              'send': sendRect.toString(),
              'name': nameRect.toString(),
              'receive': receiveRect.toString(),
              'checkboxPaintToLabelGap': paintGap,
              'minimumSendHeight': sendRect.height,
              'layout': 'same-row-right',
            }),
          );
        });
        controller.writableInstallations = {device.installationId};
        controller.notifyListeners();
        await tester.pumpAndSettle();
        await capture('registered-write-approved');
        await tester.ensureVisible(
          find.byKey(const ValueKey('note-sync-info')),
        );
        await tester.tap(find.byKey(const ValueKey('note-sync-info')));
        await tester.pumpAndSettle();
        await capture('connection-expanded');
        await tester.tap(find.text('关闭').last);
        await tester.pumpAndSettle();
        controller.writableInstallations = {};
        controller.notifyListeners();
        await tester.pumpAndSettle();
        controller.conflictCount = 1;
        controller.notifyListeners();
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('冲突 1').last);
        await tester.pump();
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('笔记 A'));
        await tester.tap(find.text('笔记 A'));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('本机版本'));
        await tester.pumpAndSettle();
        await capture('conflict-local');
        await tester.ensureVisible(find.text('共同基线'));
        await tester.pumpAndSettle();
        await capture('conflict-baseline');
        expect(controller.conflictCount, 1);
        expect(controller.approvals, 0);
        controller.deviceId = '5a1f0ca7-223f-4d95-a894-d80e46b9d322';
        controller.devices = const [
          NoteSyncDevice(
            deviceId: 'peer-device',
            name: '书桌电脑',
            platform: 'Windows',
            applicationId: 'com.donglan.dongrannote',
            installationId: 'd7267ac3-1659-4bc9-8d5e-8eceba8300ff',
          ),
          NoteSyncDevice(
            deviceId: 'peer-device',
            name: '书桌电脑',
            platform: 'Windows',
            applicationId: 'com.donglan.dongrannote',
            installationId: 'ef4f96ed-0d3a-4ef3-9bd6-f36c1a4eceaf',
          ),
        ];
        controller.conflictCount = 0;
        controller.notifyListeners();
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('书桌电脑').first);
        await tester.pumpAndSettle();
        expect(find.byType(Checkbox), findsNWidgets(2));
        await capture('multiple-installations');
        controller.pendingTargets = [
          NoteSyncPendingTarget(
            target: controller.devices.first,
            queuedCount: 2,
            receivedCount: 1,
            unknownCount: 1,
          ),
          const NoteSyncPendingTarget(
            target: NoteSyncDevice(
              deviceId: 'retired-device',
              name: '旧平板',
              platform: 'Android',
              applicationId: 'com.donglan.dongrannote',
              installationId: 'ec5c4d79-aae1-4490-aedb-55991867379a',
            ),
            receivedCount: 3,
          ),
        ];
        controller.notifyListeners();
        await tester.pump();
        await capture('target-progress-motion-000ms');
        await tester.pump(const Duration(milliseconds: 110));
        await capture('target-progress-motion-110ms');
        await tester.pump(const Duration(milliseconds: 110));
        await capture('target-progress-motion-220ms');
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('待发 2 · 待应用 1 · 待核对 1'));
        await tester.pumpAndSettle();
        await capture('target-progress');
        await tester.ensureVisible(find.text('待应用 3'));
        await tester.pumpAndSettle();
        await capture('removed-target-progress');
        await tester.tap(
          find.descendant(
            of: find.byType(NoteSyncPanel),
            matching: find.byKey(const ValueKey('note-sync-back')),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(NoteSyncPanel), findsNothing);
        expect(tester.takeException(), isNull);
      });
    }
  }
}
