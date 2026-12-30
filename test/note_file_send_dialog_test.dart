import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/platform/note_sync_controller.dart';
import 'package:lightweight_notes/ui/file_delivery_actions.dart';
import 'package:lightweight_notes/ui/note_file_send_dialog.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/note_dialog_route.dart';

import 'support/test_view.dart';
import 'support/font_fixtures.dart';

import 'support/file_account_controller.dart';

const recipient = NoteFileRecipient(
  deviceId: 'desk',
  name: '书桌电脑',
  platform: 'windows',
  applicationId: noteGlobalSendApplicationId,
  installationId: 'gs-install',
);
const second = NoteFileRecipient(
  deviceId: 'desk',
  name: '书桌电脑',
  platform: 'windows',
  applicationId: noteGlobalSendApplicationId,
  installationId: 'gs-install-2',
);
PreparedNoteFile exported() => PreparedNoteFile(
  bytes: Uint8List.fromList([1, 2, 3]),
  filename: '课堂笔记.dlnote',
  mimeType: 'application/octet-stream',
);

class FileController extends FakeFileAccountController {
  FileController() {
    registered = true;
  }
  @override
  bool supportsFileDelivery = true;
  List<NoteFileRecipient> recipients = [recipient, second];
  final records = <String, NoteFileTransfer>{};
  final calls = <(String, NoteFileRecipient, Uint8List)>[];
  final cancelledFileIds = <String>[];
  bool fail = false, lookupFails = false, catalogFails = false;
  Completer<List<NoteFileRecipient>>? catalogGate;
  Completer<List<NoteFileTransfer>>? historyGate;
  Completer<NoteFileTransfer>? sendGate;
  List<NoteFileRecipient> cachedRecipients = [];
  int catalogCalls = 0, statusReads = 0;
  @override
  List<NoteFileRecipient> get cachedFileRecipients => cachedRecipients;
  NoteFileDeliveryStage resultStage = NoteFileDeliveryStage.queued;
  @override
  Future<List<NoteFileRecipient>> fileRecipients() async {
    catalogCalls++;
    if (catalogFails) throw StateError('离线');
    return catalogGate?.future ?? [...recipients];
  }

  @override
  Future<List<NoteFileTransfer>> fileTransfers() async =>
      historyGate?.future ?? records.values.toList();
  @override
  Future<NoteFileTransfer?> fileTransfer(String requestId) async {
    statusReads++;
    if (lookupFails) throw StateError('暂不可查询');
    return records[requestId];
  }

  @override
  Future<NoteFileTransfer> sendFile({
    required String requestId,
    required NoteFileRecipient recipient,
    required Uint8List bytes,
    required String filename,
    required String mimeType,
  }) async {
    calls.add((requestId, recipient, bytes));
    if (fail) throw StateError('接纳失败');
    if (sendGate != null) return sendGate!.future;
    return records[requestId] = NoteFileTransfer(
      requestId: requestId,
      recipient: recipient,
      stage: resultStage,
    );
  }

  @override
  Future<void> cancelFileTransfer(String id) async {
    cancelledFileIds.add(id);
    records[id] = NoteFileTransfer(
      requestId: id,
      recipient: records[id]!.recipient,
      stage: NoteFileDeliveryStage.cancelled,
    );
  }
}

Finder target([NoteFileRecipient value = recipient]) =>
    find.byKey(ValueKey(('file-recipient', value.key)));
