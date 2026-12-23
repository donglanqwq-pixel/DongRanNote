import 'support/font_fixtures.dart';

import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/adaptive_eraser.dart';
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/core/interaction.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/viewport.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/ui/eraser_cursor.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';

class _RecordingEditor extends EditorController {
  _RecordingEditor(super.notebook);
  final radii = <double>[];
  @override
  bool eraseAcrossPages(
    Map<int, List<List<Offset>>> paths, {
    double radius = 8,
    bool wholeStroke = false,
  }) {
    radii.add(radius);
    return super.eraseAcrossPages(
      paths,
      radius: radius,
      wholeStroke: wholeStroke,
    );
  }
}

class _Harness {
  final key = GlobalKey<NoteCanvasState>();
  final capture = GlobalKey();
  final viewport = ViewportController();
  late final _RecordingEditor editor;
  late final InteractionCoordinator coordinator;
  late final LibraryRepository repo;
  late final MediaService media;
  int step = 0;
  double get radius => key.currentState!.effectiveEraserRadius;
  Future<void> open(
    WidgetTester tester, {

    Size size = const Size(600, 500),
    bool dark = false,
    double scale = 1,
  }) async {
    repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    media = MediaService(repo);
    editor = _RecordingEditor(
      Notebook.blank(
        width: 1600,
        height: 1600,
        background: PageBackground(
          kind: BackgroundKind.ruled,
          color: dark ? 0xff252c36 : 0xfffff8ef,
        ),
      ),
    );
    coordinator = InteractionCoordinator(
      viewport: viewport,
      fingerTool: InputTool.eraser,
      onAction: (a) => key.currentState?.handleAction(a),
      isSelectedHit: (_) => false,
    );
    coordinator.selectPencilTool(InputTool.eraser);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          brightness: dark ? Brightness.dark : Brightness.light,
          fontFamily: 'NotoSansSC',
        ),
        home: MediaQuery(
          data: MediaQueryData(size: size),
          child: Scaffold(
            body: RepaintBoundary(
              key: capture,
              child: SizedBox(
                width: size.width,
                height: size.height,
                child: NoteCanvas(
                  key: key,
                  editor: editor,
                  media: media,
                  viewport: viewport,
                  coordinator: coordinator,
                  brush: const BrushPreset(),
                  settings: const {
                    'adaptiveEraser': true,
                    'eraserRadius': 9,
                    'eraserMode': 'whole',
                  },
                  recognizer: null,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    viewport.setTransform(scale: scale, rotation: 0, translation: Offset.zero);
    await tester.pump();
  }

  Future<TestGesture> down(
    WidgetTester tester, {
    PointerDeviceKind kind = PointerDeviceKind.stylus,
  }) => tester.startGesture(const Offset(170, 180), pointer: 71, kind: kind);
  Future<void> move(
    WidgetTester tester,
    TestGesture input, {
    bool pump = true,
  }) async {
    step++;
    final before = radius;
    await input.moveTo(
      Offset(step.isEven ? 170 : 194, 180),
      timeStamp: Duration(milliseconds: step * 50),
    );
    // Every actual erase uses exactly the current displayed document radius.
    expect(editor.radii.last, radius);
    expect(key.currentState!.displayedEraserRadius, radius);
    if (pump) {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(radius, greaterThanOrEqualTo(before));
  }

  Future<void> scrub(
    WidgetTester tester,
    TestGesture input, {
    int until = 13,
  }) async {
    while (step < until) {
      await move(tester, input);
    }
  }

  Future<void> captureFrame(WidgetTester tester, String name) async {
    await tester.runAsync(() async {
      final boundary =
          capture.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await boundary.toImage(pixelRatio: 1);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      final png = data!.buffer.asUint8List();
      image.dispose();
      final folder = Directory('artifacts/reports/verification/eraser-cursor-motion');
      await folder.create(recursive: true);
      await File('${folder.path}/$name.png').writeAsBytes(png);
      await File('${folder.path}/$name.jpg')
          .writeAsBytes(img.encodeJpg(img.decodePng(png)!, quality: 82));
      await File('${folder.path}/$name.json').writeAsString(
        jsonEncode({
          'radiusDocument': radius,
          'radiusScreen': radius * viewport.scale,
          'scale': viewport.scale,
          'lastEraseRadius': editor.radii.last,
          'displayedRadius': key.currentState!.displayedEraserRadius,
        }),
      );
    });
  }

  Future<void> close(WidgetTester tester) async {
    key.currentState?.cancel();
    await tester.pumpWidget(const SizedBox());
    coordinator.dispose();
    viewport.dispose();
    editor.dispose();
    media.dispose();
    await repo.close();
  }
}

void main() {
  test(
    'minimum cursor radius stays inside its effective erase circle',
    () async {
      const radius = 2.0, scale = .1;
      const center = Offset(32, 32);
      final recording = TestRecordingCanvas();
      paintEraserCursor(
        recording,
        center: center,
        radius: radius,
        scale: scale,
      );
      final circles = recording.invocations
          .map((call) => call.invocation)
          .where((call) => call.memberName == #drawCircle)
          .toList();
      expect(circles, hasLength(3));
      for (final circle in circles) {
        final args = circle.positionalArguments;
        expect(args[0], center);
        final circleRadius = args[1] as double;
        final paint = args[2] as Paint;
        final halfStroke = paint.style == PaintingStyle.stroke
            ? paint.strokeWidth / 2
            : 0.0;
        expect(circleRadius, greaterThan(halfStroke));
        expect(circleRadius + halfStroke, lessThanOrEqualTo(radius));
        expect(paint.isAntiAlias, isTrue);
      }
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder)..scale(scale);
      paintEraserCursor(canvas, center: center, radius: radius, scale: scale);
      final picture = recorder.endRecording();
      final image = await picture.toImage(8, 8);
      final bytes = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!.buffer.asUint8List();
      var visiblePixels = 0;
      for (var y = 0; y < 8; y++) {
        for (var x = 0; x < 8; x++) {
          if (bytes[(y * 8 + x) * 4 + 3] == 0) continue;
          visiblePixels++;
          expect(
            (Offset(x + .5, y + .5) - center * scale).distance,
            lessThanOrEqualTo(radius * scale + 1),
          );
        }
      }
      expect(visiblePixels, greaterThan(0));
      final png = (await image.toByteData(format: ui.ImageByteFormat.png))!
          .buffer
          .asUint8List();
      final decoded = img.decodePng(png)!;
      final preview = img.Image(width: 8, height: 8)
        ..clear(img.ColorRgb8(255, 248, 239));
      img.compositeImage(preview, decoded);
      final folder = Directory('artifacts/reports/verification/eraser-cursor-motion');
      await folder.create(recursive: true);
      await File('${folder.path}/minimum-radius-2-scale-0.1.jpg')
          .writeAsBytes(img.encodeJpg(preview, quality: 82));
      await File('${folder.path}/minimum-radius-2-scale-0.1-enlarged.jpg')
          .writeAsBytes(
            img.encodeJpg(
              img.copyResize(
                preview,
                width: 320,
                height: 320,
                interpolation: img.Interpolation.nearest,
              ),
              quality: 82,
            ),
          );
      image.dispose();
      picture.dispose();
    },
  );
  for (final kind in [
    PointerDeviceKind.touch,
    PointerDeviceKind.stylus,
    PointerDeviceKind.invertedStylus,
  ]) {
    testWidgets('intermediate growth, redirected decay and idle: $kind', (
      tester,
    ) async {
      final h = _Harness();
      await h.open(tester);
      final input = await h.down(tester, kind: kind);
      await h.scrub(tester, input, until: 4);
      final before = h.radius;
      await h.move(tester, input, pump: false);
      expect(h.radius, before); // Target changes never jump the visible radius.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));
      final middle = h.radius;
      expect(middle, greaterThan(before));
      expect(middle, lessThan(13.5));
      // A slow forward movement immediately redirects this growing animation.
      await input.moveTo(
        const Offset(230, 180),
        timeStamp: const Duration(milliseconds: 450),
      );
      expect(h.radius, middle);
      expect(h.editor.radii.last, middle);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(h.radius, lessThan(middle));
      expect(h.radius, greaterThan(9));
      final calls = h.editor.radii.length;
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 160));
      expect(h.radius, 9);
      expect(
        h.editor.radii,
        hasLength(calls),
      ); // No erase is driven by animation.
      await input.up();
      expect(h.key.currentState!.displayedEraserRadius, isNull);
      final next = await h.down(tester, kind: kind);
      expect(h.radius, 9);
      await next.cancel();
      await h.close(tester);
    });
  }
  for (final ending in ['release', 'cancel', 'multitouch', 'page', 'detach']) {
    testWidgets('animation and idle timer clean up on $ending', (tester) async {
      final h = _Harness();
      await h.open(tester);
      final input = await h.down(tester, kind: PointerDeviceKind.touch);
      await h.scrub(tester, input);
      expect(h.radius, greaterThan(9));
      if (ending == 'release') {
        await input.up();
      }
      if (ending == 'cancel') {
        await input.cancel();
      }
      if (ending == 'multitouch') {
        final second = await tester.startGesture(
          const Offset(260, 260),
          pointer: 72,
        );
        expect(h.key.currentState!.displayedEraserRadius, isNull);
        await input.up();
        await second.up();
      }
      if (ending == 'page') {
        h.editor.addPage();
      }
      if (ending == 'detach') {
        await tester.pumpWidget(const SizedBox());
      }
      if (ending != 'detach') {
        expect(h.key.currentState!.displayedEraserRadius, isNull);
        expect(h.radius, 9);
      }
      await tester.pump(const Duration(seconds: 1));
      expect(tester.takeException(), isNull);
      await h.close(tester);
    });
  }

  testWidgets('animated radius and mouse exclusion', (tester) async {
    final h = _Harness();
    await h.open(tester);
    final mouse = await h.down(tester, kind: PointerDeviceKind.mouse);
    await h.scrub(tester, mouse);
    expect(h.radius, 9);
    await mouse.up();
    h.step = 0;
    final input = await h.down(tester);
    final detector = AdaptiveEraser()
      ..add(const Offset(170, 180), Duration.zero);
    for (var i = 1; i <= 10; i++) {
      final multiplier = detector.add(
        Offset(i.isEven ? 170 : 194, 180),
        Duration(milliseconds: i * 50),
      );
      final before = h.radius;
      await h.move(tester, input, pump: false);
      expect(h.radius, before);
      expect(h.radius, lessThanOrEqualTo(multiplier * 9));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
    }
    await input.up();
    await h.close(tester);
  });

  test(
    'cursor fill is translucent and circular edge has partial coverage',
    () async {
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      paintEraserCursor(
        canvas,
        center: const Offset(32.3, 32.7),
        radius: 20,
        scale: 1,
      );
      final picture = recorder.endRecording();
      final image = await picture.toImage(65, 65);
      final data = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!
          .buffer
          .asUint8List();
      int alpha(int x, int y) => data[(y * 65 + x) * 4 + 3];
      expect(alpha(32, 32), inInclusiveRange(45, 47));
      expect(alpha(0, 0), 0);
      final edgeAlphas = <int>{};
      for (var y = 10; y < 55; y++) {
        for (var x = 10; x < 55; x++) {
          final d =
              (Offset(x + .5, y + .5) - const Offset(32.3, 32.7)).distance;
          if (d > 19.5 && d < 20.6) edgeAlphas.add(alpha(x, y));
        }
      }
      expect(edgeAlphas.where((a) => a > 0 && a < 45).length, greaterThan(3));
      image.dispose();
      picture.dispose();
    },
  );
  test('cursor preserves the colors of a raster image underneath', () async {
    final sourceRecorder = ui.PictureRecorder();
    final sourceCanvas = Canvas(sourceRecorder);
    sourceCanvas.drawRect(
      const Rect.fromLTWH(0, 0, 32, 64),
      Paint()..color = const Color(0xff203040),
    );
    sourceCanvas.drawRect(
      const Rect.fromLTWH(32, 0, 32, 64),
      Paint()..color = const Color(0xffc08040),
    );
    final sourcePicture = sourceRecorder.endRecording();
    final source = await sourcePicture.toImage(64, 64);
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder)..drawImage(source, Offset.zero, Paint());
    paintEraserCursor(
      canvas,
      center: const Offset(32, 32),
      radius: 20,
      scale: 1,
    );
    final picture = recorder.endRecording();
    final image = await picture.toImage(64, 64);
    final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!
        .buffer
        .asUint8List();
    for (final (x, rgb) in [
      (27, [0x20, 0x30, 0x40]),
      (37, [0xc0, 0x80, 0x40]),
    ]) {
      for (var channel = 0; channel < 3; channel++) {
        final expected = rgb[channel] * .82 + [189, 217, 232][channel] * .18;
        expect(bytes[(32 * 64 + x) * 4 + channel], closeTo(expected, 2));
      }
    }
    image.dispose();
    picture.dispose();
    source.dispose();
    sourcePicture.dispose();
  });
  for (final size in [const Size(390, 844), const Size(1100, 850)]) {
    for (final dark in [false, true]) {
      for (final scale in [.6, 2.0]) {
        final name = '${size.width.toInt()}-${dark ? 'dark' : 'light'}-$scale';
        testWidgets('actual canvas motion frames $name', (tester) async {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          await tester.runAsync(() async {
            await (FontLoader('NotoSansSC')..addFont(
                  loadFontFixture('assets/fonts/NotoSansSC-Regular.ttf'),
                ))
                .load();
          });
          final h = _Harness();
          await h.open(tester, size: size, dark: dark, scale: scale);
          final input = await h.down(tester);
          await tester.pump();
          await h.captureFrame(tester, '$name-1-enter');
          await h.scrub(tester, input, until: 5);
          expect(h.radius, inExclusiveRange(9, 13.5));
          await h.captureFrame(tester, '$name-2-growing');
          await h.scrub(tester, input);
          await tester.pump(const Duration(milliseconds: 100));
          expect(h.radius, closeTo(22.5, .001));
          await h.captureFrame(tester, '$name-3-full');
          await tester.pump(const Duration(milliseconds: 200));
          await tester.pump(const Duration(milliseconds: 65));
          expect(h.radius, inExclusiveRange(9, 22.5));
          await h.captureFrame(tester, '$name-4-shrinking');
          await tester.pump(const Duration(milliseconds: 100));
          expect(h.radius, 9);
          await h.captureFrame(tester, '$name-5-base');
          await input.up();
          await h.close(tester);
        });
      }
    }
  }
}
