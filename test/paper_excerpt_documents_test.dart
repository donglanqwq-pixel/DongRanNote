import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/paper_space.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/data/paper_excerpt.dart';
import 'package:pdf/pdf.dart' as pdf;
import 'package:pdfrx/pdfrx.dart';

import 'support/font_fixtures.dart';
import 'support/host_pdfium.dart';

Future<ui.Image> _raster(MediaService media, PaperExcerpt excerpt) async {
  final raster = excerpt.objects.firstWhere((o) => o.type == ObjectType.image);
  final codec = await ui.instantiateImageCodec(
    await media.bytes(raster.assetId!),
  );
  try {
    return (await codec.getNextFrame()).image;
  } finally {
    codec.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final previousCacheDirectory = Pdfrx.cacheDirectoryPath;
  final previousModulePath = Pdfrx.pdfiumModulePath;
  tearDownAll(() {
    Pdfrx.cacheDirectoryPath = previousCacheDirectory;
    Pdfrx.pdfiumModulePath = previousModulePath;
  });
  setUpAll(() async {
    final cache = await Directory('build/tool-temp/paper-excerpt-pdf')
        .create(recursive: true);
    Pdfrx.cacheDirectoryPath = cache.absolute.path;
    useHostPdfium();
    await loadTestFonts([FixtureFont.genericSans]);
  });

  test(
    'PDF extraction renders a local high-resolution region and keeps source',
    () async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      addTearDown(repo.close);
      final media = MediaService(repo);
      addTearDown(media.dispose);
      final document = pdf.PdfDocument();
      final graphics = pdf.PdfPage(
        document,
        pageFormat: const pdf.PdfPageFormat(120, 200, marginAll: 0),
      ).getGraphics();
      graphics.setFillColor(pdf.PdfColors.white);
      graphics.drawRect(0, 0, 120, 200);
      graphics.fillPath();
      graphics.setFillColor(pdf.PdfColors.black);
      graphics.drawRect(20, 150, 10, 10);
      graphics.fillPath();
      final asset = await repo.putAsset(
        await document.save(),
        filename: 'source.pdf',
        mimeType: 'application/pdf',
      );
      final page = NotePage(
        id: 'pdf-page',
        width: 120,
        height: 200,
        background: PageBackground(kind: BackgroundKind.pdf, assetId: asset.id),
      );
      final note = Notebook(id: 'pdf', title: 'PDF 试题', pages: [page]);
      final excerpt = await PaperExcerptService(media).crop(
        note: note,
        page: page,
        region: const ui.Rect.fromLTWH(10, 30, 40, 30),
        isCurrent: () => true,
      );
      final image = await _raster(media, excerpt);
      try {
        expect(image.width, 120);
        expect(image.height, 90);
        final raw = (await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        ))!;
        // PDF's bottom-up source y=150..160 maps to page y=40..50.
        final black = raw.getUint8((45 * image.width + 45) * 4);
        final white = raw.getUint8((5 * image.width + 5) * 4);
        expect(black, lessThan(30));
        expect(white, greaterThan(225));
        expect(page.background.assetId, asset.id);
        expect(page.objects, isEmpty);
        final folded = page.insertFold(50, 30);
        final foldedBook = note.copyWith(pages: [folded]);
        final foldedExcerpt = await PaperExcerptService(media).crop(
          note: foldedBook,
          page: folded,
          region: const ui.Rect.fromLTWH(10, 40, 40, 50),
          isCurrent: () => true,
        );
        final foldedImage = await _raster(media, foldedExcerpt);
        try {
          expect(foldedImage.width, 120);
          expect(foldedImage.height, 150);
          final pixels = (await foldedImage.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          ))!;
          expect(
            pixels.getUint8((15 * foldedImage.width + 45) * 4),
            lessThan(30),
          );
          expect(
            pixels.getUint8((75 * foldedImage.width + 45) * 4),
            greaterThan(225),
          );
        } finally {
          foldedImage.dispose();
        }
      } finally {
        image.dispose();
      }
    },
  );

  test(
    'Markdown formulas become a standalone crop, not a source-library copy',
    () async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      addTearDown(repo.close);
      final media = MediaService(repo);
      addTearDown(media.dispose);
      final imported = await media.importDroppedPaper(
        utf8.encode(r'$$x^2+y^2=z^2$$'),
        'formula.md',
      );
      final page = imported.pages.first;
      final note = Notebook(id: 'markdown', title: '公式', pages: imported.pages);
      final excerpt = await PaperExcerptService(media).crop(
        note: note,
        page: page,
        region: ui.Rect.fromLTWH(0, 0, page.width, 120),
        isCurrent: () => true,
      );
      final image = await _raster(media, excerpt);
      try {
        expect(image.width, (page.width * 3).ceil());
        expect(image.height, 360);
        expect(
          excerpt.objects.where((o) => o.type == ObjectType.image),
          hasLength(1),
        );
        expect(excerpt.objects.last.link!.pageId, page.id);
        expect(page.background.kind, BackgroundKind.markdown);
      } finally {
        image.dispose();
      }
    },
  );

  test('page coordinates account for continuous layout but not scratchpad stacking', () {
    final pages = [
      NotePage(id: 'one', width: 100, height: 200),
      NotePage(id: 'two', width: 100, height: 300),
    ];
    final note = Notebook(id: 'note', title: 'note', pages: pages);
    expect(paperExcerptPageOffset(note, 1, 0), const ui.Offset(0, 224));
    expect(
      paperExcerptPageOffset(note.copyWith(scratchpadMode: true), 1, 0),
      ui.Offset.zero,
    );
    expect(pages.first.paperBands.single.offset, 0);
  });
}
