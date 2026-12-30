import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/ui/note_painter.dart';
import 'package:pdf/pdf.dart' as pdf;
import 'package:pdfrx/pdfrx.dart';

import 'support/host_pdfium.dart';

class _EditorMedia extends MediaService {
  _EditorMedia(
    super.repository, {
    super.pixelBudget,
    super.beforeCacheCommitForTesting,
  }) : super(reuseSourcePdf: true);

  var reads = 0;

  @override
  Future<Uint8List> bytes(String id) {
    reads++;
    return super.bytes(id);
  }
}

// Subpixel strokes in the 2048-pixel preview become individually resolvable
// when zoomed. Horizontal strokes also expose gaps between adjacent tiles.
Future<Uint8List> _fixture({int pages = 1}) async {
  final document = pdf.PdfDocument();
  for (var index = 0; index < pages; index++) {
    final graphics = pdf.PdfPage(
      document,
      pageFormat: const pdf.PdfPageFormat(800, 600, marginAll: 0),
    ).getGraphics();
    graphics.setFillColor(pdf.PdfColors.white);
    graphics.drawRect(0, 0, 800, 600);
    graphics.fillPath();
    graphics.setStrokeColor(pdf.PdfColors.black);
    graphics.setLineWidth(.18);
    for (var x = 40.3; x < 780; x += 1.3) {
      graphics.drawLine(x, 20, x, 580);
    }
    for (var y = 20.7; y < 580; y += 7.3) {
      graphics.drawLine(40, y, 780, y);
    }
    graphics.strokePath();
    // Unequal landmarks catch a crop offset or source-page mix-up.
    graphics.setFillColor(const pdf.PdfColor(.25, .25, .25));
    graphics.drawRect(230 + index * 12, 340, 17, 29);
    graphics.fillPath();
  }
  return document.save();
}

Future<Uint8List> _paint(
  MediaService media,
  NotePage page,
  ui.Rect viewport,
  double scale, {
  bool editor = true,
}) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.scale(scale);
  canvas.translate(-viewport.left, -viewport.top);
  NotePainter(
    page: page,
    media: media,
    pdfPixels: 2048,
    allowBackgroundPreview: editor,
  ).paintBackground(canvas);
  final picture = recorder.endRecording();
  final image = await picture.toImage(
    (viewport.width * scale).round(),
    (viewport.height * scale).round(),
  );
  try {
    final data = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    return Uint8List.fromList(
      data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
    );
  } finally {
    image.dispose();
    picture.dispose();
  }
}

// Independent PDFium ROI rendering is the pixel oracle, not another cache
// lookup. Grayscale keeps the comparison independent of BGRA/RGBA ordering.
Future<Uint8List> _reference(
  Uint8List source,
  NotePage page,
  ui.Rect viewport,
  double scale,
) async {
  final document = await PdfDocument.openData(source);
  try {
    final pdfPage = document.pages[page.background.sourcePage];
    final crop = page.background.crop;
    final fullWidth = page.width / crop.width * scale;
    final fullHeight = page.height / crop.height * scale;
    final raster = (await pdfPage.render(
      x: (crop.left * fullWidth + viewport.left * scale).round(),
      y: (crop.top * fullHeight + viewport.top * scale).round(),
      width: (viewport.width * scale).round(),
      height: (viewport.height * scale).round(),
      fullWidth: fullWidth,
      fullHeight: fullHeight,
    ))!;
    try {
      return Uint8List.fromList([
        for (var i = 0; i < raster.pixels.length; i += 4) raster.pixels[i + 2],
      ]);
    } finally {
      raster.dispose();
    }
  } finally {
    await document.dispose();
  }
}

