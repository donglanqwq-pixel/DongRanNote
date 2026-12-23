import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/export_service.dart';
import 'package:lightweight_notes/ui/export_preview.dart';
import 'package:lightweight_notes/ui/menu_motion.dart';
import 'package:material_ui/material_ui.dart';

const _captureKey = ValueKey('corner-capture');
const _evidenceDirectory =
    'artifacts/reports/verification/export-all-pages-20261201/corners';

Uint8List _paperPng(NotePage page, int red, int green, int blue) {
  final image = img.Image(
    width: page.width.round(),
    height: page.height.round(),
  );
  img.fill(image, color: img.ColorRgba8(red, green, blue, 255));
  return Uint8List.fromList(img.encodePng(image));
}

Widget _host({
  required NotePage page,
  required double width,
  required Brightness brightness,
  required Future<Uint8List> Function(NotePage, ExportOptions) render,
  double textScale = 1,
  ExportOptions options = const ExportOptions(),
}) => MaterialApp(
  theme: ThemeData(brightness: brightness),
  home: MediaQuery(
    data: MediaQueryData(textScaler: TextScaler.linear(textScale)),
    child: Scaffold(
      body: Center(
        child: RepaintBoundary(
          key: _captureKey,
          child: ColoredBox(
            color: brightness == Brightness.light
                ? const Color(0xffe4e7ec)
                : const Color(0xff20242c),
            child: SizedBox(
              width: width,
              height: 260,
              child: Center(
                child: ExportPreview(
                  page: page,
                  options: options,
                  render: render,
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  ),
);

Future<void> _waitForImages(WidgetTester tester, int count) async {
  for (var i = 0; i < 50; i++) {
    await tester.pump();
    if (find.byType(Image).evaluate().length == count) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
  }
  expect(find.byType(Image), findsNWidgets(count));
}

Future<img.Image> _capture(WidgetTester tester, String name) async {
  final result = await tester.runAsync(() async {
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(_captureKey),
    );
    final image = await boundary.toImage(pixelRatio: 3);
    final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!
        .buffer
        .asUint8List();
    image.dispose();
    final directory = Directory(_evidenceDirectory);
    await directory.create(recursive: true);
    await File('${directory.path}/$name.png').writeAsBytes(bytes);
    return img.decodePng(bytes)!;
  });
  return result!;
}

void _expectClippedPixels(
  WidgetTester tester,
  img.Image image,
  NotePage page,
  Brightness brightness,
) {
  final capture = tester.getRect(find.byKey(_captureKey));
  final paper = tester
      .getRect(find.byKey(ValueKey('export-preview-paper-${page.id}')))
      .shift(-capture.topLeft);
  final background = brightness == Brightness.light
      ? [228, 231, 236]
      : [32, 36, 44];
  List<int> rgb(Offset point) {
    final pixel = image.getPixel(
      (point.dx * 3).floor(),
      (point.dy * 3).floor(),
    );
    return [pixel.r.toInt(), pixel.g.toInt(), pixel.b.toInt()];
  }

  for (final corner in [
    paper.topLeft + const Offset(.2, .2),
    paper.topRight + const Offset(-.2, .2),
    paper.bottomLeft + const Offset(.2, -.2),
    paper.bottomRight + const Offset(-.2, -.2),
  ]) {
    expect(
      rgb(corner),
      background,
      reason: 'All four paper corners reveal the host',
    );
  }
  // Verify actual opaque image reaches the middle of each edge: an inset image
  // or mismatched aspect ratio must not masquerade as rounded clipping.
  for (final edge in [
    paper.topCenter + const Offset(0, 1),
    paper.bottomCenter + const Offset(0, -1),
    paper.centerLeft + const Offset(1, 0),
    paper.centerRight + const Offset(-1, 0),
  ]) {
    expect(rgb(edge), isNot(background));
  }
}

void main() {
  for (final scenario in [
    (
      name: 'light-portrait',
      brightness: Brightness.light,
      width: 300.0,
      pageWidth: 120.0,
      pageHeight: 180.0,
      textScale: 1.0,
    ),
    (
      name: 'dark-landscape',
      brightness: Brightness.dark,
      width: 300.0,
      pageWidth: 180.0,
      pageHeight: 120.0,
      textScale: 1.0,
    ),
    (
      name: 'light-narrow-large-text',
      brightness: Brightness.light,
      width: 76.0,
      pageWidth: 120.0,
      pageHeight: 180.0,
      textScale: 2.0,
    ),
    (
      name: 'dark-narrow-large-text',
      brightness: Brightness.dark,
      width: 76.0,
      pageWidth: 180.0,
      pageHeight: 120.0,
      textScale: 2.0,
    ),
  ]) {
    testWidgets(
      '${scenario.name} clips rendered paper without changing bytes',
      (tester) async {
        final page = NotePage(
          id: scenario.name,
          width: scenario.pageWidth,
          height: scenario.pageHeight,
        );
        final bytes = _paperPng(page, 250, 245, 230);
        await tester.pumpWidget(
          _host(
            page: page,
            width: scenario.width,
            brightness: scenario.brightness,
            textScale: scenario.textScale,
            render: (_, _) async => bytes,
          ),
        );
        await tester.pump(const Duration(milliseconds: 150));
        await _waitForImages(tester, 1);
        await tester.pumpAndSettle();
        final clipFinder = find.byKey(
          ValueKey('export-preview-paper-${page.id}'),
        );
        final clip = tester.widget<ClipRRect>(clipFinder);
        expect(clip.borderRadius, BorderRadius.circular(6));
        final size = tester.getSize(clipFinder);
        expect(size.height, lessThanOrEqualTo(220));
        expect(
          size.width / size.height,
          closeTo(page.width / page.height, 1e-6),
        );
        expect(
          identical(
            (tester.widget<Image>(find.byType(Image)).image as MemoryImage)
                .bytes,
            bytes,
          ),
          isTrue,
        );
        final image = await _capture(tester, scenario.name);
        _expectClippedPixels(tester, image, page, scenario.brightness);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      },
    );
  }

  testWidgets('crossfade keeps both rendered images within the paper clip', (
    tester,
  ) async {
    final page = NotePage(id: 'crossfade', width: 120, height: 180);
    final oldBytes = _paperPng(page, 250, 245, 230);
    final newBytes = _paperPng(page, 95, 155, 220);
    final next = Completer<Uint8List>();
    var calls = 0;
    Future<Uint8List> render(NotePage _, ExportOptions options) =>
        ++calls == 1 ? Future.value(oldBytes) : next.future;
    Widget host(ExportOptions options) => _host(
      page: page,
      width: 300,
      brightness: Brightness.dark,
      render: render,
      options: options,
    );
    await tester.pumpWidget(host(const ExportOptions()));
    await tester.pump(const Duration(milliseconds: 150));
    await _waitForImages(tester, 1);
    await tester.pumpAndSettle();
    await tester.pumpWidget(
      host(const ExportOptions(paperTheme: PaperTheme.dark)),
    );
    await tester.pump(const Duration(milliseconds: 150));
    expect(find.byType(Image), findsOneWidget);
    final waiting = await _capture(tester, 'crossfade-waiting');
    _expectClippedPixels(tester, waiting, page, Brightness.dark);
    next.complete(newBytes);
    await _waitForImages(tester, 2);
    await tester.pump(const Duration(milliseconds: 60));
    final clip = find.byKey(const ValueKey('export-preview-paper-crossfade'));
    expect(
      find.descendant(of: clip, matching: find.byType(Image)),
      findsNWidgets(2),
    );
    final fades = tester.widgetList<FadeTransition>(
      find.descendant(
        of: find.byType(NoteContentTransition),
        matching: find.byType(FadeTransition),
      ),
    );
    expect(
      fades.where((fade) => fade.opacity.value > 0 && fade.opacity.value < 1),
      hasLength(2),
    );
    final midpoint = await _capture(tester, 'crossfade-midpoint');
    _expectClippedPixels(tester, midpoint, page, Brightness.dark);
    await tester.pumpAndSettle();
    expect(find.byType(Image), findsOneWidget);
    final complete = await _capture(tester, 'crossfade-complete');
    _expectClippedPixels(tester, complete, page, Brightness.dark);
    expect(calls, 2);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'extremely thin paper limits corner radius to half the short edge',
    (tester) async {
      final page = NotePage(id: 'thin', width: 2, height: 180);
      final bytes = _paperPng(page, 250, 245, 230);
      await tester.pumpWidget(
        _host(
          page: page,
          width: 300,
          brightness: Brightness.light,
          render: (_, _) async => bytes,
        ),
      );
      await tester.pump(const Duration(milliseconds: 150));
      await _waitForImages(tester, 1);
      await tester.pumpAndSettle();
      final finder = find.byKey(const ValueKey('export-preview-paper-thin'));
      final size = tester.getSize(finder);
      expect(
        tester.widget<ClipRRect>(finder).borderRadius,
        BorderRadius.circular(math.min(size.width, size.height) / 2),
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
