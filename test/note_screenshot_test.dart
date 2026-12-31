import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:file_picker/file_picker.dart';
import 'package:lightweight_notes/platform/note_sync_controller.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/note_dialog_route.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:lightweight_notes/ui/note_screenshot.dart';
import 'package:lightweight_notes/ui/note_file_send_dialog.dart';
import 'package:lightweight_notes/ui/region_selection_painter.dart';
import 'package:lightweight_notes/ui/note_menu.dart' show NoteGlassSurface;
import 'package:material_ui/material_ui.dart';

import 'support/test_view.dart';
import 'support/font_fixtures.dart';

// ignore: depend_on_referenced_packages
import 'package:share_plus_platform_interface/share_plus_platform_interface.dart';

import 'note_file_send_dialog_test.dart'
    show FileController, recipient, second, target;

class _Share extends SharePlatform {
  final calls = <ShareParams>[];
  ShareResultStatus status = ShareResultStatus.success;
  @override
  Future<ShareResult> share(ShareParams params) async {
    calls.add(params);
    return ShareResult('', status);
  }
}

class _ScreenshotPicker extends FilePicker {
  String? path;
  Uint8List? savedBytes;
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
    savedBytes = bytes;
    return path;
  }
}

Future<ui.Image> _image([int width = 800, int height = 600]) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawColor(const Color(0xff204267), BlendMode.src);
  canvas.drawRect(
    Rect.fromLTWH(0, 0, width / 2, height.toDouble()),
    Paint()..color = const Color(0xffe99a48),
  );
  final picture = recorder.endRecording();
  try {
    return await picture.toImage(width, height);
  } finally {
    picture.dispose();
  }
}

Rect? _selection(WidgetTester tester) {
  final painters = tester.widgetList<CustomPaint>(find.byType(CustomPaint));
  for (final widget in painters) {
    if (widget.painter case final NoteRegionSelectionPainter painter) {
      return painter.crop;
    }
  }
  return null;
}

Future<void> _open(
  WidgetTester tester,
  ui.Image image, {
  Size size = const Size(800, 600),
  double textScale = 1,
  Brightness brightness = Brightness.light,
  TargetPlatform? platform,
  FileController? controller,
  bool asRoute = false,
}) async {
  tester.useView(size);
  Widget dialog = NoteScreenshotDialog(image: image);
  if (controller != null) {
    dialog = NoteSyncScope(controller: controller, child: dialog);
  }
  late BuildContext host;
  await tester.pumpWidget(
    MaterialApp(
      theme: buildNoteTheme(brightness).copyWith(platform: platform),
      builder: (context, child) => MediaQuery(
        data: MediaQueryData(
          size: size,
          textScaler: TextScaler.linear(textScale),
          padding: const EdgeInsets.only(top: 24, bottom: 16),
        ),
        child: RepaintBoundary(
          key: const ValueKey('screenshot-evidence'),
          child: child!,
        ),
      ),
      home: asRoute
          ? Builder(
              builder: (context) {
                host = context;
                return const SizedBox();
              },
            )
          : dialog,
    ),
  );
  if (asRoute) {
    unawaited(
      showNoteDialog<void>(
        context: host,
        useSafeArea: false,
        barrierDismissible: false,
        builder: (_) => dialog,
      ),
    );
  }
  await tester.pumpAndSettle();
}

Future<void> _draw(WidgetTester tester, Offset from, Offset to) async {
  final gesture = await tester.startGesture(from);
  await gesture.moveTo(to);
  await gesture.up();
  await tester.pumpAndSettle();
}

Future<void> _evidence(
  WidgetTester tester,
  String name, {
  String directoryPath = 'artifacts/reports/verification/screenshot',
}) async {
  await tester.runAsync(() async {
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('screenshot-evidence')),
    );
    final screenshot = await boundary.toImage();
    try {
      final bytes = await screenshot.toByteData(format: ui.ImageByteFormat.png);
      final directory = Directory(directoryPath);
      await directory.create(recursive: true);
      await File('${directory.path}/$name.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    } finally {
      screenshot.dispose();
    }
  });
}