Future<void> open(
  WidgetTester tester,
  FileController controller, {
  Future<PreparedNoteFile?> Function(bool)? prepare,
  VoidCallback? delivered,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: buildNoteTheme(Brightness.light),
      home: NoteSyncScope(
        controller: controller,
        child: Scaffold(
          body: FileDeliveryActions(
            prepare: prepare ?? (_) async => exported(),
            onDelivered: (_) => delivered?.call(),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.text('发送到设备'));
  await tester.pumpAndSettle();
}

Future<void> selectAndSend(WidgetTester tester) async {
  await tester.tap(target());
  await tester.pump();
  await tester.tap(find.text('发送'));
  await tester.pumpAndSettle();
}

Future<void> confirmCancellation(WidgetTester tester) async {
  await tester.pumpAndSettle();
  await tester.tap(find.text('停止发送'));
  await tester.pumpAndSettle();
}

Future<void> disposePanel(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pumpAndSettle();
}

void main() {
  Future<void> openDirect(
    WidgetTester tester,
    FileController c, {
    bool closeOnSubmitted = false,
    Future<PreparedNoteFile?> Function()? prepareSelection,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showNoteDialog<bool>(
                context: context,
                barrierDismissible: false,
                builder: (_) => NoteFileSendDialog(
                  controller: c,
                  prepare: prepareSelection ?? () async => exported(),
                  prepareOnSelection: prepareSelection != null,
                  sourceIsActive: () => true,
                  closeOnSubmitted: closeOnSubmitted,
                ),
              ),
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    // Directory completion can start a second, independent row transition.
    await tester.pump(const Duration(milliseconds: 240));
  }

  testWidgets(
    'cached recipients send while both reads stall; refresh keeps selection',
    (tester) async {
      final c = FileController()
        ..cachedRecipients = [recipient]
        ..catalogGate = Completer<List<NoteFileRecipient>>()
        ..historyGate = Completer<List<NoteFileTransfer>>();
      await openDirect(tester, c);
      expect(c.catalogCalls, 0);
      await tester.tap(target());
      await tester.pump();
      await tester.tap(find.byTooltip('刷新设备'));
      await tester.pump();
      expect(c.catalogCalls, 1);
      expect(target(), findsOneWidget);
      await tester.tap(find.text('发送'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(c.calls, hasLength(1));
      expect(find.text('已排队'), findsOneWidget);
      await tester.pump(const Duration(seconds: 11));
      await tester.pumpAndSettle();
      expect(find.text('读取设备超时，请刷新重试'), findsOneWidget);
      expect(
        tester
            .widget<IconButton>(
              find.byWidgetPredicate(
                (widget) => widget is IconButton && widget.tooltip == '刷新设备',
              ),
            )
            .onPressed,
        isNotNull,
      );
      c.catalogGate = null;
      c.historyGate = null;
      await tester.tap(find.byTooltip('刷新设备'));
      await tester.pumpAndSettle();
      expect(find.text('读取设备超时，请刷新重试'), findsNothing);
      expect(find.text('已排队'), findsOneWidget);
      await disposePanel(tester);
    },
  );

  testWidgets(
    'empty cache times out both reads and late directory cannot replace retry',
    (tester) async {
      final stale = Completer<List<NoteFileRecipient>>();
      final c = FileController()
        ..catalogGate = stale
        ..historyGate = Completer<List<NoteFileTransfer>>();
      await openDirect(tester, c);
      expect(c.catalogCalls, 1);
      await tester.pump(const Duration(seconds: 11));
      await tester.pumpAndSettle();
      expect(find.text('读取设备超时，请刷新重试'), findsOneWidget);
      expect(find.byTooltip('读取发送记录超时，请刷新重试'), findsOneWidget);
      c.catalogGate = null;
      c.historyGate = null;
      c.recipients = [second];
      await tester.tap(find.byTooltip('刷新设备'));
      await tester.pumpAndSettle();
      stale.complete([recipient]);
      await tester.pumpAndSettle();
      expect(target(second), findsOneWidget);
      expect(target(), findsNothing);
      await disposePanel(tester);
    },
  );

  testWidgets('capture preparation survives target changes without sending', (
    tester,
  ) async {
    final c = FileController();
    final bytes = Completer<PreparedNoteFile>();
    var prepares = 0;
    await openDirect(
      tester,
      c,
      prepareSelection: () {
        prepares++;
        return bytes.future;
      },
    );
    expect(prepares, 0);
    await tester.tap(target());
    await tester.pump();
    await tester.tap(target(second));
    await tester.pump();
    expect(prepares, 1);
    expect(c.calls, isEmpty);
    await tester.tap(find.text('发送'));
    await tester.pump();
    expect(c.calls, isEmpty);
    bytes.complete(exported());
    await tester.pumpAndSettle();
    expect(prepares, 1);
    expect(c.calls.single.$2.key, second.key);
    await disposePanel(tester);
  });

  testWidgets('late history does not erase newly sent or cancelled task', (
    tester,
  ) async {
    final history = Completer<List<NoteFileTransfer>>();
    final c = FileController()
      ..cachedRecipients = [recipient]
      ..historyGate = history;
    await openDirect(tester, c);
    await tester.tap(target());
    await tester.pump();
    await tester.tap(find.text('发送'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.text('取消发送'));
    await confirmCancellation(tester);
    await tester.pump();
    history.complete([]);
    await tester.pumpAndSettle();
    expect(find.text('已取消'), findsOneWidget);
    expect(c.calls, hasLength(1));
    await disposePanel(tester);
  });

  for (final closeBeforeResult in [false, true]) {
    testWidgets(
      'slow admission releases close without resubmit; close=$closeBeforeResult',
      (tester) async {
        final send = Completer<NoteFileTransfer>();
        final c = FileController()..sendGate = send;
        await openDirect(tester, c, closeOnSubmitted: true);
        await tester.tap(target());
        await tester.pump();
        await tester.tap(find.text('发送'));
        await tester.pump();
        expect(c.calls, hasLength(1));
        await tester.pump(const Duration(seconds: 16));
        await tester.pumpAndSettle();
        expect(find.text('提交待核对'), findsOneWidget);
        expect(
          tester
              .widget<FilledButton>(find.widgetWithText(FilledButton, '发送'))
              .onPressed,
          isNull,
        );
        expect(
          tester
              .widget<TextButton>(find.widgetWithText(TextButton, '关闭'))
              .onPressed,
          isNotNull,
        );
        await tester.pump(const Duration(seconds: 3));
        expect(c.calls, hasLength(1));
        if (closeBeforeResult) {
          await tester.tap(find.text('关闭'));
          await tester.pumpAndSettle();
        }
        send.complete(
          NoteFileTransfer(
            requestId: c.calls.single.$1,
            recipient: recipient,
            stage: NoteFileDeliveryStage.queued,
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(NoteFileSendDialog), findsNothing);
        expect(find.text('打开'), findsOneWidget);
        expect(c.calls, hasLength(1));
        expect(c.cancelledFileIds, isEmpty);
        expect(tester.takeException(), isNull);
        await disposePanel(tester);
      },
    );
  }

  testWidgets('recipient platform icons retain the selected check', (
    tester,
  ) async {
    const phone = NoteFileRecipient(
      deviceId: 'phone',
      name: '手机',
      platform: 'android',
      applicationId: noteGlobalSendApplicationId,
      installationId: 'phone-gs',
    );
    const pad = NoteFileRecipient(
      deviceId: 'pad',
      name: '平板',
      platform: 'ipados',
      applicationId: noteGlobalSendApplicationId,
      installationId: 'pad-gs',
    );
    final c = FileController()..recipients = [recipient, phone, pad];
    await open(tester, c);
    Finder icon(NoteFileRecipient r, IconData data) =>
        find.descendant(of: target(r), matching: find.byIcon(data));
    expect(icon(recipient, LucideIcons.monitor), findsOneWidget);
    expect(icon(phone, LucideIcons.smartphone), findsOneWidget);
    expect(icon(pad, LucideIcons.tablet), findsOneWidget);
    await tester.tap(target(phone));
    await tester.pump();
    expect(icon(phone, LucideIcons.circleCheck), findsOneWidget);
    expect(icon(phone, LucideIcons.smartphone), findsNothing);
    await tester.tap(target(recipient));
    await tester.pump();
    expect(icon(phone, LucideIcons.smartphone), findsOneWidget);
    await disposePanel(tester);
  });

  for (final historyAlreadyTimedOut in [false, true]) {
    testWidgets(
      'submission retires history feedback; timedOut=$historyAlreadyTimedOut',
      (tester) async {
        final history = Completer<List<NoteFileTransfer>>();
        final send = Completer<NoteFileTransfer>();
        final c = FileController()
          ..cachedRecipients = [recipient]
          ..historyGate = history
          ..sendGate = send;
        await openDirect(tester, c);
        if (historyAlreadyTimedOut) {
          await tester.pump(const Duration(seconds: 11));
          await tester.pumpAndSettle();
          expect(find.byTooltip('读取发送记录超时，请刷新重试'), findsOneWidget);
        }
        await tester.tap(target());
        await tester.pump();
        await tester.tap(find.text('发送'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 240));
        expect(c.calls, hasLength(1));
        expect(
          find.byKey(const ValueKey('file-history-loading')),
          findsNothing,
        );
        expect(find.byTooltip('读取发送记录超时，请刷新重试'), findsNothing);
        await tester.pump(const Duration(seconds: 16));
        await tester.pumpAndSettle();
        expect(find.text('提交待核对'), findsOneWidget);
        expect(find.text('仍在确认发送结果，可关闭面板；请勿重复发送。'), findsOneWidget);
        expect(find.byTooltip('读取发送记录超时，请刷新重试'), findsNothing);
        // A manual device refresh must not restart history while admission waits.
        await tester.tap(find.byTooltip('刷新设备'));
        await tester.pumpAndSettle();
        history.completeError(StateError('迟到的历史错误'));
        await tester.pumpAndSettle();
        expect(find.textContaining('迟到的历史错误'), findsNothing);
        expect(
          find.byKey(const ValueKey('file-history-loading')),
          findsNothing,
        );
        expect(c.calls, hasLength(1));
        expect(
          tester
              .widget<FilledButton>(find.widgetWithText(FilledButton, '发送'))
              .onPressed,
          isNull,
        );
        send.complete(
          NoteFileTransfer(
            requestId: c.calls.single.$1,
            recipient: recipient,
            stage: NoteFileDeliveryStage.queued,
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('已排队'), findsOneWidget);
        expect(find.text('提交待核对'), findsNothing);
        await disposePanel(tester);
      },
    );
  }

  testWidgets(
    'select exact installation before prepare; queued is not saved/share',
    (tester) async {
      final c = FileController();
      var prepares = 0, delivered = 0;
      await open(
        tester,
        c,
        prepare: (share) async {
          expect(share, isTrue);
          prepares++;
          return exported();
        },
        delivered: () => delivered++,
      );
      expect(prepares, 0);
      expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, '发送'))
            .onPressed,
        isNull,
      );
      await tester.tap(target(second));
      await tester.pump();
      await tester.tap(find.text('发送'));
      await tester.pumpAndSettle();
      expect(prepares, 1);
      expect(c.calls.single.$2.key, second.key);
      expect(find.text('已排队'), findsOneWidget);
      expect(find.text('已保存'), findsNothing);
      expect(delivered, 0);
      final id = c.calls.single.$1;
      c.records[id] = NoteFileTransfer(
        requestId: id,
        recipient: second,
        stage: NoteFileDeliveryStage.saved,
      );
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(find.text('已保存'), findsOneWidget);
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
      expect(c.cancelledFileIds, isEmpty);
      await disposePanel(tester);
    },
  );
  testWidgets('cancel acts on original id and refreshed real stage', (
    tester,
  ) async {
    final c = FileController();
    await open(tester, c);
    await selectAndSend(tester);
    final id = c.calls.single.$1;
    await tester.tap(find.text('取消发送'));
    await confirmCancellation(tester);
    await tester.pumpAndSettle();
    expect(c.cancelledFileIds, [id]);
    expect(find.text('已取消'), findsOneWidget);
    await disposePanel(tester);
  });
  testWidgets(
    'failed admission retries same request, installation and identical bytes',
    (tester) async {
      final c = FileController()..fail = true;
      var prepares = 0;
      await open(
        tester,
        c,
        prepare: (_) async {
          prepares++;
          return exported();
        },
      );
      await selectAndSend(tester);
      c.fail = false;
      await tester.tap(find.text('重试发送'));
      await tester.pumpAndSettle();
      expect(prepares, 1);
      expect(c.calls.length, 2);
      expect(c.calls[0].$1, c.calls[1].$1);
      expect(identical(c.calls[0].$3, c.calls[1].$3), isTrue);
      expect(c.calls[0].$2.key, c.calls[1].$2.key);
      await disposePanel(tester);
    },
  );
  testWidgets('a terminal receipt stops observing the original file', (tester) async {
    final controller = FileController();
    await open(tester, controller);
    await selectAndSend(tester);
    final id = controller.calls.single.$1;
    controller.records[id] = NoteFileTransfer(
      requestId: id,
      recipient: recipient,
      stage: NoteFileDeliveryStage.saved,
    );
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(find.text('已保存'), findsOneWidget);
    final reads = controller.statusReads;
    await tester.pump(const Duration(seconds: 5));
    expect(controller.statusReads, reads);
    await disposePanel(tester);
  });

  testWidgets('recovery observes original task without resubmitting', (
    tester,
  ) async {
    final c = FileController()..resultStage = NoteFileDeliveryStage.recovery;
    await open(tester, c);
    await selectAndSend(tester);
    expect(find.text('提交待核对'), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(c.calls.length, 1);
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '发送'))
          .onPressed,
      isNull,
    );
    await disposePanel(tester);
  });
  testWidgets(
    'recovery confirmed absent retries original request bytes and recipient',
    (tester) async {
      final c = FileController()..resultStage = NoteFileDeliveryStage.recovery;
      var prepares = 0;
      await open(
        tester,
        c,
        prepare: (_) async {
          prepares++;
          return exported();
        },
      );
      await selectAndSend(tester);
      final original = c.calls.single;
      c.records.remove(original.$1);
      c.lookupFails = true;
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(find.text('重试发送'), findsNothing);
      expect(find.text('提交待核对'), findsOneWidget);
      c.lookupFails = false;
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(find.text('重试发送'), findsOneWidget);
      c.resultStage = NoteFileDeliveryStage.queued;
      await tester.tap(find.text('重试发送'));
      await tester.pumpAndSettle();
      expect(c.calls.length, 2);
      expect(prepares, 1);
      expect(c.calls.last.$1, original.$1);
      expect(c.calls.last.$2.key, original.$2.key);
      expect(identical(c.calls.last.$3, original.$3), isTrue);
      await disposePanel(tester);
    },
  );

  for (final stage in [
    NoteFileDeliveryStage.queued,
    NoteFileDeliveryStage.received,
  ]) {
    testWidgets(
      'confirmed $stage never resubmits after a transient missing lookup',
      (tester) async {
        final c = FileController()
          ..resultStage = NoteFileDeliveryStage.recovery;
        await open(tester, c);
        await selectAndSend(tester);
        final id = c.calls.single.$1;
        c.records[id] = NoteFileTransfer(
          requestId: id,
          recipient: recipient,
          stage: stage,
        );
        await tester.pump(const Duration(seconds: 1));
        await tester.pumpAndSettle();
        c.records.remove(id);
        await tester.pump(const Duration(seconds: 1));
        await tester.pumpAndSettle();
        expect(find.text('重试发送'), findsNothing);
        expect(c.calls.length, 1);
        expect(
          tester
              .widget<FilledButton>(find.widgetWithText(FilledButton, '发送'))
              .onPressed,
          isNull,
        );
        await disposePanel(tester);
      },
    );
  }

  testWidgets(
    'recipient order groups device name and id before GlobalSend priority',
    (tester) async {
      const otherOnDesk = NoteFileRecipient(
        deviceId: 'desk',
        name: 'A device',
        platform: 'windows',
        applicationId: 'other',
        installationId: 'a',
      );
      const gsOnDesk = NoteFileRecipient(
        deviceId: 'desk',
        name: 'A device',
        platform: 'windows',
        applicationId: noteGlobalSendApplicationId,
        installationId: 'z',
      );
      const sameNameOtherDevice = NoteFileRecipient(
        deviceId: 'z-desk',
        name: 'A device',
        platform: 'windows',
        applicationId: noteGlobalSendApplicationId,
        installationId: 'a',
      );
      const laterDevice = NoteFileRecipient(
        deviceId: 'b',
        name: 'B device',
        platform: 'windows',
        applicationId: noteGlobalSendApplicationId,
        installationId: 'a',
      );
      final c = FileController()
        ..recipients = [
          laterDevice,
          sameNameOtherDevice,
          otherOnDesk,
          gsOnDesk,
        ];
      await open(tester, c);
      final rows = tester
          .widgetList<TextButton>(find.byType(TextButton))
          .map((e) => e.key)
          .whereType<ValueKey<(String, String)>>()
          .toList();
      expect(rows, [
        for (final r in [
          gsOnDesk,
          otherOnDesk,
          sameNameOtherDevice,
          laterDevice,
        ])
          ValueKey(('file-recipient', r.key)),
      ]);
      await disposePanel(tester);
    },
  );

  testWidgets('source close during generation prevents late SDK admission', (
    tester,
  ) async {
    final c = FileController();
    final ready = Completer<PreparedNoteFile?>();
    var active = true;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: NoteFileSendDialog(
            controller: c,
            prepare: () => ready.future,
            sourceIsActive: () => active,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(target());
    await tester.pump();
    await tester.tap(find.text('发送'));
    await tester.pump();
    active = false;
    ready.complete(exported());
    await tester.pumpAndSettle();
    expect(c.calls, isEmpty);
    await disposePanel(tester);
  });
  testWidgets('null generation never admits a task', (tester) async {
    final c = FileController();
    await open(tester, c, prepare: (_) async => null);
    await selectAndSend(tester);
    expect(c.calls, isEmpty);
    await disposePanel(tester);
  });
  testWidgets(
    'dynamic capability exit blocks late pointer and reverses without gap',
    (tester) async {
      final c = FileController();
      await tester.pumpWidget(
        MaterialApp(
          home: NoteSyncScope(
            controller: c,
            child: Scaffold(
              body: FileDeliveryActions(prepare: (_) async => exported()),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final gesture = await tester.startGesture(
        tester.getCenter(find.text('发送到设备')),
      );
      c.supportsFileDelivery = false;
      c.notifyListeners();
      await tester.pump();
      await gesture.up();
      await tester.pump(const Duration(milliseconds: 110));
      expect(find.byType(NoteFileSendDialog), findsNothing);
      c.supportsFileDelivery = true;
      c.notifyListeners();
      await tester.pump();
      await tester.pumpAndSettle();
      expect(find.text('发送到设备'), findsOneWidget);
      c.supportsFileDelivery = false;
      c.notifyListeners();
      await tester.pumpAndSettle();
      expect(find.text('发送到设备'), findsNothing);
      expect(find.text('分享'), findsOneWidget);
      expect(find.text('保存文件'), findsOneWidget);
      await disposePanel(tester);
    },
  );

  testWidgets('offline catalog preserves local task viewing and cancellation', (
    tester,
  ) async {
    final c = FileController()..catalogFails = true;
    c.records['original'] = const NoteFileTransfer(
      requestId: 'original',
      recipient: recipient,
      stage: NoteFileDeliveryStage.received,
    );
    await open(tester, c);
    await tester.tap(find.byKey(const ValueKey('file-history-toggle')));
    await tester.pumpAndSettle();
    expect(find.text('对方已接收'), findsOneWidget);
    await tester.tap(find.text('取消发送'));
    await confirmCancellation(tester);
    await tester.pumpAndSettle();
    expect(c.cancelledFileIds, ['original']);
    expect(find.text('已取消'), findsOneWidget);
    await disposePanel(tester);
  });

  testWidgets('slow online catalog does not block original local task', (
    tester,
  ) async {
    final c = FileController()
      ..catalogGate = Completer<List<NoteFileRecipient>>();
    c.records['original'] = const NoteFileTransfer(
      requestId: 'original',
      recipient: recipient,
      stage: NoteFileDeliveryStage.queued,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: NoteFileSendDialog(
            controller: c,
            prepare: () async => exported(),
            sourceIsActive: () => true,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 240));
    await tester.tap(find.byKey(const ValueKey('file-history-toggle')));
    await tester.pumpAndSettle();
    expect(find.text('已排队'), findsOneWidget);
    await tester.tap(find.text('取消发送'));
    await confirmCancellation(tester);
    await tester.pump();
    expect(c.cancelledFileIds, ['original']);
    c.catalogGate!.complete([recipient]);
    await tester.pumpAndSettle();
    expect(find.text('已取消'), findsOneWidget);
    await disposePanel(tester);
  });

  testWidgets(
    'actual parent removal while child prepares prevents late admission',
    (tester) async {
      final c = FileController();
      final ready = Completer<PreparedNoteFile?>();
      var visible = true;
      late StateSetter update;
      await tester.pumpWidget(
        MaterialApp(
          home: NoteSyncScope(
            controller: c,
            child: Scaffold(
              body: StatefulBuilder(
                builder: (context, setState) {
                  update = setState;
                  return visible
                      ? FileDeliveryActions(prepare: (_) => ready.future)
                      : const SizedBox.shrink();
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('发送到设备'));
      await tester.pumpAndSettle();
      await tester.tap(target());
      await tester.pump();
      await tester.tap(find.text('发送'));
      await tester.pump();
      update(() => visible = false);
      await tester.pump();
      ready.complete(exported());
      await tester.pumpAndSettle();
      expect(c.calls, isEmpty);
      await disposePanel(tester);
    },
  );

  testWidgets('prepare error remains retryable after local observation tick', (
    tester,
  ) async {
    final c = FileController();
    var attempts = 0;
    await open(
      tester,
      c,
      prepare: (_) async {
        if (attempts++ == 0) throw StateError('生成失败');
        return exported();
      },
    );
    await selectAndSend(tester);
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    await tester.tap(find.text('发送'));
    await tester.pumpAndSettle();
    expect(c.calls.length, 1);
    expect(attempts, 2);
    await disposePanel(tester);
  });

  testWidgets(
    'cancel retirement blocks late pointer across status animation frames',
    (tester) async {
      final c = FileController();
      await open(tester, c);
      await selectAndSend(tester);
      final id = c.calls.single.$1;
      final gesture = await tester.startGesture(
        tester.getCenter(find.text('取消发送')),
      );
      c.records[id] = NoteFileTransfer(
        requestId: id,
        recipient: recipient,
        stage: NoteFileDeliveryStage.saved,
      );
      await tester.pump(const Duration(seconds: 1));
      await gesture.up();
      for (final frame in [1, 54, 55, 110]) {
        await tester.pump(Duration(milliseconds: frame));
        expect(tester.takeException(), isNull);
      }
      expect(c.cancelledFileIds, isEmpty);
      expect(find.text('已保存'), findsOneWidget);
      await tester.pumpAndSettle();
      expect(find.text('取消发送'), findsNothing);
      await disposePanel(tester);
    },
  );

  testWidgets('history hides random ids and uses local send time and platform', (
    tester,
  ) async {
    final c = FileController();
    final time = DateTime(2026, 12, 24, 15, 6, 7);
    final id =
        'note-export_${time.microsecondsSinceEpoch.toRadixString(36)}_random123';
    for (final request in [id, 'unparseable-original']) {
      c.records[request] = NoteFileTransfer(
        requestId: request,
        recipient: recipient,
        stage: NoteFileDeliveryStage.queued,
      );
    }
    await open(tester, c);
    expect(find.text('已排队'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('file-history-toggle')));
    await tester.pumpAndSettle();
    expect(find.text('1 个文件 · 2026-12-24 15:06:07'), findsOneWidget);
    expect(find.text('1 个文件'), findsOneWidget);
    expect(find.textContaining('random123'), findsNothing);
    expect(find.text('Windows · 书桌电脑 · GlobalSend'), findsNWidgets(2));
    final cancel = find.descendant(
      of: find.byKey(ValueKey(('file-transfer', id))),
      matching: find.text('取消发送'),
    );
    await tester.ensureVisible(cancel);
    await tester.tap(cancel);
    await confirmCancellation(tester);
    await tester.pumpAndSettle();
    expect(c.cancelledFileIds, [id]);
    await disposePanel(tester);
  });

  testWidgets('closing cancellation confirmation preserves the original task', (
    tester,
  ) async {
    final c = FileController();
    await open(tester, c);
    await selectAndSend(tester);
    final id = c.calls.single.$1;
    await tester.tap(find.text('取消发送'));
    await tester.pumpAndSettle();
    expect(find.text('取消发送？'), findsOneWidget);
    expect(
      find.textContaining('\nWindows · 书桌电脑 · GlobalSend'),
      findsOneWidget,
    );
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(c.cancelledFileIds, isEmpty);
    expect(c.records[id]!.stage, NoteFileDeliveryStage.queued);
    await tester.tap(find.text('取消发送'));
    await confirmCancellation(tester);
    expect(c.cancelledFileIds, [id]);
    await disposePanel(tester);
  });

  for (final width in [320.0, 1000.0]) {
    for (final expanded in [false, true]) {
      for (final timeout in [false, true]) {
        testWidgets(
          'late history preserves same-name platform target width=$width expanded=$expanded timeout=$timeout',
          (tester) async {
            tester.useView(Size(width, 800));
            const phone = NoteFileRecipient(
              deviceId: 'android',
              name: '书桌电脑',
              platform: 'android',
              applicationId: noteGlobalSendApplicationId,
              installationId: 'phone',
            );
            final history = Completer<List<NoteFileTransfer>>();
            final c = FileController()
              ..recipients = [recipient, phone]
              ..historyGate = history;
            await openDirect(tester, c);
            if (expanded) {
              await tester.tap(
                find.byKey(const ValueKey('file-history-toggle')),
              );
              await tester.pump();
              await tester.pump(const Duration(milliseconds: 240));
            }
            final before = tester.getRect(target(phone));
            final windows = tester.getRect(target());
            if (timeout) {
              await tester.pump(const Duration(seconds: 11));
              await tester.pump(const Duration(milliseconds: 240));
              expect(find.byTooltip('读取发送记录超时，请刷新重试'), findsOneWidget);
              expect(
                tester.getRect(target(phone)).top,
                closeTo(before.top, .001),
              );
              expect(tester.getRect(target(phone)).size, before.size);
              c.historyGate = null;
              c.records['old1'] = const NoteFileTransfer(
                requestId: 'old1',
                recipient: recipient,
                stage: NoteFileDeliveryStage.queued,
              );
              await tester.tap(find.byTooltip('重试读取发送记录'));
              await tester.pump();
            }
            history.complete([
              for (final id in ['old1', 'old2'])
                NoteFileTransfer(
                  requestId: id,
                  recipient: recipient,
                  stage: NoteFileDeliveryStage.queued,
                ),
            ]);
            for (final ms in [1, 54, 55, 110, 240]) {
              await tester.pump(Duration(milliseconds: ms));
              expect(
                tester.getRect(target(phone)).top,
                closeTo(before.top, .001),
              );
              expect(tester.getRect(target(phone)).size, before.size);
              expect(tester.getRect(target()).top, closeTo(windows.top, .001));
              expect(tester.getRect(target()).size, windows.size);
              expect(tester.takeException(), isNull);
            }
            await tester.tapAt(before.center);
            await tester.pump();
            await tester.tap(find.text('发送'));
            await tester.pumpAndSettle();
            expect(c.calls.single.$2.key, phone.key);
            // The just-submitted task is visible even with history folded.
            expect(find.text('课堂笔记.dlnote'), findsOneWidget);
            final currentCancel = find.descendant(
              of: find.byKey(ValueKey(('file-transfer', c.calls.single.$1))),
              matching: find.text('取消发送'),
            );
            await tester.ensureVisible(currentCancel);
            await tester.tap(currentCancel);
            await confirmCancellation(tester);
            await tester.pumpAndSettle();
            expect(c.cancelledFileIds, [c.calls.single.$1]);
            await disposePanel(tester);
          },
        );
      }
    }
  }

  testWidgets(
    'recipient structure transition isolates exiting and entering rows',
    (tester) async {
      final c = FileController()..recipients = [recipient];
      await open(tester, c);
      final gesture = await tester.startGesture(tester.getCenter(target()));
      c.recipients = [second];
      tester
          .widget<IconButton>(
            find.byWidgetPredicate(
              (w) => w is IconButton && w.tooltip == '刷新设备',
            ),
          )
          .onPressed!();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 1));
      await gesture.up();
      await tester.pump(const Duration(milliseconds: 110));
      await tester.tap(target(second), warnIfMissed: false);
      await tester.pump();
      expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, '发送'))
            .onPressed,
        isNull,
      );
      await tester.pumpAndSettle();
      expect(target().evaluate(), isEmpty);
      await tester.tap(target(second));
      await tester.pump();
      expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, '发送'))
            .onPressed,
        isNotNull,
      );
      await disposePanel(tester);
    },
  );

  testWidgets(
    'task structure transition blocks old cancellation and poll does not replay entry',
    (tester) async {
      final c = FileController();
      c.records['old'] = const NoteFileTransfer(
        requestId: 'old',
        recipient: recipient,
        stage: NoteFileDeliveryStage.queued,
      );
      await open(tester, c);
      await tester.tap(find.byKey(const ValueKey('file-history-toggle')));
      await tester.pumpAndSettle();
      final gesture = await tester.startGesture(
        tester.getCenter(find.text('取消发送')),
      );
      c.records.clear();
      c.records['new'] = const NoteFileTransfer(
        requestId: 'new',
        recipient: recipient,
        stage: NoteFileDeliveryStage.queued,
      );
      tester
          .widget<IconButton>(
            find.byWidgetPredicate(
              (w) => w is IconButton && w.tooltip == '刷新设备',
            ),
          )
          .onPressed!();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 1));
      await gesture.up();
      await tester.pump(const Duration(milliseconds: 110));
      final newCancel = find.descendant(
        of: find.byKey(const ValueKey(('file-transfer', 'new'))),
        matching: find.text('取消发送'),
      );
      await tester.tap(newCancel, warnIfMissed: false);
      await tester.pump();
      expect(c.cancelledFileIds, isEmpty);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey(('file-transfer', 'old'))),
        findsNothing,
      );
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      await tester.tap(newCancel);
      await confirmCancellation(tester);
      await tester.pumpAndSettle();
      expect(c.cancelledFileIds, ['new']);
      await disposePanel(tester);
    },
  );

  for (final brightness in Brightness.values) {
    for (final layout in ['desktop', 'narrow', 'short-keyboard']) {
      testWidgets('render $layout ${brightness.name} selection and real history', (
        tester,
      ) async {
        final size = layout == 'desktop'
            ? const Size(1000, 800)
            : layout == 'narrow'
            ? const Size(320, 740)
            : const Size(390, 650);
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        tester.view.padding = const FakeViewPadding(
          top: 30,
          bottom: 24,
          left: 8,
          right: 8,
        );
        if (layout == 'short-keyboard') {
          tester.view.viewInsets = const FakeViewPadding(bottom: 260);
        }
        tester.platformDispatcher.textScaleFactorTestValue = layout == 'desktop'
            ? 1
            : 1.8;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPadding);
        addTearDown(tester.view.resetViewInsets);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await tester.runAsync(() async {
          final bytes = await loadFontFixture(
            'assets/fonts/NotoSansSC-Regular.ttf',
          );
          await (FontLoader('sans-serif')..addFont(Future.value(bytes))).load();
          await loadTestFonts([FixtureFont.lucide]);
        });
        const phone = NoteFileRecipient(
          deviceId: 'phone',
          name: '书桌电脑',
          platform: 'android',
          applicationId: noteGlobalSendApplicationId,
          installationId: 'phone-gs',
        );
        final c = FileController()..recipients = [recipient, phone];
        final boundary = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildNoteTheme(brightness),
              home: Scaffold(
                body: Builder(
                  builder: (context) => Center(
                    child: TextButton(
                      onPressed: () => showNoteDialog<void>(
                        context: context,
                        barrierDismissible: false,
                        builder: (_) => NoteFileSendDialog(
                          controller: c,
                          prepare: () async => exported(),
                          sourceIsActive: () => true,
                        ),
                      ),
                      child: const Text('打开'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('打开'));
        await tester.pumpAndSettle();
        Future<void> capture(String state) async {
          expect(tester.takeException(), isNull);
          await tester.runAsync(() async {
            final render =
                boundary.currentContext!.findRenderObject()!
                    as RenderRepaintBoundary;
            final image = await render.toImage(pixelRatio: 1);
            final bytes = await image.toByteData(
              format: ui.ImageByteFormat.png,
            );
            final file = File(
              'artifacts/reports/verification/note-file-delivery/$layout-${brightness.name}-$state.png',
            );
            await file.parent.create(recursive: true);
            await file.writeAsBytes(bytes!.buffer.asUint8List());
            image.dispose();
          });
        }

        await capture('select');
        // Add genuine local records via the normal refresh entry point.
        for (final stage in NoteFileDeliveryStage.values) {
          final id =
              'note-export_${DateTime(2026, 12, 24, 15, 6, stage.index).microsecondsSinceEpoch.toRadixString(36)}_random';
          c.records[id] = NoteFileTransfer(
            requestId: id,
            recipient: recipient,
            stage: stage,
          );
        }
        await tester.tap(find.byTooltip('刷新设备'));
        await tester.pumpAndSettle();
        await tester.ensureVisible(
          find.byKey(const ValueKey('file-history-toggle')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('file-history-toggle')));
        await tester.pumpAndSettle();
        await tester.ensureVisible(
          find.byKey(ValueKey(('file-transfer', c.records.keys.first))),
        );
        await tester.pumpAndSettle();
        await capture('history');
        final firstCancel = find.descendant(
          of: find.byKey(ValueKey(('file-transfer', c.records.keys.first))),
          matching: find.text('取消发送'),
        );
        await tester.ensureVisible(firstCancel);
        await tester.pumpAndSettle();
        await capture('history-cancel');
        await tester.tap(firstCancel);
        await tester.pumpAndSettle();
        await capture('cancel-confirm');
        await confirmCancellation(tester);
        await tester.pumpAndSettle();
        expect(c.cancelledFileIds, [c.records.keys.first]);
        await disposePanel(tester);
      });
    }
  }
}
