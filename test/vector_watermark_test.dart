import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:lightweight_notes/core/brand_watermark.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/export_service.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:lightweight_notes/platform/third_party_licenses.dart';

import 'support/font_fixtures.dart';
import 'support/host_pdfium.dart';

const evidence =
    'artifacts/reports/verification/vector-watermark-20261117/software-icon';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late MediaService media;
  late ExportService service;
  late Notebook note;
  setUp(() async {
    final repository = await LibraryRepository.open(
      store: MemoryKeyValueStore(),
    );
    media = MediaService(repository);
    service = ExportService(media);
    note = Notebook(
      id: 'vector-watermark',
      title: 'Vector',
      pages: [
        NotePage(
          id: 'page',
          width: 300,
          height: 200,
          objects: [
            NoteObject(
              id: 'mark',
              type: ObjectType.shape,
              position: const ui.Offset(8, 8),
              width: 4,
              height: 4,
            ),
          ],
        ),
      ],
    );
    await Directory(evidence).create(recursive: true);
    await Directory('build/test_pdf_cache').create(recursive: true);
    Pdfrx.cacheDirectoryPath = Directory('build/test_pdf_cache').absolute.path;
    useHostPdfium();
  });
  tearDown(() => media.dispose());

  test(
    'brand artwork license is registered offline on native platforms',
    () async {
      LicenseRegistry.reset();
      registerThirdPartyLicenses();
      registerThirdPartyLicenses();
      final entries = await LicenseRegistry.licenses.toList();
      final artwork = entries
          .where(
            (entry) => entry.packages.contains(
              'DongRanNote fixed brand glyph artwork',
            ),
          )
          .toList();
      expect(artwork, hasLength(1));
      final paragraphs = artwork.single.paragraphs
          .map((p) => p.text)
          .join('\n');
      expect(paragraphs, contains('Copyright 2014-2021 Adobe'));
      expect(paragraphs, contains('SIL OPEN FONT LICENSE Version 1.1'));
      expect(paragraphs, contains('OTHER DEALINGS IN THE FONT SOFTWARE.'));
      expect(
        brandWatermarkLicense.trim(),
        (await File('assets/fonts/OFL.txt').readAsString()).trim(),
      );
    },
  );

  test(
    'default brand is shared vector artwork without loading a text font',
    () async {
      final original = jsonEncode(note.toJson());
      final mark = BrandWatermark(12, 210);
      expect(mark.size.width, closeTo(68.496, .001));
      expect(mark.size.height, closeTo(17.376, .001));
      expect(mark.path.getBounds().right, lessThanOrEqualTo(mark.size.width));
      final result = await service.export(
        note,
        const ExportOptions(watermark: true),
      );
      final content = latin1.decode(result.bytes);
      expect(RegExp(r'/Type\s*/Font').hasMatch(content), isFalse);
      expect(content, contains('/Transparency'));
      expect(content, isNot(contains('/Subtype /Image')));
      expect(RegExp(r'/Subtype\s*/Image').hasMatch(content), isFalse);
      expect(result.warnings, isEmpty);
      expect(content, contains('/ca 0.35'));
      // Read actual page operators, including compressed content streams.
      final operators = <String>[];
      for (final match in RegExp(
        r'stream\r?\n([\s\S]*?)\r?\nendstream',
      ).allMatches(content)) {
        final bytes = latin1.encode(match[1]!);
        try {
          operators.add(latin1.decode(zlib.decode(bytes)));
        } on FormatException {
          operators.add(match[1]!);
        }
      }
      expect(operators.join('\n'), contains(' c '));
      await File('$evidence/default.pdf').writeAsBytes(result.bytes);
      await media.initializePdf();
      final document = await PdfDocument.openData(result.bytes);
      try {
        for (final scale in [2, 8]) {
          final width = 300 * scale, height = 200 * scale;
          final rendered = (await document.pages.single.render(
            width: width,
            height: height,
            fullWidth: width.toDouble(),
            fullHeight: height.toDouble(),
          ))!;
          final pdfImage = img.Image.fromBytes(
            width: width,
            height: height,
            bytes: rendered.pixels.buffer,
            bytesOffset: rendered.pixels.offsetInBytes,
            numChannels: 4,
            order: img.ChannelOrder.bgra,
          );
          final canvasImage = img.decodePng(
            (await service.export(
              note,
              ExportOptions(
                format: ExportFormat.png,
                scale: scale.toDouble(),
                watermark: true,
              ),
            )).bytes,
          )!;
          // The paper-and-pen artwork has a transparent surround, not a tile.
          for (final image in [pdfImage, canvasImage]) {
            final surround = image.getPixel(214 * scale, 168 * scale);
            expect(surround.r, closeTo(255, 3));
            expect(surround.g, closeTo(254, 3));
            expect(surround.b, closeTo(250, 3));
            final paper = image.getPixel(
              (218.904 * scale).floor(),
              (172.304 * scale).floor(),
            );
            expect(paper.r, closeTo(255, 3));
            expect(paper.g, closeTo(251, 3));
            expect(paper.b, closeTo(246, 3));
          }
          var iconDifference = 0.0;
          for (var y = 167 * scale; y < 178 * scale; y++) {
            for (var x = 214 * scale; x < 225 * scale; x++) {
              final a = pdfImage.getPixel(x, y), b = canvasImage.getPixel(x, y);
              iconDifference +=
                  (a.r - b.r).abs() + (a.g - b.g).abs() + (a.b - b.b).abs();
            }
          }
          expect(iconDifference / (11 * 11 * scale * scale * 3), lessThan(2));
          if (scale == 8) {
            final orangePen = pdfImage.getPixel(1768, 1377);
            expect(orangePen.r, closeTo(247, 3));
            expect(orangePen.g, closeTo(221, 3));
            expect(orangePen.b, closeTo(194, 3));
          }
          final crop = img.copyCrop(
            pdfImage,
            x: 200 * scale,
            y: 150 * scale,
            width: 100 * scale,
            height: 50 * scale,
          );
          await File('$evidence/pdf-${scale}x.jpg')
              .writeAsBytes(img.encodeJpg(pdfImage, quality: 95));
          await File('$evidence/pdf-${scale}x-detail.jpg')
              .writeAsBytes(img.encodeJpg(crop, quality: 97));
          await File('$evidence/canvas-${scale}x.jpg')
              .writeAsBytes(img.encodeJpg(canvasImage, quality: 95));
          var difference = 0.0, changed = 0;
          for (var y = 150 * scale; y < height; y++) {
            for (var x = 200 * scale; x < width; x++) {
              final a = canvasImage.getPixel(x, y), b = pdfImage.getPixel(x, y);
              difference +=
                  (a.r - b.r).abs() + (a.g - b.g).abs() + (a.b - b.b).abs();
              if (b.r < 250) changed++;
            }
          }
          expect(changed, greaterThan(100 * scale));
          expect(difference / (100 * 50 * scale * scale * 3), lessThan(2));
          rendered.dispose();
        }
      } finally {
        await document.dispose();
      }
      expect(jsonEncode(note.toJson()), original);
    },
  );

  test(
    'software icon Form preserves existing image XObject resources',
    () async {
      final image = img.Image(width: 8, height: 8);
      img.fill(image, color: img.ColorRgb8(210, 45, 65));
      final object = await media.importImage(
        Uint8List.fromList(img.encodePng(image)),
        'resource.png',
      );
      final fixture = Notebook(
        id: 'mixed',
        title: 'Image and icon',
        pages: [
          NotePage(
            id: 'mixed-page',
            width: 300,
            height: 200,
            objects: [
              object.copyWith(
                position: const ui.Offset(10, 10),
                width: 40,
                height: 40,
              ),
            ],
          ),
        ],
      );
      final result = await service.export(
        fixture,
        const ExportOptions(watermark: true),
      );
      await File('$evidence/image-and-icon.pdf').writeAsBytes(result.bytes);
      final content = latin1.decode(result.bytes);
      expect(RegExp(r'/Subtype\s*/Image').hasMatch(content), isTrue);
      expect(RegExp(r'/XObject\s*<<[^>]*?/I\d+').hasMatch(content), isTrue);
      expect(RegExp(r'/XObject\s*<<[^>]*?/X\d+').hasMatch(content), isTrue);
      await media.initializePdf();
      final document = await PdfDocument.openData(result.bytes);
      try {
        final rendered = (await document.pages.single.render(
          width: 1200,
          height: 800,
          fullWidth: 1200,
          fullHeight: 800,
        ))!;
        final output = img.Image.fromBytes(
          width: 1200,
          height: 800,
          bytes: rendered.pixels.buffer,
          bytesOffset: rendered.pixels.offsetInBytes,
          numChannels: 4,
          order: img.ChannelOrder.bgra,
        );
        final originalImage = output.getPixel(80, 80);
        expect(originalImage.r, closeTo(210, 2));
        expect(originalImage.g, closeTo(45, 2));
        expect(originalImage.b, closeTo(65, 2));
        final iconSurround = output.getPixel(214 * 4, 168 * 4);
        expect(iconSurround.r, closeTo(255, 3));
        expect(iconSurround.g, closeTo(254, 3));
        expect(iconSurround.b, closeTo(250, 3));
        final iconPaper = output.getPixel(
          (218.904 * 4).floor(),
          (172.304 * 4).floor(),
        );
        expect(iconPaper.r, closeTo(255, 3));
        expect(iconPaper.g, closeTo(251, 3));
        expect(iconPaper.b, closeTo(246, 3));
        await File('$evidence/image-and-icon-pdf-4x.jpg')
            .writeAsBytes(img.encodeJpg(output, quality: 95));
        rendered.dispose();
      } finally {
        await document.dispose();
      }
    },
  );

  test(
    'ASCII stays vector; custom Chinese keeps local raster and warning',
    () async {
      await (FontLoader('sans-serif')
            ..addFont(loadFontFixture('assets/fonts/NotoSansSC-Regular.ttf')))
          .load();
      for (final text in ['Custom ASCII', '自定义中文']) {
        final result = await service.export(
          note,
          ExportOptions(watermark: true, watermarkText: text),
        );
        final hasImages = RegExp(r'/Subtype\s*/Image')
            .hasMatch(latin1.decode(result.bytes));
        expect(hasImages, text == '自定义中文');
        expect(result.warnings.isNotEmpty, text == '自定义中文');
        await File(
          '$evidence/custom-${text == 'Custom ASCII' ? 'ascii' : 'cjk'}.pdf',
        ).writeAsBytes(result.bytes);
        await media.initializePdf();
        final document = await PdfDocument.openData(result.bytes);
        try {
          final rendered = (await document.pages.single.render(
            width: 1200,
            height: 800,
            fullWidth: 1200,
            fullHeight: 800,
          ))!;
          final pdfImage = img.Image.fromBytes(
            width: 1200,
            height: 800,
            bytes: rendered.pixels.buffer,
            bytesOffset: rendered.pixels.offsetInBytes,
            numChannels: 4,
            order: img.ChannelOrder.bgra,
          );
          final canvasImage = img.decodePng(
            (await service.export(
              note,
              ExportOptions(
                format: ExportFormat.png,
                scale: 4,
                watermark: true,
                watermarkText: text,
              ),
            )).bytes,
          )!;
          var difference = 0.0;
          for (var y = 600; y < 800; y++) {
            for (var x = 600; x < 1200; x++) {
              difference +=
                  (pdfImage.getPixel(x, y).r - canvasImage.getPixel(x, y).r)
                      .abs();
            }
          }
          expect(difference / (200 * 600), lessThan(3));
          final name = text == 'Custom ASCII' ? 'ascii' : 'cjk';
          await File('$evidence/custom-$name-pdf-4x.jpg')
              .writeAsBytes(img.encodeJpg(pdfImage, quality: 95));
          await File('$evidence/custom-$name-canvas-4x.jpg')
              .writeAsBytes(img.encodeJpg(canvasImage, quality: 95));
          rendered.dispose();
        } finally {
          await document.dispose();
        }
      }
    },
  );

  test('watermark options retain size, margin, opacity and target image resolution', () async {
    final original = jsonEncode(note.toJson());
    for (final format in [ExportFormat.png, ExportFormat.jpg]) {
      final result = await service.export(
        note,
        ExportOptions(
          format: format,
          watermark: true,
          watermarkSize: 24,
          watermarkMargin: 9,
          watermarkOpacity: .5,
          scale: 2,
        ),
      );
      final image = img.decodeImage(result.bytes)!;
      expect(image.width, 600);
      expect(image.height, 400);
      expect(image.getPixel(598, 398).r, greaterThan(248));
      var minimum = 255.0;
      for (var y = 320; y < 382; y++) {
        for (var x = 380; x < 582; x++) {
          final value = image.getPixel(x, y).r.toDouble();
          if (value < minimum) minimum = value;
        }
      }
      if (format == ExportFormat.png) {
        final iconSurround = image.getPixel(310, 330);
        expect(iconSurround.r, closeTo(255, 2));
        expect(iconSurround.g, closeTo(254, 2));
        expect(iconSurround.b, closeTo(250, 2));
        // Interior samples avoid the paper edge and the thin blue ruling.
        final iconPaper = image.getPixel(329, 343);
        expect(iconPaper.r, closeTo(255, 2));
        expect(iconPaper.g, closeTo((254 + 248) / 2, 2));
        expect(iconPaper.b, closeTo((250 + 239) / 2, 2));
        final orangePen = image.getPixel(339, 339);
        expect(orangePen.r, closeTo((255 + 232) / 2, 2));
        expect(orangePen.g, closeTo((254 + 161) / 2, 2));
        expect(orangePen.b, closeTo((250 + 90) / 2, 2));
        expect(minimum, closeTo((255 + 83) / 2, 2));
      } else {
        // JPEG's ringing can overshoot the darkest edge; compare the full
        // region with the lossless output rather than its single darkest pixel.
        final reference = img.decodePng(
          (await service.export(
            note,
            const ExportOptions(
              format: ExportFormat.png,
              watermark: true,
              watermarkSize: 24,
              watermarkMargin: 9,
              watermarkOpacity: .5,
              scale: 2,
            ),
          )).bytes,
        )!;
        var difference = 0.0;
        for (var y = 320; y < 382; y++) {
          for (var x = 300; x < 582; x++) {
            difference += (image.getPixel(x, y).r - reference.getPixel(x, y).r)
                .abs();
          }
        }
        expect(difference / (62 * 282), lessThan(2));
      }
    }
    expect(jsonEncode(note.toJson()), original);
  });
}