void main() {
  final sharePlatform = _Share();
  late SharePlatform previousSharePlatform;
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    previousSharePlatform = SharePlatform.instance;
    SharePlatform.instance = sharePlatform;
    final font = await loadFontFixture('assets/fonts/NotoSansSC-Regular.ttf');
    await (FontLoader('sans-serif')..addFont(Future.value(font))).load();
    await loadTestFonts([FixtureFont.lucide]);
  });
  tearDownAll(() => SharePlatform.instance = previousSharePlatform);
  setUp(() {
    sharePlatform.calls.clear();
    sharePlatform.status = ShareResultStatus.success;
  });
  testWidgets('save cancellation retains capture and successful save exits', (
    tester,
  ) async {
    final image = (await tester.runAsync(_image))!;
    addTearDown(image.dispose);
    final picker = _ScreenshotPicker();
    FilePicker.platform = picker;
    addTearDown(() => FilePicker.platform = _ScreenshotPicker());
    await _open(tester, image, asRoute: true);
    await _draw(tester, const Offset(100, 100), const Offset(400, 300));
    final region = _selection(tester);
    Future<void> save() async {
      await tester.tap(find.byTooltip('保存文件'));
      await tester.runAsync(
        () async => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pumpAndSettle();
    }

    await save();
    expect(find.byType(NoteScreenshotDialog), findsOneWidget);
    expect(_selection(tester), region);
    picker.path = '';
    await save();
    expect(find.byType(NoteScreenshotDialog), findsOneWidget);
    picker.path = 'E:/test-only/screenshot.png';
    await save();
    expect(find.byType(NoteScreenshotDialog), findsNothing);
  });

  testWidgets(
    'explicit share dismissal retains capture; Windows handoff exits',
    (tester) async {
      final image = (await tester.runAsync(_image))!;
      addTearDown(image.dispose);
      final share = sharePlatform..status = ShareResultStatus.dismissed;
      await _open(tester, image, asRoute: true);
      await _draw(tester, const Offset(100, 100), const Offset(400, 300));
      Future<void> send() async {
        await tester.tap(find.byTooltip('分享'));
        await tester.runAsync(
          () async => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
        await tester.pumpAndSettle();
      }

      await send();
      expect(find.byType(NoteScreenshotDialog), findsOneWidget);
      share.status = ShareResultStatus.unavailable;
      await send();
      expect(find.byType(NoteScreenshotDialog), findsNothing);
    },
  );

  testWidgets('copy failure retains the selection and retry success exits', (
    tester,
  ) async {
    final image = (await tester.runAsync(_image))!;
    addTearDown(image.dispose);
    const channel = MethodChannel('lightweight_notes/files');
    var attempts = 0;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      _,
    ) async {
      if (++attempts == 1) throw MissingPluginException();
      if (attempts == 2) throw PlatformException(code: 'clipboard_busy');
      return 'copy-revision';
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );
    await _open(tester, image, asRoute: true);
    await _draw(tester, const Offset(100, 100), const Offset(400, 300));
    final region = _selection(tester);
    Future<void> copy() async {
      await tester.tap(find.byTooltip('复制'));
      await tester.runAsync(
        () async => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pumpAndSettle();
    }

    await copy();
    expect(find.byType(NoteScreenshotDialog), findsOneWidget);
    expect(_selection(tester), region);
    expect(find.textContaining('当前版本无法写入系统剪贴板'), findsOneWidget);
    expect(find.textContaining('MissingPluginException'), findsNothing);
    await copy();
    expect(_selection(tester), region);
    expect(find.textContaining('系统未能写入剪贴板'), findsOneWidget);
    await copy();
    expect(find.byType(NoteScreenshotDialog), findsNothing);
  });

  testWidgets('iPad capture route keeps full-window pixels outside safe area', (
    tester,
  ) async {
    const window = Size(1366, 1024);
    const ratio = 2.0;
    tester.view.devicePixelRatio = ratio;
    tester.view.physicalSize = window * ratio;
    tester.view.padding = FakeViewPadding(top: 48, bottom: 40);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetPadding);
    Future<void>? capture;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildNoteTheme(Brightness.light)
            .copyWith(platform: TargetPlatform.iOS),
        builder: (context, child) => RepaintBoundary(
          key: const ValueKey('screenshot-evidence'),
          child: NoteScreenshotHost(child: child!),
        ),
        home: Builder(
          builder: (context) => ColoredBox(
            color: const Color(0xffe8eff6),
            child: Stack(
              children: [
                const Positioned(
                  left: 0,
                  top: 0,
                  bottom: 0,
                  width: 32,
                  child: ColoredBox(color: Color(0xffe99a48)),
                ),
                const Positioned(
                  right: 0,
                  top: 0,
                  bottom: 0,
                  width: 32,
                  child: ColoredBox(color: Color(0xff204267)),
                ),
                Center(
                  child: TextButton(
                    onPressed: () =>
                        capture = NoteScreenshotHost.capture(context),
                    child: const Text('框选截图'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('框选截图'));
    await tester.pump();
    await tester.runAsync(
      () async => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pumpAndSettle();

    final preview = find.descendant(
      of: find.byType(NoteScreenshotDialog),
      matching: find.byType(RawImage),
    );
    expect(preview, findsOneWidget);
    expect(tester.getRect(preview), Offset.zero & window);
    final image = tester.widget<RawImage>(preview).image!;
    expect(image.width, 2732);
    expect(image.height, 2048);
    expect(
      tester.getRect(find.byKey(const ValueKey('screenshot-selection-area'))),
      Offset.zero & window,
    );

    await _draw(tester, const Offset(128, 128), const Offset(640, 512));
    expect(
      screenshotPixelRegion(image, _selection(tester)!),
      const Rect.fromLTRB(256, 256, 1280, 1024),
    );
    final bar = tester.getRect(find.byType(NoteGlassSurface));
    expect(bar.bottom, lessThanOrEqualTo(window.height - 20));
    for (final control in [
      find.byTooltip('重新框选'),
      find.byTooltip('分享'),
      find.byTooltip('保存文件'),
      find.byTooltip('关闭截图'),
    ]) {
      expect(control.hitTestable(), findsOneWidget);
      expect(bar.contains(tester.getCenter(control)), true);
    }
    await _evidence(
      tester,
      'ipad-capture-full-window',
      directoryPath: 'artifacts/reports/verification/toolbar-capture-fixes',
    );
    await tester.tap(find.byTooltip('关闭截图'));
    await tester.pumpAndSettle();
    await capture;
    expect(find.byType(NoteScreenshotDialog), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('411 dpi drags preserve exact physical pixel boundaries', (
    tester,
  ) async {
    const dpr = 2.5687499046325684; // Android 411 / 160 as a float.
    const size = Size(1080, 2376);
    final image = (await tester.runAsync(() => _image(1080, 2376)))!;
    addTearDown(image.dispose);
    tester.useView(size, pixelRatio: dpr);
    await tester.pumpWidget(
      MaterialApp(home: NoteScreenshotDialog(image: image)),
    );
    for (final rect in const [
      Rect.fromLTRB(120, 380, 900, 1100),
      Rect.fromLTRB(160, 420, 500, 700),
    ]) {
      await _draw(tester, rect.topLeft / dpr, rect.bottomRight / dpr);
      expect(screenshotPixelRegion(image, _selection(tester)!), rect);
      await tester.tap(find.byTooltip('重新框选'));
      await tester.pumpAndSettle();
    }
  });

  testWidgets('PNG crops original physical pixels with outward rounding', (
    tester,
  ) async {
    final source = await tester.runAsync(() => _image(10, 8));
    addTearDown(source!.dispose);
    expect(
      screenshotPixelRegion(source, const Rect.fromLTWH(.41, .26, .38, .48)),
      const Rect.fromLTWH(4, 2, 4, 4),
    );
    expect(
      () => screenshotPixelRegion(source, const Rect.fromLTWH(2, 2, 1, 1)),
      throwsFormatException,
    );
    expect(
      screenshotPixelRegion(
        source,
        const Rect.fromLTRB(.4, .25, .40000000001, .5),
      ),
      const Rect.fromLTRB(4, 2, 5, 4),
    );
    expect(
      screenshotPixelRegion(
        source,
        const Rect.fromLTRB(.399999, .25, .800001, .5),
      ),
      const Rect.fromLTRB(3, 2, 9, 4),
    );
    final full = await tester.runAsync(
      () => prepareScreenshot(source, const Rect.fromLTRB(0, 0, 1, 1)),
    );
    final original = await tester.runAsync(
      () => source.toByteData(format: ui.ImageByteFormat.png),
    );
    expect(full!.bytes, original!.buffer.asUint8List());
    final file = await tester.runAsync(
      () => prepareScreenshot(source, const Rect.fromLTWH(.4, .25, .4, .5)),
    );
    expect(file!.mimeType, 'image/png');
    expect(file.filename, endsWith('.png'));
    await tester.runAsync(() async {
      final codec = await ui.instantiateImageCodec(file.bytes);
      final frame = await codec.getNextFrame();
      try {
        expect(frame.image.width, 4);
        expect(frame.image.height, 4);
        final rgba = (await frame.image.toByteData())!.buffer.asUint8List();
        expect(rgba.sublist(0, 4), [0xe9, 0x9a, 0x48, 0xff]);
        expect(rgba.sublist(4, 8), [0x20, 0x42, 0x67, 0xff]);
      } finally {
        frame.image.dispose();
        codec.dispose();
      }
    });
  });

  testWidgets('draw move resize cancel and reset isolate pointer ownership', (
    tester,
  ) async {
    final image = await tester.runAsync(_image);
    addTearDown(image!.dispose);
    await _open(tester, image);
    await _draw(tester, const Offset(100, 100), const Offset(400, 300));
    expect(_selection(tester), const Rect.fromLTRB(.125, 1 / 6, .5, .5));
    final original = _selection(tester)!;
    final move = await tester.startGesture(const Offset(200, 200), pointer: 1);
    final other = await tester.startGesture(const Offset(500, 400), pointer: 2);
    await other.moveBy(const Offset(30, 30));
    await other.up();
    await move.moveBy(const Offset(80, 60));
    await move.up();
    await tester.pumpAndSettle();
    expect(_selection(tester)!.left, closeTo(original.left + .1, .00001));
    final moved = _selection(tester)!;
    final resize = await tester.startGesture(const Offset(480, 360));
    await resize.moveBy(const Offset(40, 40));
    await resize.up();
    await tester.pumpAndSettle();
    expect(_selection(tester)!.width, greaterThan(moved.width));
    final resized = _selection(tester);
    final cancelled = await tester.startGesture(const Offset(250, 220));
    await cancelled.moveBy(const Offset(40, 30));
    await cancelled.cancel();
    await tester.pumpAndSettle();
    expect(_selection(tester), resized);
    final active = await tester.startGesture(
      const Offset(250, 220),
      pointer: 5,
    );
    await tester.tap(find.byTooltip('重新框选'));
    await tester.pumpAndSettle();
    await active.moveBy(const Offset(50, 50));
    await active.up();
    await tester.pumpAndSettle();
    expect(_selection(tester), isNull);
    await _draw(tester, const Offset(120, 120), const Offset(350, 280));
    expect(_selection(tester), isNotNull);
    await _evidence(tester, 'wide-light');
    expect(tester.takeException(), isNull);
  });

  testWidgets('selected PNG reaches system share and exact SDK recipient', (
    tester,
  ) async {
    final image = await tester.runAsync(_image);
    addTearDown(image!.dispose);
    final share = sharePlatform;
    final controller = FileController();
    await _open(tester, image, controller: controller, asRoute: true);
    await _draw(tester, const Offset(100, 100), const Offset(400, 300));
    await tester.tap(find.byTooltip('分享'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('系统分享'));
    // The sheet is anchored to the original button after the popover exits.
    // Advance the route animation before letting the engine encode the PNG.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    expect(find.byType(NoteFileShareMenu), findsNothing);
    await tester.runAsync(
      () async => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pumpAndSettle();
    expect(share.calls, hasLength(1));
    expect(share.calls.single.files!.single.mimeType, 'image/png');
    expect(find.byType(NoteScreenshotDialog), findsNothing);
    await _open(tester, image, controller: controller, asRoute: true);
    await _draw(tester, const Offset(100, 100), const Offset(400, 300));
    await tester.tap(find.byTooltip('分享'));
    await tester.pumpAndSettle();
    expect(find.byType(NoteFileShareMenu), findsOneWidget);
    expect(find.byType(NoteFileSendDialog), findsNothing);
    expect(find.text('发送至设备'), findsOneWidget);
    expect(find.text('发送'), findsNothing);
    expect(
      tester.getTopLeft(find.text('系统分享')).dy,
      lessThan(tester.getTopLeft(find.text('发送至设备')).dy),
    );
    await tester.tap(target());
    await tester.runAsync(
      () async => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pumpAndSettle();
    expect(controller.calls, hasLength(1));
    expect(controller.calls.single.$3.take(8), [
      137,
      80,
      78,
      71,
      13,
      10,
      26,
      10,
    ]);
    expect(find.byType(NoteScreenshotDialog), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  testWidgets(
    'cached share recipients are immediate and the heading is inert',
    (tester) async {
      final image = (await tester.runAsync(_image))!;
      addTearDown(image.dispose);
      final controller = FileController()
        ..cachedRecipients = [recipient, second]
        ..catalogGate = Completer<List<NoteFileRecipient>>();
      await _open(tester, image, controller: controller);
      await _draw(tester, const Offset(100, 100), const Offset(400, 300));
      final region = _selection(tester);
      await tester.tap(find.byTooltip('分享'));
      await tester.pumpAndSettle();
      expect(controller.catalogCalls, 0);
      expect(target(), findsOneWidget);
      expect(target(second), findsOneWidget);
      await tester.tap(find.text('发送至设备'));
      await tester.pumpAndSettle();
      expect(find.byType(NoteFileShareMenu), findsOneWidget);
      expect(controller.calls, isEmpty);
      expect(_selection(tester), region);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'empty share cache loads asynchronously without leaving the menu',
    (tester) async {
      final image = (await tester.runAsync(_image))!;
      addTearDown(image.dispose);
      final directory = Completer<List<NoteFileRecipient>>();
      final controller = FileController()..catalogGate = directory;
      await _open(tester, image, controller: controller);
      await _draw(tester, const Offset(100, 100), const Offset(400, 300));
      await tester.tap(find.byTooltip('分享'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(controller.catalogCalls, 1);
      expect(find.byType(NoteFileShareMenu), findsOneWidget);
      expect(find.text('系统分享'), findsOneWidget);
      expect(target(), findsNothing);
      directory.complete([recipient]);
      await tester.pumpAndSettle();
      expect(target().hitTestable(), findsOneWidget);
      expect(find.byType(NoteFileSendDialog), findsNothing);
      expect(controller.calls, isEmpty);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
    },
  );

  testWidgets('unregistered account shares directly through the system', (
    tester,
  ) async {
    final image = (await tester.runAsync(_image))!;
    addTearDown(image.dispose);
    final controller = FileController()..registered = false;
    await _open(tester, image, controller: controller, asRoute: true);
    await _draw(tester, const Offset(100, 100), const Offset(400, 300));
    await tester.tap(find.byTooltip('分享'));
    await tester.runAsync(
      () async => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pumpAndSettle();
    expect(sharePlatform.calls, hasLength(1));
    expect(find.byType(NoteFileShareMenu), findsNothing);
    expect(controller.catalogCalls, 0);
    expect(controller.calls, isEmpty);
    expect(find.byType(NoteScreenshotDialog), findsNothing);
  });

  for (final scene in [
    (
      name: 'ipad-light',
      size: const Size(1366, 954),
      scale: 1.0,
      brightness: Brightness.light,
      platform: TargetPlatform.iOS,
    ),
    (
      name: 'narrow-large-dark',
      size: const Size(390, 844),
      scale: 1.6,
      brightness: Brightness.dark,
      platform: TargetPlatform.android,
    ),
  ]) {
    testWidgets('compact share menu evidence ${scene.name}', (tester) async {
      final image = (await tester.runAsync(
        () => _image(scene.size.width.toInt(), scene.size.height.toInt()),
      ))!;
      addTearDown(image.dispose);
      final controller = FileController()
        ..cachedRecipients = [
          recipient,
          second,
          const NoteFileRecipient(
            deviceId: 'tablet',
            name: '冬岚的 iPad',
            platform: 'ios',
            applicationId: noteGlobalSendApplicationId,
            installationId: 'tablet-install',
          ),
          const NoteFileRecipient(
            deviceId: 'phone',
            name: '随身手机',
            platform: 'android',
            applicationId: noteGlobalSendApplicationId,
            installationId: 'phone-install',
          ),
        ];
      await _open(
        tester,
        image,
        size: scene.size,
        textScale: scene.scale,
        brightness: scene.brightness,
        platform: scene.platform,
        controller: controller,
      );
      await _draw(
        tester,
        Offset(scene.size.width * .2, scene.size.height * .2),
        Offset(scene.size.width * .7, scene.size.height * .6),
      );
      final region = _selection(tester);
      await tester.tap(find.byTooltip('分享'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 64));
      await _evidence(tester, 'compact-share-${scene.name}-opening');
      await tester.pumpAndSettle();
      expect(find.byType(NoteFileShareMenu), findsOneWidget);
      expect(find.text('系统分享').hitTestable(), findsOneWidget);
      expect(target().hitTestable(), findsOneWidget);
      expect(find.byType(NoteFileSendDialog), findsNothing);
      await _evidence(tester, 'compact-share-${scene.name}-open');
      await tester.tapAt(const Offset(12, 12));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 30));
      await _evidence(tester, 'compact-share-${scene.name}-closing');
      await tester.pumpAndSettle();
      expect(find.byType(NoteFileShareMenu), findsNothing);
      expect(_selection(tester), region);
      expect(controller.calls, isEmpty);
      expect(controller.catalogCalls, 0);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
    });
  }

  testWidgets('share history updates the blocked request without resending', (
    tester,
  ) async {
    final image = (await tester.runAsync(() => _image(390, 844)))!;
    addTearDown(image.dispose);
    final controller = FileController();
    const id = 'note-export_abc_123';
    controller.records[id] = const NoteFileTransfer(
      requestId: id,
      recipient: recipient,
      stage: NoteFileDeliveryStage.queued,
      activity: '等待接收端授权',
    );
    await _open(
      tester,
      image,
      controller: controller,
      size: const Size(390, 844),
      textScale: 1.6,
      brightness: Brightness.dark,
    );
    await _draw(tester, const Offset(80, 90), const Offset(300, 240));
    expect(_selection(tester), isNotNull);
    await tester.tap(find.byTooltip('分享'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('发送记录'));
    await tester.pumpAndSettle();
    expect(find.text('等待接收端授权').hitTestable(), findsOneWidget);
    await _evidence(tester, 'compact-share-history');
    controller.records[id] = const NoteFileTransfer(
      requestId: id,
      recipient: recipient,
      stage: NoteFileDeliveryStage.queued,
      activity: '等待对方取件',
    );
    await tester.pump(const Duration(milliseconds: 1100));
    await tester.pumpAndSettle();
    expect(find.text('等待对方取件'), findsOneWidget);
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    expect(target().hitTestable(), findsOneWidget);
    expect(controller.calls, isEmpty);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  testWidgets('copy publishes selected PNG and Escape respects busy route', (
    tester,
  ) async {
    final image = await tester.runAsync(_image);
    addTearDown(image!.dispose);
    late BuildContext host;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildNoteTheme(Brightness.light),
        home: Builder(
          builder: (context) {
            host = context;
            return const SizedBox();
          },
        ),
      ),
    );
    final closed = showNoteDialog<void>(
      context: host,
      barrierDismissible: false,
      useSafeArea: false,
      builder: (_) => NoteScreenshotDialog(image: image),
    );
    await tester.pumpAndSettle();
    expect(find.byTooltip('复制').hitTestable(), findsNothing);
    await _draw(tester, const Offset(100, 100), const Offset(400, 300));
    expect(find.text('分享'), findsNothing);
    expect(find.text('保存文件'), findsNothing);
    expect(find.text('复制'), findsNothing);
    for (final icon in [
      LucideIcons.share2,
      LucideIcons.copy,
      LucideIcons.download,
    ]) {
      expect(find.byIcon(icon), findsOneWidget);
    }
    final picker = _ScreenshotPicker();
    FilePicker.platform = picker;
    addTearDown(() => FilePicker.platform = _ScreenshotPicker());
    await tester.tap(find.byTooltip('保存文件'));
    await tester.runAsync(
      () async => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pumpAndSettle();
    expect(picker.savedBytes, isNotEmpty);
    sharePlatform.status = ShareResultStatus.dismissed;
    await tester.tap(find.byTooltip('分享'));
    await tester.pumpAndSettle();
    final shared = sharePlatform.calls.single.files!.single;
    expect(await tester.runAsync(shared.readAsBytes), picker.savedBytes);

    final pending = Completer<String>();
    final calls = <MethodCall>[];
    const channel = MethodChannel('lightweight_notes/files');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) {
      calls.add(call);
      return pending.future;
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );
    await tester.tap(find.byTooltip('复制'));
    await tester.runAsync(
      () async => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pump();
    expect(calls, hasLength(1));
    expect(calls.single.method, 'writeClipboard');
    final payload = calls.single.arguments as Map;
    expect(payload['token'], startsWith('screenshot-'));
    expect(payload['text'], isNull);
    final expected = await tester.runAsync(
      () => prepareScreenshot(image, _selection(tester)!),
    );
    expect(payload['png'], expected!.bytes);
    expect(payload['png'], picker.savedBytes);
    for (final label in ['分享', '复制', '保存文件', '重新框选', '关闭截图']) {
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
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(find.byType(NoteScreenshotDialog), findsOneWidget);
    pending.complete('copy-revision');
    await tester.pumpAndSettle();
    await closed;
    expect(find.byType(NoteScreenshotDialog), findsNothing);
    expect(calls, hasLength(1));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'uncertain SDK submission retains capture until the original request reconciles',
    (tester) async {
      final image = (await tester.runAsync(_image))!;
      addTearDown(image.dispose);
      final controller = FileController()
        ..resultStage = NoteFileDeliveryStage.recovery;
      await _open(tester, image, controller: controller, asRoute: true);
      await _draw(tester, const Offset(100, 100), const Offset(400, 300));
      final region = _selection(tester);
      await tester.tap(find.byTooltip('分享'));
      await tester.pumpAndSettle();
      await tester.tap(target());
      await tester.runAsync(
        () async => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pumpAndSettle();
      expect(
        find.byType(NoteScreenshotDialog, skipOffstage: false),
        findsOneWidget,
      );
      expect(find.byType(NoteFileShareMenu), findsOneWidget);
      expect(find.byType(NoteFileSendDialog), findsNothing);
      expect(_selection(tester), region);
      expect(controller.calls, hasLength(1));
      await tester.tap(target(), warnIfMissed: false);
      await tester.pump();
      expect(controller.calls, hasLength(1));
      final original = controller.records.values.single;
      controller.records[original.requestId] = NoteFileTransfer(
        requestId: original.requestId,
        recipient: original.recipient,
        stage: NoteFileDeliveryStage.queued,
      );
      await tester.pump(const Duration(milliseconds: 1100));
      await tester.pumpAndSettle();
      expect(find.byType(NoteFileShareMenu), findsNothing);
      expect(find.byType(NoteScreenshotDialog), findsNothing);
      expect(controller.calls, hasLength(1));
    },
  );

  testWidgets('normal Windows actions share one compact bottom bar', (
    tester,
  ) async {
    final image = await tester.runAsync(_image);
    addTearDown(image!.dispose);
    await _open(
      tester,
      image,
      size: const Size(1100, 850),
      controller: FileController(),
    );
    await _draw(tester, const Offset(300, 220), const Offset(800, 620));
    final surface = find.byType(NoteGlassSurface);
    expect(surface, findsOneWidget);
    expect(find.byType(IconButton), findsNWidgets(5));
    for (final label in ['分享', '复制', '保存文件', '发送到设备']) {
      expect(find.text(label), findsNothing);
    }
    final bar = tester.getRect(surface);
    expect(bar.center.dx, closeTo(550, 1));
    expect(bar.top, greaterThan(700));
    expect(
      bar.height,
      lessThan(100),
      reason: 'operation bar follows its controls, not the window height',
    );
    for (final control in [
      find.byTooltip('重新框选'),
      find.byTooltip('分享'),
      find.byTooltip('保存文件'),
      find.byTooltip('复制'),
      find.byTooltip('关闭截图'),
    ]) {
      expect(control.hitTestable(), findsOneWidget);
      expect(bar.contains(tester.getCenter(control)), true);
    }
    await _evidence(tester, 'normal-windows-actions');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });
}
