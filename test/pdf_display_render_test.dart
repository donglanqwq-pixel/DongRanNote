import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pdf/pdf.dart' as pdf;
import 'package:pdfrx/pdfrx.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/data/pdf_fonts_native.dart';
import 'package:lightweight_notes/data/pdf_math_font.dart';

Future<Uint8List> _sourcePdf({int pages = 1}) async {
  final document = pdf.PdfDocument();
  for (var i = 0; i < pages; i++) {
    final page = pdf.PdfPage(
      document,
      pageFormat: const pdf.PdfPageFormat(800, 600, marginAll: 0),
    );
    final canvas = page.getGraphics();
    canvas.setFillColor(pdf.PdfColors.white);
    canvas.drawRect(0, 0, 800, 600);
    canvas.fillPath();
    canvas.setStrokeColor(pdf.PdfColors.black);
    canvas.setLineWidth(.25);
    for (var x = 200.0; x < 300; x += 3) {
      canvas.drawLine(x, 100, x, 500);
    }
    canvas.strokePath();
  }
  return document.save();
}

class _EditorMedia extends MediaService {
  _EditorMedia(super.repository) : super(reuseSourcePdf: true);
  int reads = 0;

  @override
  Future<Uint8List> bytes(String id) {
    reads++;
    return super.bytes(id);
  }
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

