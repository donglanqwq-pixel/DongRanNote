import 'dart:async';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/ui/file_delivery_actions.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/note_dialog.dart';
import 'package:lightweight_notes/ui/note_dialog_route.dart';
import 'package:lightweight_notes/ui/toolbar_popover.dart';
import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';
// ignore: depend_on_referenced_packages
import 'package:share_plus_platform_interface/share_plus_platform_interface.dart';

class _SharePlatform extends SharePlatform {
  final calls = <ShareParams>[];
  Object? error;
  ShareResultStatus status = ShareResultStatus.success;

  @override
  Future<ShareResult> share(ShareParams params) async {
    calls.add(params);
    if (error != null) throw error!;
    return ShareResult('', status);
  }
}

class _Picker extends FilePicker {
  int calls = 0;
  String? result;
  Uint8List? captured;

  @override
  Future<String?> saveFile({
    String? dialogTitle,
    String? fileName,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Uint8List? bytes,
    bool lockParentWindow = false,
  }) async {
    calls++;
    captured = bytes;
    return result;
  }
}

PreparedNoteFile _file() => PreparedNoteFile(
  bytes: Uint8List.fromList([1, 2, 3]),
  filename: 'note.dlnote',
  mimeType: 'application/octet-stream',
);

Widget _app(Widget child) => MaterialApp(
  home: Scaffold(body: Center(child: child)),
);

