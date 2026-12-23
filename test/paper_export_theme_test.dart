import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:pdf/pdf.dart' as pdf;
import 'package:pdfrx/pdfrx.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/export_service.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Directory('build/test_pdf_cache').create(recursive: true);
    Pdfrx.cacheDirectoryPath = Directory('build/test_pdf_cache').absolute.path;
    Pdfrx.pdfiumModulePath = File('build/native_assets/windows/pdfium.dll')
        .absolute
        .path;
  });
  test('PDF export applies optional lightness while retaining photos, vectors and source bytes', () async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    final media = MediaService(repo);
    final service = ExportService(media);
    addTearDown(() async {
      media.dispose();
      await repo.close();
      debugDefaultTargetPlatformOverride = null;
    });
    final source = pdf.PdfDocument();
    final sourcePage = pdf.PdfPage(
      source,
      pageFormat: const pdf.PdfPageFormat(120, 160, marginAll: 0),
    );
    final g = sourcePage.getGraphics();
    g.setFillColor(pdf.PdfColors.white);
    g.drawRect(0, 0, 120, 160);
    g.fillPath();
    g.setFillColor(const pdf.PdfColor(.8, .6, .4));
    g.drawRect(10, 100, 30, 30);
    g.fillPath();
    final sourceBytes = await source.save();
    final pages = await media.importPdf(sourceBytes, 'source.pdf');
    final photo = img.Image(width: 10, height: 10);
    img.fill(photo, color: img.ColorRgb8(230, 130, 40));
    final object = (await media.importImage(
      Uint8List.fromList(img.encodePng(photo)),
      'photo.png',
    )).copyWith(position: const ui.Offset(70, 30), width: 20, height: 20);
    final page = pages.single.copyWith(
      objects: [
        object,
        NoteObject(
          id: 'shape',
          type: ObjectType.shape,
          position: const ui.Offset(10, 80),
          width: 30,
          height: 20,
          color: 0xff244066,
          fillColor: 0xff244066,
        ),
      ],
    );
    final note = Notebook(id: 'theme', title: 'Theme', pages: [page]);
    final themed = note.copyWith(
      pages: [
        page.copyWith(
          background: page.background.copyWith(
            pdfBrightnessInverted: true,
            theme: PaperTheme.dark,
          ),
        ),
      ],
    );
    final archive = await repo.exportNotebookSnapshot(themed);
    final restored = const SafeArchiveCodec()
        .decode(archive)
        .snapshot
        .notebooks
        .single;
    expect(restored.pages.single.background.pdfBrightnessInverted, isTrue);
    expect(restored.pages.single.background.theme, PaperTheme.dark);
    expect(restored.pages.single.objects.last.color, page.objects.last.color);
    var nativeCalls = 0;
    const channel = MethodChannel('lightweight_notes/files');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'composePdf') {
            nativeCalls++;
            return sourceBytes;
          }
          return null;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    final native = await service.export(note, const ExportOptions());
    expect(nativeCalls, 1);
    expect(native.preservedSourcePdfVectors, isTrue);
    nativeCalls = 0;
    const options = ExportOptions(
      paperTheme: PaperTheme.dark,
      adjustPdfBackground: true,
    );
    final dark = await service.export(note, options);
    expect(nativeCalls, 0);
    expect(dark.preservedSourcePdfVectors, isFalse);
    expect(dark.warnings, anyElement(contains('分辨率')));
    expect(await media.bytes(page.background.assetId!), sourceBytes);
    final doc = await PdfDocument.openData(dark.bytes);
    final bitmap = await doc.pages.single.render(
      width: 120,
      height: 160,
      fullWidth: 120,
      fullHeight: 160,
    );
    expect(bitmap, isNotNull);
    final rgba = bitmap!.pixels;
    // Pdfium pixel format is BGRA, while the screenshot encoder uses RGB.
    final corner = 4 * (5 * 120 + 5),
        picture = 4 * (35 * 120 + 75),
        ink = 4 * (90 * 120 + 20);
    expect(rgba[corner + 2], lessThan(30));
    expect(rgba[picture + 2], closeTo(230, 3));
    expect(rgba[picture + 1], closeTo(130, 3));
    expect(rgba[picture], closeTo(40, 3));
    expect(rgba[ink + 2], greaterThan(100));
    bitmap.dispose();
    await doc.dispose();
  });
}