double _error(Uint8List rgba, Uint8List reference) {
  expect(rgba.length, reference.length * 4);
  var difference = 0;
  for (var i = 0; i < reference.length; i++) {
    difference += (rgba[i * 4] - reference[i]).abs();
  }
  return difference / reference.length;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final cache = await Directory('build/test_pdf_viewport_cache')
        .create(recursive: true);
    Pdfrx.cacheDirectoryPath = cache.absolute.path;
    useHostPdfium();
  });

  test('zoomed cropped PDF improves against PDFium without tile seams', () async {
    final repository = await LibraryRepository.open(
      store: MemoryKeyValueStore(),
    );
    final media = _EditorMedia(repository);
    try {
      final source = await _fixture();
      final original = (await media.importPdf(source, 'fine-lines.pdf')).single;
      final page = original.copyWith(
        width: 520,
        height: 450,
        background: original.background.copyWith(
          crop: const ui.Rect.fromLTWH(.15, .1, .65, .75),
        ),
      );
      const viewport = ui.Rect.fromLTWH(65, 90, 220, 130);
      const scale = 8.0;
      await media.preparePage(page, pixels: 2048);
      final preview = await _paint(media, page, viewport, scale);
      final reference = await _reference(source, page, viewport, scale);
      final initialRenders = media.pdfRenderCount;
      await media.preparePdfViewport({page: viewport}, scale);
      expect(media.pdfTileCount, greaterThan(0));
      expect(media.pdfRenderCount, greaterThan(initialRenders));
      final detailed = await _paint(media, page, viewport, scale);
      expect(
        _error(detailed, reference),
        lessThan(_error(preview, reference) * .75),
      );
      // No particular tile size or grid origin is assumed. Every output column
      // must agree with the independent crop, including all internal joins.
      final width = (viewport.width * scale).round();
      final height = (viewport.height * scale).round();
      for (var x = 0; x < width; x++) {
        var difference = 0;
        for (var y = 0; y < height; y++) {
          final i = y * width + x;
          difference += (detailed[i * 4] - reference[i]).abs();
        }
        expect(difference / height, lessThan(50), reason: 'output column $x');
      }
      expect(
        await _paint(media, page, viewport, scale, editor: false),
        orderedEquals(preview),
        reason: 'export/default painter must not inherit viewport detail',
      );
      final rendered = media.pdfRenderCount;
      await media.preparePdfViewport({page: viewport}, scale);
      final nestedPan = viewport.deflate(8).shift(const ui.Offset(2, 1));
      await media.preparePdfViewport({page: nestedPan}, scale);
      expect(
        media.pdfRenderCount,
        rendered,
        reason: 'a repeated or contained small pan reuses rendered coverage',
      );
      expect(media.reads, 1);
      expect(media.cachedPixelBytes, lessThanOrEqualTo(media.pixelBudget));
      expect(media.errors, isEmpty);
    } finally {
      media.dispose();
      await repository.close();
    }
  });

  test(
    'light tiles never overlay a dark page before its own detail is ready',
    () async {
      final repository = await LibraryRepository.open(
        store: MemoryKeyValueStore(),
      );
      final media = _EditorMedia(repository);
      try {
        final light = (await media.importPdf(
          await _fixture(),
          'tone.pdf',
        )).single;
        final dark = light.copyWith(
          background: light.background.copyWith(pdfBrightnessInverted: true),
        );
        const viewport = ui.Rect.fromLTWH(20, 160, 180, 110);
        await media.preparePage(light, pixels: 2048);
        await media.preparePdfViewport({light: viewport}, 8);
        final lightPixels = await _paint(media, light, viewport, 8);
        expect(lightPixels.first, 255);
        await media.preparePage(dark, pixels: 2048);
        final darkPreview = await _paint(
          media,
          dark,
          viewport,
          8,
          editor: false,
        );
        expect(
          await _paint(media, dark, viewport, 8),
          orderedEquals(darkPreview),
        );
        await media.preparePdfViewport({dark: viewport}, 8);
        expect(media.pdfTileCount, greaterThan(0));
        final darkPixels = await _paint(media, dark, viewport, 8);
        expect(darkPixels.first, 0);
        expect(darkPixels, isNot(orderedEquals(lightPixels)));
        // Going back must neither flash nor borrow the dark raster.
        await media.preparePage(light, pixels: 2048);
        await media.preparePdfViewport({light: viewport}, 8);
        expect(
          await _paint(media, light, viewport, 8),
          orderedEquals(lightPixels),
        );
        expect(media.reads, 1);
        expect(media.cachedPixelBytes, lessThanOrEqualTo(media.pixelBudget));
      } finally {
        media.dispose();
        await repository.close();
      }
    },
  );

  for (final suspend in [false, true]) {
    test(
      'late tile is discarded after ${suspend ? 'suspend' : 'leaving viewport'}',
      () async {
        final repository = await LibraryRepository.open(
          store: MemoryKeyValueStore(),
        );
        final reached = Completer<void>(), release = Completer<void>();
        var hold = false;
        final media = _EditorMedia(
          repository,
          beforeCacheCommitForTesting: () async {
            if (hold && !reached.isCompleted) {
              reached.complete();
              await release.future;
            }
          },
        );
        Future<void>? pending;
        try {
          final page = (await media.importPdf(
            await _fixture(),
            'obsolete.pdf',
          )).single;
          await media.preparePage(page, pixels: 2048);
          const viewport = ui.Rect.fromLTWH(95, 95, 180, 110);
          final preview = await _paint(media, page, viewport, 8);
          hold = true;
          pending = media.preparePdfViewport({page: viewport}, 8);
          await reached.future;
          if (suspend) {
            media.suspendPdfViewport();
          } else {
            final leaving = media.preparePdfViewport({}, 1);
            release.complete();
            await leaving;
          }
          if (!release.isCompleted) release.complete();
          await pending;
          expect(media.pdfTileCount, 0);
          expect(
            await _paint(media, page, viewport, 8),
            orderedEquals(preview),
          );
          expect(media.errors, isEmpty);
          // Cancellation does not poison subsequent requests on the same source.
          await media.preparePdfViewport({page: viewport}, 8);
          expect(media.pdfTileCount, greaterThan(0));
          expect(media.reads, 1);
        } finally {
          if (!release.isCompleted) release.complete();
          await pending;
          media.dispose();
          await repository.close();
        }
      },
    );
  }

  test(
    'page changes reuse the open document within the combined raster budget',
    () async {
      final repository = await LibraryRepository.open(
        store: MemoryKeyValueStore(),
      );
      final media = _EditorMedia(repository, pixelBudget: 24 * 1024 * 1024);
      var disposed = false;
      try {
        final pages = await media.importPdf(
          await _fixture(pages: 2),
          'two-pages.pdf',
        );
        const viewport = ui.Rect.fromLTWH(190, 130, 180, 110);
        for (final page in [pages.first, pages.last, pages.first]) {
          await media.preparePage(page, pixels: 2048);
          await media.preparePdfViewport({page: viewport}, 8);
          expect(
            media.background(page, pixels: 2048, fallback: true),
            isNotNull,
          );
          expect(media.pdfTileCount, greaterThan(0));
          expect(media.cachedPixelBytes, lessThanOrEqualTo(media.pixelBudget));
        }
        expect(media.reads, 1);
        await media.preparePdfViewport({}, 1);
        expect(media.pdfTileCount, 0);
        expect(media.cachedPixelBytes, lessThanOrEqualTo(media.pixelBudget));
        media.dispose();
        disposed = true;
        expect(media.cachedPixelBytes, 0);
      } finally {
        // The final disposal assertion is above; avoid disposing ChangeNotifier twice.
        if (!disposed) media.dispose();
        await repository.close();
      }
    },
  );
}
