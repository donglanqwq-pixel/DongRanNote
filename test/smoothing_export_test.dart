import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:pdfrx/pdfrx.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/data/export_service.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'PNG and reopened PDF preserve each stroke smoothing strength',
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
      try {
        await media.initializePdf();
        for (final strength in [0.0, .5, 1.0]) {
          final stroke = createInkStroke(
            const [
              InkPoint(20, 20),
              InkPoint(80, 20, time: 10),
              InkPoint(80, 80, time: 20),
            ],
            BrushPreset(
              kind: BrushKind.ballpoint,
              color: 0xff000000,
              width: 2,
              pressureEnabled: false,
              speedEnabled: false,
              tiltEnabled: false,
              smoothing: strength,
            ),
          );
          final note = Notebook(
            id: 'smooth',
            title: 'smooth',
            pages: [
              NotePage(
                id: 'page',
                width: 120,
                height: 100,
                objects: [NoteObject.fromJson(stroke.toJson())],
              ),
            ],
          );
          final png = await service.export(
            note,
            const ExportOptions(format: ExportFormat.png, scale: 1),
          );
          final raster = img.decodePng(png.bytes)!;
          final pdfBytes = await service.export(
            note,
            const ExportOptions(format: ExportFormat.pdf, scale: 1),
          );
          final pdf = await PdfDocument.openData(pdfBytes.bytes);
          try {
            final image = (await pdf.pages.first.render(
              width: 120,
              height: 100,
            ))!;
            try {
              // The original corner must be ink only at zero rounding.
              final pngDark = raster.getPixel(80, 20).r < 128;
              final pdfDark = image.pixels[(20 * 120 + 80) * 4 + 2] < 128;
              expect(pngDark, strength == 0);
              expect(pdfDark, pngDark);
              final x = (80 - 7.5 * strength).floor();
              final y = (20 + 7.5 * strength).floor();
              expect(raster.getPixel(x, y).r, lessThan(200));
              expect(image.pixels[(y * 120 + x) * 4 + 2], lessThan(200));
            } finally {
              image.dispose();
            }
          } finally {
            await pdf.dispose();
          }
        }
      } finally {
        media.dispose();
      }
    },
  );
}