void main() {
  testWidgets(
    'icons-only copy locks all actions and preserves default labels',
    (tester) async {
      final ready = Completer<void>();
      var copies = 0;
      final busy = <bool>[];
      await tester.pumpWidget(
        _app(
          FileDeliveryActions(
            iconsOnly: true,
            prepare: (_) async => _file(),
            onCopy: () {
              copies++;
              return ready.future;
            },
            onBusyChanged: busy.add,
          ),
        ),
      );
      expect(find.byType(IconButton), findsNWidgets(3));
      expect(find.text('分享'), findsNothing);
      expect(find.text('保存文件'), findsNothing);
      final button = tester.widget<IconButton>(
        find.ancestor(
          of: find.byTooltip('复制'),
          matching: find.byType(IconButton),
        ),
      );
      button.onPressed!();
      button.onPressed!();
      await tester.pump();
      expect(copies, 1);
      for (final label in ['分享', '复制', '保存文件']) {
        expect(
          tester
              .widget<IconButton>(
                find.ancestor(
                  of: find.byTooltip(label),
                  matching: find.byType(IconButton),
                ),
              )
              .onPressed,
          isNull,
        );
      }
      ready.complete();
      await tester.pumpAndSettle();
      expect(busy, [true, false]);
      await tester.pumpWidget(
        _app(FileDeliveryActions(prepare: (_) async => _file())),
      );
      expect(find.widgetWithText(FilledButton, '分享'), findsOneWidget);
      expect(find.widgetWithText(OutlinedButton, '保存文件'), findsOneWidget);
      expect(find.byTooltip('复制'), findsNothing);
    },
  );

  for (final (width, textScale) in [(540.0, 1.0), (280.0, 1.6)]) {
    testWidgets('long popover leaves full delivery buttons visible at $width', (
      tester,
    ) async {
      final ready = _SharePlatform();
      final picker = _Picker()..result = 'test.dlnote';
      final originalPicker = FilePicker.platform;
      FilePicker.platform = picker;
      addTearDown(() => FilePicker.platform = originalPicker);
      const panel = ValueKey('delivery-test-panel');
      await tester.pumpWidget(
        _app(
          MediaQuery(
            data: MediaQueryData(
              size: Size(width + 24, 630),
              textScaler: TextScaler.linear(textScale),
            ),
            child: SizedBox(
              key: panel,
              width: width,
              height: 450,
              child: InheritedToolbarPopover(
                child: NoteDialog(
                  title: '导出笔记',
                  content: const Column(
                    children: [SizedBox(height: 720), Text('最后一项')],
                  ),
                  actions: [
                    TextButton(onPressed: () {}, child: const Text('取消')),
                    FileDeliveryActions(
                      prepare: (_) async => _file(),
                      shareClient: SharePlus.custom(ready),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      final panelRect = tester.getRect(find.byKey(panel));
      final share = find.widgetWithText(FilledButton, '分享');
      final save = find.widgetWithText(OutlinedButton, '保存文件');
      for (final action in [share, save]) {
        expect(action.hitTestable(), findsOneWidget);
        expect(tester.getRect(action).bottom, lessThan(panelRect.bottom - 10));
      }
      final sharePosition = tester.getRect(share);
      final scroll = find.ancestor(
        of: find.text('最后一项'),
        matching: find.byType(Scrollable),
      );
      await tester.scrollUntilVisible(
        find.text('最后一项'),
        240,
        scrollable: scroll,
      );
      await tester.pumpAndSettle();
      expect(tester.getRect(share), sharePosition);
      await tester.tap(share);
      await tester.pumpAndSettle();
      expect(ready.calls, hasLength(1));
      expect(ready.calls.single.sharePositionOrigin, sharePosition);
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(picker.calls, 1);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'shorter viewport preserves a pending share and its live button',
    (tester) async {
      final height = ValueNotifier(450.0);
      addTearDown(height.dispose);
      final ready = Completer<PreparedNoteFile?>();
      final platform = _SharePlatform();
      final busy = <bool>[];
      await tester.pumpWidget(
        _app(
          ValueListenableBuilder(
            valueListenable: height,
            builder: (context, h, child) =>
                SizedBox(width: 540, height: h, child: child),
            child: InheritedToolbarPopover(
              child: NoteDialog(
                title: '导出笔记',
                content: const SizedBox(height: 800),
                actions: [
                  FileDeliveryActions(
                    prepare: (_) => ready.future,
                    onBusyChanged: busy.add,
                    shareClient: SharePlus.custom(platform),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      final share = find.widgetWithText(FilledButton, '分享');
      final original = tester.element(share);
      final oldPosition = tester.getRect(share);
      await tester.tap(share);
      await tester.pump();
      height.value = 145;
      await tester.pump();
      expect(tester.element(share), same(original));
      expect(tester.getRect(share), isNot(oldPosition));
      ready.complete(_file());
      await tester.pumpAndSettle();
      expect(platform.calls, hasLength(1));
      expect(platform.calls.single.sharePositionOrigin, tester.getRect(share));
      expect(busy, [true, false]);
      expect(tester.takeException(), isNull);
    },
  );

  for (final share in [false, true]) {
    testWidgets(
      'closed toolbar session rejects prepared file during exit $share',
      (tester) async {
        final ready = Completer<PreparedNoteFile?>();
        final platform = _SharePlatform();
        final picker = _Picker();
        FilePicker.platform = picker;
        final delivered = <bool>[];
        final busy = <bool>[];
        late StateSetter update;
        var visible = true;
        final session = ToolbarPopoverSession(
          anchor: GlobalKey(),
          onClose: () => update(() => visible = false),
          builder: (_) => FileDeliveryActions(
            prepare: (_) => ready.future,
            shareClient: SharePlus.custom(platform),
            onDelivered: delivered.add,
            onBusyChanged: busy.add,
          ),
        );
        await tester.pumpWidget(
          _app(
            StatefulBuilder(
              builder: (context, setState) {
                update = setState;
                return AnimatedOpacity(
                  opacity: visible ? 1 : 0,
                  duration: const Duration(milliseconds: 120),
                  child: session.content(),
                );
              },
            ),
          ),
        );
        final source = tester.element(find.byType(FileDeliveryActions));
        await tester.tap(find.text(share ? '分享' : '保存文件'));
        await tester.pump();
        session.close();
        await tester.pump();
        expect(source.mounted, isTrue);
        ready.complete(_file());
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 16));
        expect(source.mounted, isTrue, reason: 'exit content is still mounted');
        expect(platform.calls, isEmpty);
        expect(picker.calls, 0);
        expect(delivered, isEmpty);
        expect(busy, [true, false]);
        await tester.pumpAndSettle();
        await tester.pumpWidget(const SizedBox());
        await session.result;
      },
    );

    testWidgets('popped dialog rejects prepared file during exit $share', (
      tester,
    ) async {
      final ready = Completer<PreparedNoteFile?>();
      final platform = _SharePlatform();
      final picker = _Picker();
      FilePicker.platform = picker;
      final delivered = <bool>[];
      late BuildContext host;
      await tester.pumpWidget(
        _app(
          Builder(
            builder: (context) {
              host = context;
              return const SizedBox();
            },
          ),
        ),
      );
      final closed = showNoteDialog<void>(
        context: host,
        builder: (_) => NoteDialog(
          title: 'Export',
          content: FileDeliveryActions(
            prepare: (_) => ready.future,
            shareClient: SharePlus.custom(platform),
            onDelivered: delivered.add,
          ),
        ),
      );
      await tester.pumpAndSettle();
      final source = tester.element(find.byType(FileDeliveryActions));
      final route = ModalRoute.of(source)!;
      await tester.tap(find.text(share ? '分享' : '保存文件'));
      await tester.pump();
      Navigator.of(source).pop();
      await tester.pump();
      expect(route.isCurrent, isFalse);
      expect(source.mounted, isTrue);
      ready.complete(_file());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      expect(
        source.mounted,
        isTrue,
        reason: 'DialogRoute has not finished exit',
      );
      expect(platform.calls, isEmpty);
      expect(picker.calls, 0);
      expect(delivered, isEmpty);
      await tester.pumpAndSettle();
      await closed;
    });
  }

  for (final brightness in Brightness.values) {
    testWidgets('save uses readable glass foreground in ${brightness.name}', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildNoteTheme(brightness),
          home: Scaffold(body: FileDeliveryActions(prepare: (_) async => null)),
        ),
      );
      final style = tester
          .widget<OutlinedButton>(find.byType(OutlinedButton))
          .style!;
      final foreground = brightness == Brightness.dark
          ? const Color(0xfff4f6fa)
          : const Color(0xff171b23);
      for (final states in [
        <WidgetState>{},
        {WidgetState.hovered},
        {WidgetState.pressed},
      ]) {
        expect(style.foregroundColor!.resolve(states), foreground);
        expect(style.iconColor!.resolve(states), foreground);
        expect(
          style.side!.resolve(states)!.color,
          foreground.withValues(alpha: .28),
        );
      }
      const disabled = {WidgetState.disabled};
      expect(
        style.foregroundColor!.resolve(disabled),
        foreground.withValues(alpha: .38),
      );
      expect(
        style.iconColor!.resolve(disabled),
        foreground.withValues(alpha: .38),
      );
    });
  }

  setUpAll(() => FilePicker.platform = _Picker());
  for (final share in [false, true]) {
    {
      testWidgets('busy indicator preserves button geometry $share', (
        tester,
      ) async {
        final ready = Completer<PreparedNoteFile?>();
        await tester.pumpWidget(
          _app(
            MediaQuery(
              data: const MediaQueryData(),
              child: FileDeliveryActions(prepare: (_) => ready.future),
            ),
          ),
        );
        final shareButton = find.byType(FilledButton);
        final saveButton = find.byType(OutlinedButton);
        final originalShareRect = tester.getRect(shareButton);
        final originalSaveRect = tester.getRect(saveButton);
        await tester.tap(share ? shareButton : saveButton);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        final progress = find.byType(CircularProgressIndicator);
        expect(progress, findsOneWidget);
        expect(
          find.descendant(
            of: share ? shareButton : saveButton,
            matching: progress,
          ),
          findsOneWidget,
        );
        expect(tester.getSize(progress), const Size(18, 18));
        expect(tester.getRect(shareButton), originalShareRect);
        expect(tester.getRect(saveButton), originalSaveRect);
        expect(tester.widget<FilledButton>(shareButton).onPressed, isNull);
        expect(tester.widget<OutlinedButton>(saveButton).onPressed, isNull);
        final spinner = tester.widget<CircularProgressIndicator>(progress);
        expect(spinner.value, isNull);
        for (final switcher in tester.widgetList<AnimatedSwitcher>(
          find.descendant(
            of: find.byType(FileDeliveryActions),
            matching: find.byType(AnimatedSwitcher),
          ),
        )) {
          expect(switcher.duration, const Duration(milliseconds: 180));
        }
        ready.complete(null);
        await tester.pumpAndSettle();
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(tester.getRect(shareButton), originalShareRect);
        expect(tester.getRect(saveButton), originalSaveRect);
      });
    }
  }

  testWidgets('measures the moved live share button after async generation', (
    tester,
  ) async {
    final platform = _SharePlatform();
    final ready = Completer<PreparedNoteFile?>();
    late StateSetter update;
    double offset = 0;
    await tester.pumpWidget(
      _app(
        StatefulBuilder(
          builder: (context, setState) {
            update = setState;
            return Transform.translate(
              offset: Offset(offset, 0),
              child: FileDeliveryActions(
                prepare: (_) => ready.future,
                shareClient: SharePlus.custom(platform),
              ),
            );
          },
        ),
      ),
    );
    final share = find.widgetWithText(FilledButton, '分享');
    final before = tester.getRect(share);
    await tester.tap(share);
    await tester.pump();
    update(() => offset = 60);
    await tester.pump();
    final after = tester.getRect(share);
    expect(after.left, before.left + 60);
    ready.complete(_file());
    await tester.pumpAndSettle();
    expect(platform.calls.single.sharePositionOrigin, after);
    expect(find.text('分享'), findsOneWidget);
  });

  testWidgets('unmounted source cancels pending share and restores busy', (
    tester,
  ) async {
    final ready = Completer<PreparedNoteFile?>();
    final platform = _SharePlatform();
    final busy = <bool>[];
    await tester.pumpWidget(
      _app(
        FileDeliveryActions(
          prepare: (_) => ready.future,
          shareClient: SharePlus.custom(platform),
          onBusyChanged: busy.add,
        ),
      ),
    );
    await tester.tap(find.text('分享'));
    await tester.pumpWidget(_app(const SizedBox()));
    ready.complete(_file());
    await tester.pumpAndSettle();
    expect(platform.calls, isEmpty);
    expect(busy, [true, false]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('repeated taps prepare only once and lock both actions', (
    tester,
  ) async {
    final ready = Completer<PreparedNoteFile?>();
    final platform = _SharePlatform();
    int preparations = 0;
    await tester.pumpWidget(
      _app(
        FileDeliveryActions(
          prepare: (_) {
            preparations++;
            return ready.future;
          },
          shareClient: SharePlus.custom(platform),
        ),
      ),
    );
    // Invoke the same pre-rebuild callback twice to cover rapid taps too.
    final button = tester.widget<FilledButton>(find.byType(FilledButton));
    button.onPressed!();
    button.onPressed!();
    await tester.pump();
    expect(preparations, 1);
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNull,
    );
    expect(
      tester.widget<OutlinedButton>(find.byType(OutlinedButton)).onPressed,
      isNull,
    );
    ready.complete(_file());
    await tester.pumpAndSettle();
    expect(platform.calls, hasLength(1));
  });

  for (final status in ShareResultStatus.values) {
    testWidgets('native ${status.name} only delivers on success', (
      tester,
    ) async {
      final platform = _SharePlatform()..status = status;
      final delivered = <bool>[];
      await tester.pumpWidget(
        _app(
          FileDeliveryActions(
            prepare: (_) async => _file(),
            shareClient: SharePlus.custom(platform),
            onDelivered: delivered.add,
          ),
        ),
      );
      await tester.tap(find.text('分享'));
      await tester.pumpAndSettle();
      expect(delivered, status == ShareResultStatus.success ? [true] : isEmpty);
      expect(find.textContaining('失败'), findsNothing);
      expect(find.text('分享'), findsOneWidget);
    });
  }

  testWidgets('save cancellation stays silent and successful retry delivers', (
    tester,
  ) async {
    final picker = _Picker();
    final original = FilePicker.platform;
    addTearDown(() => FilePicker.platform = original);
    FilePicker.platform = picker;
    final delivered = <bool>[];
    final prepared = <bool>[];
    await tester.pumpWidget(
      _app(
        FileDeliveryActions(
          prepare: (share) async {
            prepared.add(share);
            return _file();
          },
          onDelivered: delivered.add,
        ),
      ),
    );
    await tester.tap(find.text('保存文件'));
    await tester.pumpAndSettle();
    expect(delivered, isEmpty);
    expect(find.textContaining('失败'), findsNothing);
    picker.result = '/note.dlnote';
    await tester.tap(find.text('保存文件'));
    await tester.pumpAndSettle();
    expect(delivered, [false]);
    expect(prepared, [false, false]);
    expect(picker.captured, [1, 2, 3]);
  });

  testWidgets('share failure leaves retry available and restores busy', (
    tester,
  ) async {
    final platform = _SharePlatform()..error = StateError('failed');
    final delivered = <bool>[];
    final busy = <bool>[];
    await tester.pumpWidget(
      _app(
        FileDeliveryActions(
          prepare: (_) async => _file(),
          shareClient: SharePlus.custom(platform),
          onDelivered: delivered.add,
          onBusyChanged: busy.add,
        ),
      ),
    );
    await tester.tap(find.text('分享'));
    await tester.pumpAndSettle();
    expect(find.textContaining('failed'), findsOneWidget);
    expect(busy, [true, false]);
    platform.error = null;
    await tester.tap(find.text('分享'));
    await tester.pumpAndSettle();
    expect(delivered, [true]);
    expect(find.textContaining('失败'), findsNothing);
  });

  testWidgets('validation preserves its actionable message and allows retry', (
    tester,
  ) async {
    var invalid = true;
    var attempts = 0;
    await tester.pumpWidget(
      _app(
        FileDeliveryActions(
          prepare: (_) async {
            attempts++;
            if (invalid) throw const FormatException('请输入有效的页码范围。');
            return null;
          },
        ),
      ),
    );
    await tester.tap(find.text('分享'));
    await tester.pumpAndSettle();
    expect(find.text('请输入有效的页码范围。'), findsOneWidget);
    invalid = false;
    await tester.tap(find.text('保存文件'));
    await tester.pumpAndSettle();
    expect(attempts, 2);
    expect(find.text('请输入有效的页码范围。'), findsNothing);
  });
}
