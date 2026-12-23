import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/paper_appearance.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/data/pdf_lightness.dart';
import 'package:pdf/pdf.dart' as pdf;
import 'package:pdfrx/pdfrx.dart';

class _CountingMedia extends MediaService {
  _CountingMedia(super.repository, {super.beforeCacheCommitForTesting})
    : super(reuseSourcePdf: true, pixelBudget: 8 * 1024 * 1024);
  var reads = 0;
  @override
  Future<Uint8List> bytes(String id) {
    reads++;
    return super.bytes(id);
  }
}

Future<Uint8List> fixture() async {
  final doc = pdf.PdfDocument();
  final canvas = pdf.PdfPage(
    doc,
    pageFormat: const pdf.PdfPageFormat(400, 400, marginAll: 0),
  ).getGraphics();
  canvas.setFillColor(pdf.PdfColors.white);
  canvas.drawRect(0, 0, 400, 400);
  canvas.fillPath();
  canvas.setFillColor(const pdf.PdfColor(.8, .6, .4));
  canvas.drawRect(200, 0, 200, 400);
  canvas.fillPath();
  return doc.save();
}

Future<List<int>> rgb(ui.Image image, double x) async {
  final b = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
  final i = 4 * ((image.height ~/ 2) * image.width + (image.width * x).floor());
  return List.generate(3, (k) => b.getUint8(i + k));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Directory('build/test_pdf_cache').create(recursive: true);
    Pdfrx.cacheDirectoryPath = Directory('build/test_pdf_cache').absolute.path;
    for (final path in [
      'build/native_assets/linux/libpdfium.so',
      'build/native_assets/macos/libpdfium.dylib',
      'build/native_assets/windows/pdfium.dll',
    ]) {
      if (File(path).existsSync()) {
        Pdfrx.pdfiumModulePath = File(path).absolute.path;
        break;
      }
    }
  });
  test('theme switch isolates exact and upgrade fallback; source PDF remains reusable', () async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    final media = _CountingMedia(repo);
    try {
      final bytes = await fixture();
      final light = (await media.importPdf(bytes, 'theme.pdf')).single;
      final dark = light.copyWith(
        background: light.background.copyWith(pdfBrightnessInverted: true),
      );
      final lo = await media.loadBackground(light, pixels: 320);
      expect(await rgb(lo, .25), [255, 255, 255]);
      final originalTint = await rgb(lo, .75);
      expect(
        media.background(dark, pixels: 320),
        isNull,
        reason: 'exact lookup reused the light raster',
      );
      expect(
        media.background(dark, pixels: 640, fallback: true),
        isNull,
        reason: 'upgrade fallback flashed the light raster',
      );
      final inverse = await media.loadBackground(dark, pixels: 320);
      expect(await rgb(inverse, .25), [0, 0, 0]);
      final tint = await rgb(inverse, .75);
      for (final (i, v) in [153, 102, 51].indexed) {
        expect(tint[i], closeTo(v, 2));
      }
      expect(
        media.background(dark, pixels: 640, fallback: true),
        same(inverse),
      );
      // A bounded cache may have evicted the unpinned light raster.
      final fallback = media.background(light, pixels: 640, fallback: true);
      if (fallback != null) expect(await rgb(fallback, .25), [255, 255, 255]);
      expect(await media.loadBackground(dark, pixels: 320), same(inverse));
      final original = await media.loadBackground(
        dark,
        pixels: 320,
        pdfLightness: PdfLightness.original,
      );
      expect(await rgb(original, .25), [255, 255, 255]);
      expect(await rgb(original, .75), originalTint);
      final forcedDark = await media.loadBackground(
        light,
        pixels: 320,
        pdfLightness: PdfLightness.dark,
      );
      expect(await rgb(forcedDark, .25), [0, 0, 0]);
      expect(
        media.backgroundKey(dark, pixels: 320),
        isNot(media.backgroundKey(light, pixels: 320)),
      );
      expect(
        media.backgroundKey(
          light,
          pixels: 320,
          pdfLightness: PdfLightness.dark,
        ),
        isNot(media.backgroundKey(dark, pixels: 320)),
      );
      media.pinPages([dark], pixels: 320);
      expect(
        media.pinnedKeys,
        contains(media.backgroundKey(dark, pixels: 320)),
      );
      expect(media.reads, 1);
      expect(media.cachedPixelBytes, lessThanOrEqualTo(media.pixelBudget));
      expect(await repo.readAsset(light.background.assetId!), bytes);
    } finally {
      media.dispose();
      await repo.close();
    }
  });
  test(
    'image backgrounds ignore PDF tone and retain their image cache key',
    () async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final media = MediaService(repo);
      try {
        final page = NotePage(
          id: 'image-page',
          background: PageBackground(
            kind: BackgroundKind.image,
            assetId: 'photo',
          ),
        );
        expect(
          media.backgroundKey(page, pdfLightness: PdfLightness.inverted),
          media.imageKey('photo'),
        );
        expect(
          media.backgroundKey(page, pdfLightness: PdfLightness.dark),
          media.backgroundKey(page),
        );
      } finally {
        media.dispose();
        await repo.close();
      }
    },
  );
  test(
    'export fails before over-budget PDF transform instead of reducing DPI',
    () async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final media = MediaService(
        repo,
        pixelBudget: 128 * 1024,
        preserveImagePixels: true,
      );
      try {
        final original = (await media.importPdf(
          await fixture(),
          'budget.pdf',
        )).single;
        final page = original.copyWith(
          background: original.background.copyWith(pdfBrightnessInverted: true),
        );
        await expectLater(
          media.loadBackground(page, pixels: 320),
          throwsA(isA<FormatException>()),
        );
        expect(media.cachedImageCount, 0);
        expect(media.cachedPixelBytes, 0);
      } finally {
        media.dispose();
        await repo.close();
      }
    },
  );
  test(
    'display transform reserves temporary pixels and disposes cached output',
    () async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final media = MediaService(repo, pixelBudget: 128 * 1024);
      ui.Image? rendered;
      try {
        final original = (await media.importPdf(
          await fixture(),
          'small.pdf',
        )).single;
        final page = original.copyWith(
          background: original.background.copyWith(pdfBrightnessInverted: true),
        );
        rendered = await media.loadBackground(page, pixels: 8192);
        expect(
          rendered.width * rendered.height * 4 * pdfLightnessWorkingCopies,
          lessThanOrEqualTo(media.pixelBudget),
        );
        expect(await rgb(rendered, .25), [0, 0, 0]);
        expect(media.cachedImageCount, 1);
      } finally {
        media.dispose();
        if (rendered != null) expect(rendered.debugDisposed, isTrue);
        expect(media.cachedPixelBytes, 0);
        await repo.close();
      }
    },
  );
  test('late light render cannot satisfy newly pinned dark request', () async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    final reached = Completer<void>(), release = Completer<void>();
    final media = _CountingMedia(
      repo,
      beforeCacheCommitForTesting: () async {
        if (!reached.isCompleted) {
          reached.complete();
          await release.future;
        }
      },
    );
    try {
      final light = (await media.importPdf(
        await fixture(),
        'theme.pdf',
      )).single;
      final dark = light.copyWith(
        background: light.background.copyWith(pdfBrightnessInverted: true),
      );
      Future<void> show(NotePage page) => media.preparePages(
        [page],
        pdfPixelsByPage: {page.id: 320},
        imageDemandsByAsset: const {},
      );
      final old = show(light);
      await reached.future;
      final latest = show(dark);
      release.complete();
      await Future.wait([old, latest]);
      expect(await rgb(media.background(dark, pixels: 320)!, .25), [0, 0, 0]);
      expect(media.background(light, pixels: 320), isNull);
      expect(media.errors, isEmpty);
    } finally {
      if (!release.isCompleted) release.complete();
      media.dispose();
      await repo.close();
    }
  });
}