  // ReportLab UnicodeCIDFont('STSong-Light'), UniGB-UCS2-H without a font
  // stream. The two lines deliberately use one face for CJK, ASCII and maths.
  final fonts = '${Platform.environment['SystemRoot']}/Fonts';
  Future<void> checkMixedText({Uint8List? substitute}) async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    final media = _EditorMedia(repo);
    try {
      if (substitute != null) {
        await media.initializePdf();
        await PdfrxEntryFunctions.instance.addFontData(
          face: 'STSong-Light',
          data: substitute,
          resolvedFace: 'STSongStd-Light',
        );
      }
      final data = await File('test/fixtures/unembedded-stsong.pdf').readAsBytes();
      final page = (await media.importPdf(data, 'mixed.pdf')).single;
      await media.loadBackground(page, pixels: 1536);
      final image = media.background(page, pixels: 1536)!;
      final pixels = (await image.toByteData())!;
      final scale = image.width / 384;
      bool ink(int x, int top, int width, int height) {
        for (var y = (top * scale).round(); y < (top + height) * scale; y++) {
          for (var col = (x * scale).round(); col < (x + width) * scale; col++) {
            if (pixels.getUint8((y * image.width + col) * 4) < 140) return true;
          }
        }
        return false;
      }
      for (var i = 0; i < 6; i++) {
        expect(ink(14 + 24 * i, 10, 20, 34), isTrue, reason: '中文间距测试'[i]);
      }
      expect(ink(158, 10, 15, 34), isFalse);
      expect(ink(176, 10, 10, 34), isTrue);
      expect(ink(220, 10, 12, 34), isTrue);
      const symbols = '√πξ∈−⋯₀₁₋ₙ∛∼';
      for (var i = 0; i < symbols.length; i++) {
        expect(ink(4 + i * 32, 50, 26, 44), isTrue, reason: symbols[i]);
      }
      expect(await media.bytes(page.background.assetId!), data);
    } finally {
      media.dispose();
      await repo.close();
    }
  }
  test('first PDF paint preserves Chinese advances and inline maths', checkMixedText,
      skip: !Platform.isWindows ||
      !File('$fonts/NotoSerifSC-VF.ttf').existsSync() ||
      !File('$fonts/seguisym.ttf').existsSync());

  // The checked-in Web typeface supplies real TrueType tables with compressed
  // hmtx. Android TTCs are taken from a local SDK image, not distributed.
  final android = Platform.environment['NOTE_ANDROID_FONT_DIR'];
  for (final candidate in [
    'assets/fonts/NotoSerifSC-Regular.ttf',
    if (android != null) ...[
      '$android/NotoSerifCJK-Regular.ttc',
      '$android/NotoSansCJK-Regular.ttc',
    ],
  ]) {
    test('mobile PDF symbol paths and CID widths: $candidate', () async {
      final paths = await File('assets/fonts/pdf-math-paths.bin').readAsBytes();
      final face = candidate.endsWith('.ttc')
          ? await prepareMobilePdfFont([candidate], paths)
          : mobilePdfFace(pdfChineseTables(await File(candidate).readAsBytes()), paths);
      expect(face, isNotNull);
      await checkMixedText(substitute: face!);
    });
  }

  test('real PDF bitmap upgrades while old preview and source bytes survive', () async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    final media = _EditorMedia(repo);
    try {
      final bytes = await _sourcePdf();
      final page = (await media.importPdf(
        bytes,
        'resolution-fixture.pdf',
      )).single;
      await media.preparePages(
        [page],
        pdfPixelsByPage: {page.id: 512},
        imageDemandsByAsset: const {},
      );
      final low = media.background(page, pixels: 512)!;
      expect(low.width, 512);
      media.pinPages(
        [page],
        pdfPixelsByPage: {page.id: 4096},
        imageDemandsByAsset: const {},
      );
      expect(
        identical(media.background(page, pixels: 4096, fallback: true), low),
        isTrue,
      );
      await media.preparePages(
        [page],
        pdfPixelsByPage: {page.id: 4096},
        imageDemandsByAsset: const {},
      );
      final high = media.background(page, pixels: 4096)!;
      expect(high.width, 4096);
      expect(high.height, 3072);
      expect(media.cachedPixelBytes, lessThanOrEqualTo(media.pixelBudget));
      expect(media.reads, 1);
      expect(await repo.readAsset(page.background.assetId!), bytes);
      // Source aspect is 4:3; stretching it to a square requires enough source
      // pixels on the formerly shorter axis too, not just a 2048 long edge.
      final square = page.copyWith(width: 800, height: 800);
      await media.preparePages(
        [square],
        pdfPixelsByPage: {square.id: 2048},
        imageDemandsByAsset: const {},
      );
      final stretched = media.background(square, pixels: 2048)!;
      expect(stretched.height, greaterThanOrEqualTo(2040));
      expect(stretched.width, greaterThan(2048));
    } finally {
      media.dispose();
      await repo.close();
    }
  });

  test('real PDF rendering respects a small cache budget', () async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    final media = MediaService(repo, pixelBudget: 128 * 1024);
    try {
      final page = (await media.importPdf(
        await _sourcePdf(),
        'budget.pdf',
      )).single;
      await media.preparePages(
        [page],
        pdfPixelsByPage: {page.id: 8192},
        imageDemandsByAsset: const {},
      );
      expect(media.background(page, pixels: 8192), isNotNull);
      expect(media.cachedPixelBytes, lessThanOrEqualTo(media.pixelBudget));
    } finally {
      media.dispose();
      await repo.close();
    }
  });

  test('visible page-count changes resize cached PDF without blanking or rerendering', () async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    final reached = Completer<void>(), release = Completer<void>();
    var hold = false;
    final media = MediaService(
      repo,
      pixelBudget: 8 * 1024 * 1024,
      beforeCacheCommitForTesting: () async {
        if (hold && !reached.isCompleted) {
          reached.complete();
          await release.future;
        }
      },
    );
    try {
      final pages = await media.importPdf(
        await _sourcePdf(pages: 3),
        'three.pdf',
      );
      await media.preparePages(
        [pages.first],
        pixels: 1400,
        imageDemandsByAsset: const {},
      );
      final old = media.background(pages.first, pixels: 1400)!;
      expect(media.pdfRenderCount, 1);
      hold = true;
      final update = media.preparePages(
        pages,
        pixels: 1400,
        imageDemandsByAsset: const {},
      );
      await reached.future;
      expect(media.background(pages.first, pixels: 1400), same(old));
      expect(old.debugDisposed, isFalse);
      release.complete();
      await update;
      expect(
        media.pdfRenderCount,
        3,
        reason: 'cached first page must not render again',
      );
      for (final page in pages) {
        expect(media.background(page, pixels: 1400), isNotNull);
      }
      expect(media.cachedPixelBytes, lessThanOrEqualTo(media.pixelBudget));
      final resized = media.background(pages.first, pixels: 1400)!;
      await media.preparePages(
        [pages.first],
        pixels: 1400,
        imageDemandsByAsset: const {},
      );
      expect(media.background(pages.first, pixels: 1400), same(resized));
      expect(
        media.pdfRenderCount,
        3,
        reason: 'a larger budget alone is not invalidation',
      );
    } finally {
      if (!release.isCompleted) release.complete();
      media.dispose();
      await repo.close();
    }
  });

  test('resolution fallback remains pinned under unrelated cache pressure until swap', () async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    final reached = Completer<void>(), release = Completer<void>();
    var hold = false;
    final media = MediaService(
      repo,
      pixelBudget: 1024 * 1024,
      beforeCacheCommitForTesting: () async {
        if (hold && !reached.isCompleted) {
          reached.complete();
          await release.future;
        }
      },
    );
    try {
      final pages = await media.importPdf(
        await _sourcePdf(pages: 2),
        'two.pdf',
      );
      await media.preparePages(
        [pages.first],
        pixels: 512,
        imageDemandsByAsset: const {},
      );
      final old = media.background(pages.first, pixels: 512)!;
      media.pinPages(
        [pages.first],
        pixels: 2048,
        imageDemandsByAsset: const {},
      );
      await media.loadBackground(pages.last, pixels: 512);
      expect(
        media.background(pages.first, pixels: 2048, fallback: true),
        same(old),
      );
      expect(old.debugDisposed, isFalse);
      hold = true;
      final update = media.preparePages(
        [pages.first],
        pixels: 2048,
        imageDemandsByAsset: const {},
      );
      await reached.future;
      expect(
        media.background(pages.first, pixels: 2048, fallback: true),
        same(old),
      );
      release.complete();
      await update;
      expect(media.background(pages.first, pixels: 2048), isNotNull);
      expect(media.cachedPixelBytes, lessThanOrEqualTo(media.pixelBudget));
    } finally {
      if (!release.isCompleted) release.complete();
      media.dispose();
      await repo.close();
    }
  });

  test(
    'rendered PDF is discarded when viewport leaves before commit',
    () async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final rendered = Completer<void>(), release = Completer<void>();
      final media = MediaService(
        repo,
        beforeCacheCommitForTesting: () async {
          rendered.complete();
          await release.future;
        },
      );
      try {
        final page = (await media.importPdf(
          await _sourcePdf(),
          'obsolete.pdf',
        )).single;
        final preparation = media.preparePages(
          [page],
          pdfPixelsByPage: {page.id: 512},
          imageDemandsByAsset: const {},
        );
        await rendered.future;
        media.pinPages([
          NotePage(id: 'elsewhere'),
        ], imageDemandsByAsset: const {});
        release.complete();
        await preparation;
        expect(media.cachedPixelBytes, 0);
        expect(media.errors, isEmpty);
      } finally {
        media.dispose();
        await repo.close();
      }
    },
  );
}
