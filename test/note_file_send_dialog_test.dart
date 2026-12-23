import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/platform/note_sync_controller.dart';
import 'package:lightweight_notes/ui/file_delivery_actions.dart';
import 'package:lightweight_notes/ui/note_file_send_dialog.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/note_dialog_route.dart';

import 'note_sync_dialog_test.dart' show FakeSyncController;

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

class FileController extends FakeSyncController {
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
  NoteFileDeliveryStage resultStage = NoteFileDeliveryStage.queued;
  @override
  Future<List<NoteFileRecipient>> fileRecipients() async {
    if (catalogFails) throw StateError('离线');
    return catalogGate?.future ?? [...recipients];
  }

  @override
  Future<List<NoteFileTransfer>> fileTransfers() async =>
      records.values.toList();
  @override
  Future<NoteFileTransfer?> fileTransfer(String requestId) async {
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

Future<void> disposePanel(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pumpAndSettle();
}

void main() {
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
          .whereType<ValueKey>()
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
    expect(find.text('对方已接收'), findsOneWidget);
    await tester.tap(find.text('取消发送'));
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
    expect(find.text('已排队'), findsOneWidget);
    await tester.tap(find.text('取消发送'));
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

  testWidgets('old task titles retain the complete unique request suffix', (
    tester,
  ) async {
    final c = FileController();
    for (final id in [
      'note-export_first_complete_id',
      'note-export_second_complete_id',
    ]) {
      c.records[id] = NoteFileTransfer(
        requestId: id,
        recipient: recipient,
        stage: NoteFileDeliveryStage.queued,
      );
    }
    await open(tester, c);
    expect(find.text('1 个文件 · first_complete_id'), findsOneWidget);
    expect(find.text('1 个文件 · second_complete_id'), findsOneWidget);
    await disposePanel(tester);
  });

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
      await tester.pumpAndSettle();
      expect(c.cancelledFileIds, ['new']);
      await disposePanel(tester);
    },
  );

  for (final brightness in Brightness.values) {
    for (final layout in ['desktop', 'narrow', 'short-keyboard']) {
      testWidgets(
        'render $layout ${brightness.name} selection and real history',
        (tester) async {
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
          tester.platformDispatcher.textScaleFactorTestValue =
              layout == 'desktop' ? 1 : 1.8;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          addTearDown(tester.view.resetPadding);
          addTearDown(tester.view.resetViewInsets);
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          await tester.runAsync(() async {
            final bytes = ByteData.sublistView(
              await File('C:/Windows/Fonts/msyh.ttc').readAsBytes(),
            );
            await (FontLoader(
              'sans-serif',
            )..addFont(Future.value(bytes))).load();
            await (FontLoader('packages/lucide_icons_flutter/Lucide')..addFont(
                  rootBundle.load(
                    'packages/lucide_icons_flutter/assets/lucide.ttf',
                  ),
                ))
                .load();
          });
          final c = FileController();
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
            final id = 'note-export_${stage.name}_mqtd8u31_1n6sdhs2kp9';
            c.records[id] = NoteFileTransfer(
              requestId: id,
              recipient: recipient,
              stage: stage,
            );
          }
          await tester.tap(find.byTooltip('刷新设备'));
          await tester.pumpAndSettle();
          await tester.ensureVisible(
            find.byKey(
              const ValueKey((
                'file-transfer',
                'note-export_queued_mqtd8u31_1n6sdhs2kp9',
              )),
            ),
          );
          await tester.pumpAndSettle();
          await capture('history');
          await disposePanel(tester);
        },
      );
    }
  }
}
