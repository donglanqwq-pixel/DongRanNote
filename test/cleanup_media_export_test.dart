import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:pdfrx/pdfrx.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/export_service.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';

import 'support/host_pdfium.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('PDF reuses embedded images after the display cache evicts originals', () async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    final reads = <String, int>{};
    final media = MediaService(
      repo,
      readOriginal: (id) async {
        reads.update(id, (count) => count + 1, ifAbsent: () => 1);
        return repo.readAsset(id);
      },
    );
    addTearDown(() async {
      media.dispose();
      await repo.close();
    });
    final assets = <String>[];
    final pages = <NotePage>[];
    for (var i = 0; i < MediaService.maxCacheEntries + 1; i++) {
      final pixels = img.Image(width: 12, height: 8);
      img.fill(pixels, color: img.ColorRgb8(40 + i * 4, 80, 180));
      final asset = await repo.putAsset(
        Uint8List.fromList(img.encodePng(pixels)),
        filename: 'generated-$i.png',
        mimeType: 'image/png',
      );
      assets.add(asset.id);
      pages.add(
        NotePage(
          id: 'page-$i',
          width: 60,
          height: 40,
          objects: [
            NoteObject(
              id: 'image-$i',
              type: ObjectType.image,
              assetId: asset.id,
              position: ui.Offset.zero,
              width: 60,
              height: 40,
            ),
          ],
        ),
      );
    }
    // Both consumers reuse an image whose decoded pixels have been evicted.
    pages.add(pages.first.copyWith(id: 'reused-object'));
    pages.add(
      NotePage(
        id: 'reused-background',
        width: 60,
        height: 40,
        background: PageBackground(
          kind: BackgroundKind.image,
          assetId: assets.first,
        ),
      ),
    );
    final result = await ExportService(media).export(
      Notebook(id: 'generated', title: 'Generated cache reuse', pages: pages),
      const ExportOptions(),
    );
    expect(result.pageCount, 27);
    final encodedPdf = latin1.decode(result.bytes);
    // Each original has one RGB stream and its alpha mask; no duplicate embed.
    expect(RegExp(r'/Width\s+12\b').allMatches(encodedPdf), hasLength(50));
    final report = Directory('artifacts/reports/verification/cleanup-media');
    await report.create(recursive: true);
    await File('${report.path}/image-reuse.pdf').writeAsBytes(result.bytes);
    await File('${report.path}/image-reads.json').writeAsString(
      jsonEncode({
        'uniqueAssets': assets.length,
        'totalReads': reads.values.fold<int>(0, (a, b) => a + b),
        'firstAssetReads': reads[assets.first],
        'pages': result.pageCount,
      }),
    );
    await Directory('build/tool-temp/cleanup-media-pdf')
        .create(recursive: true);
    Pdfrx.cacheDirectoryPath = Directory('build/tool-temp/cleanup-media-pdf')
        .absolute
        .path;
    useHostPdfium();
    await media.initializePdf();
    final document = await PdfDocument.openData(result.bytes);
    try {
      expect(document.pages, hasLength(27));
      for (final index in [0, 25, 26]) {
        final rendered = await document.pages[index].renderForDisplay();
        expect(rendered, isNotNull);
        try {
          final bytes = await rendered!.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          );
          final offset =
              ((rendered.height ~/ 2) * rendered.width + rendered.width ~/ 2) *
              4;
          expect(bytes!.getUint8(offset), closeTo(40, 1));
          expect(bytes.getUint8(offset + 1), closeTo(80, 1));
          expect(bytes.getUint8(offset + 2), closeTo(180, 1));
          await File('${report.path}/rendered-page-$index.jpg').writeAsBytes(
            img.encodeJpg(
              img.Image.fromBytes(
                width: rendered.width,
                height: rendered.height,
                bytes: bytes.buffer,
                bytesOffset: bytes.offsetInBytes,
                numChannels: 4,
              ),
            ),
          );
        } finally {
          rendered?.dispose();
        }
      }
    } finally {
      await document.dispose();
    }
    expect(
      reads.values.every((count) => count == 1),
      isTrue,
      reason:
          'Already embedded PDF content does not need original pixels again.',
    );
  });
}
