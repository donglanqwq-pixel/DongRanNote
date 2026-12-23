import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:pdfrx/pdfrx.dart';
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/export_service.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'rotated cross-page PNG and PDF show matching page-clipped geometry',
    () async {
      final repository = await LibraryRepository.open(
        store: MemoryKeyValueStore(),
      );
      final media = MediaService(repository);
      final service = ExportService(media);
      await Directory('build/test_pdf_cache').create(recursive: true);
      Pdfrx.cacheDirectoryPath = Directory('build/test_pdf_cache')
          .absolute
          .path;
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
      final editor = EditorController(
        Notebook(
          id: 'book',
          title: 'Cross page',
          pages: [
            NotePage(
              id: 'one',
              width: 200,
              height: 200,
              objects: [
                NoteObject(
                  id: 'rectangle',
                  type: ObjectType.shape,
                  position: const Offset(-50, 140),
                  width: 300,
                  height: 20,
                  fillColor: 0xffff0000,
                  color: 0xffff0000,
                ),
              ],
            ),
            NotePage(id: 'two', width: 200, height: 200),
          ],
        ),
      );
      editor.selectIds({'rectangle'});
      editor.beginTransaction('rotate');
      editor.transformSelectionAcrossPages(rotation: 1.5707963267948966);
      editor.commitTransaction();
      final png = await service.export(
        editor.notebook,
        const ExportOptions(format: ExportFormat.png, scale: 1),
      );
      final zip = ZipDecoder().decodeBytes(png.bytes, verify: true);
      expect(zip.length, 2);
      final pages = [for (final file in zip) img.decodePng(file.content)!];
      final pdfBytes = await service.export(
        editor.notebook,
        const ExportOptions(format: ExportFormat.pdf, scale: 1),
      );
      await media.initializePdf();
      final pdf = await PdfDocument.openData(pdfBytes.bytes);
      try {
        expect(pdf.pages.length, 2);
        for (var page = 0; page < 2; page++) {
          expect(pages[page].width, 200);
          expect(pages[page].height, 200);
          final raster = await pdf.pages[page].render(width: 200, height: 200);
          expect(raster, isNotNull);
          for (final point in [
            const Offset(100, 20),
            const Offset(100, 100),
            const Offset(50, 20),
            const Offset(100, 190),
          ]) {
            final x = point.dx.toInt(), y = point.dy.toInt();
            final expectedRed = x == 100 && (page == 0 || y < 76);
            final pixel = pages[page].getPixel(x, y);
            expect(
              pixel.r > 240 && pixel.g < 20 && pixel.b < 20,
              expectedRed,
              reason: 'PNG page $page ($x,$y)',
            );
            final offset = (y * 200 + x) * 4;
            expect(
              raster!.pixels[offset + 2] > 240 &&
                  raster.pixels[offset + 1] < 20 &&
                  raster.pixels[offset] < 20,
              expectedRed,
              reason: 'PDF page $page ($x,$y)',
            );
          }
          raster!.dispose();
        }
      } finally {
        await pdf.dispose();
        media.dispose();
      }
    },
  );
}
