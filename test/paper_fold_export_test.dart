import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/paper_space.dart';
import 'package:lightweight_notes/data/export_service.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:pdf/pdf.dart' as pdf;
import 'package:pdfrx/pdfrx.dart';

import 'support/host_pdfium.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late LibraryRepository repo;
  late MediaService media;
  late ExportService exporter;

  setUpAll(() async {
    await Directory('build/test_pdf_cache').create(recursive: true);
    Pdfrx.cacheDirectoryPath = Directory('build/test_pdf_cache').absolute.path;
    useHostPdfium();
  });
  setUp(() async {
    repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    media = MediaService(repo);
    exporter = ExportService(media);
  });
  tearDown(() async {
    media.dispose();
    await repo.close();
    debugDefaultTargetPlatformOverride = null;
  });

  Notebook book(NotePage page) =>
      Notebook(id: 'fold', title: 'Fold', pages: [page]);
  NoteObject square(String id, double y, int color) => NoteObject(
    id: id,
    type: ObjectType.shape,
    position: ui.Offset(10, y),
    width: 12,
    height: 12,
    color: color,
    fillColor: color,
  );

  test(
    'fold selection is stable, idempotent and does not mutate the original',
    () {
      final original = NotePage(
        id: 'page',
        width: 60,
        height: 100,
        objects: [square('lower', 70, 0xff000000)],
      ).insertFold(50, 40);
      final page = original.appendObjects([square('gap', 60, 0xffff0000)]);
      final before = jsonEncode(page.toJson());
      const closed = ExportOptions(foldMode: ExportFoldMode.collapsed);
      const opened = ExportOptions(foldMode: ExportFoldMode.expanded);
      final projected = closed.pagesOf(book(page)).single.page;
      expect(projected.height, 100);
      expect(projected.objects.map((o) => o.id), ['lower']);
      expect(projected.objects.single.position.dy, 70);
      expect(identical(projected, closed.pageForOutput(page)), isTrue);
      expect(identical(projected, closed.pageForOutput(projected)), isTrue);
      expect(opened.pageForOutput(projected).height, 140);
      expect(opened.pageForOutput(projected).objects.map((o) => o.id), [
        'lower',
        'gap',
      ]);
      expect(jsonEncode(page.toJson()), before);
      expect(const ExportOptions().pageForOutput(page), same(page));
    },
  );

  test(
    'PNG and JPG split the shared source and omit inactive paper faces',
    () async {
      final source = img.Image(width: 120, height: 200);
      img.fillRect(
        source,
        x1: 0,
        y1: 0,
        x2: 119,
        y2: 99,
        color: img.ColorRgb8(240, 20, 20),
      );
      img.fillRect(
        source,
        x1: 0,
        y1: 100,
        x2: 119,
        y2: 199,
        color: img.ColorRgb8(20, 20, 240),
      );
      final asset = await repo.putAsset(
        Uint8List.fromList(img.encodePng(source)),
        filename: 'source.png',
        mimeType: 'image/png',
      );
      final page = NotePage(
        id: 'image',
        width: 60,
        height: 100,
        background: PageBackground(
          kind: BackgroundKind.image,
          assetId: asset.id,
        ),
        objects: [square('other-face', 5, 0xff00ff00)],
      ).addFace().insertFold(50, 40);
      for (final format in [ExportFormat.png, ExportFormat.jpg]) {
        final expanded = img.decodeImage(
          await exporter.renderImage(
            page,
            ExportOptions(format: format, scale: 1),
          ),
        )!;
        expect(expanded.height, 140);
        expect(expanded.getPixel(30, 20).r, greaterThan(220));
        expect(expanded.getPixel(30, 70).g, greaterThan(220));
        expect(expanded.getPixel(30, 120).b, greaterThan(220));
        // The green object lives on the inactive paper face, not in the file.
        expect(expanded.getPixel(15, 10).r, greaterThan(220));
        final closed = img.decodeImage(
          await exporter.renderImage(
            page,
            ExportOptions(
              format: format,
              scale: 1,
              foldMode: ExportFoldMode.collapsed,
            ),
          ),
        )!;
        expect(closed.height, 100);
        expect(closed.getPixel(30, 70).b, greaterThan(220));
      }
    },
  );

  test(
    'folded PDF preserves original image pixels and vector handwriting',
    () async {
      final source = img.Image(width: 120, height: 200);
      img.fillRect(
        source,
        x1: 0,
        y1: 0,
        x2: 119,
        y2: 99,
        color: img.ColorRgb8(240, 20, 20),
      );
      img.fillRect(
        source,
        x1: 0,
        y1: 100,
        x2: 119,
        y2: 199,
        color: img.ColorRgb8(20, 20, 240),
      );
      final asset = await repo.putAsset(
        Uint8List.fromList(img.encodePng(source)),
        filename: 'source.png',
        mimeType: 'image/png',
      );
      final page = NotePage(
        id: 'image',
        width: 60,
        height: 100,
        background: PageBackground(
          kind: BackgroundKind.image,
          assetId: asset.id,
        ),
        objects: [
          createInkStroke(const [
            InkPoint(5, 5),
            InkPoint(20, 5),
          ], const BrushPreset(width: 2)),
        ],
      ).insertFold(50, 40);
      final result = await exporter.export(book(page), const ExportOptions());
      final syntax = latin1.decode(result.bytes);
      expect(RegExp(r'/Width\s+120\b').hasMatch(syntax), isTrue);
      expect(RegExp(r'/Height\s+200\b').hasMatch(syntax), isTrue);
      expect(
        RegExp(r'/Subtype[\x00\t\n\f\r ]*/Form(?=[\x00\t\n\f\r ()<>\[\]/%]|$)')
            .hasMatch(syntax),
        isTrue,
      );
      final document = await PdfDocument.openData(result.bytes);
      try {
        expect(document.pages.single.height, 140);
        final bitmap = (await document.pages.single.render(
          width: 60,
          height: 140,
          fullWidth: 60,
          fullHeight: 140,
        ))!;
        try {
          final pixels = bitmap.pixels;
          expect(pixels[4 * (20 * 60 + 30) + 2], greaterThan(220));
          expect(pixels[4 * (70 * 60 + 30) + 1], greaterThan(220));
          expect(pixels[4 * (120 * 60 + 30)], greaterThan(220));
        } finally {
          bitmap.dispose();
        }
      } finally {
        await document.dispose();
      }
    },
  );

  test('iOS folded PDF source uses the existing raster fallback, without rewriting its asset', () async {
    final source = pdf.PdfDocument();
    pdf.PdfPage(source, pageFormat: const pdf.PdfPageFormat(60, 100));
    final bytes = await source.save();
    final imported = (await media.importPdf(bytes, 'source.pdf')).single;
    final page = imported.insertFold(50, 40);
    var nativeCalls = 0;
    const channel = MethodChannel('lightweight_notes/files');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'composePdf') nativeCalls++;
          return bytes;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    final result = await exporter.export(book(page), const ExportOptions());
    expect(nativeCalls, 0);
    expect(result.preservedSourcePdfVectors, isFalse);
    expect(result.warnings, anyElement(contains('分辨率')));
    expect(await media.bytes(imported.background.assetId!), bytes);
  });
}
