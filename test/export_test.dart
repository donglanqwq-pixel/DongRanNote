import 'package:flutter/services.dart';

import 'support/font_fixtures.dart';

import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:pdfrx/pdfrx.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/data/export_service.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';

// Export fixtures carry a small real mark so size/composition tests continue
// exercising rendering after blank paper is intentionally excluded from export.
NotePage _markedPage(String id, double width, double height) => NotePage(
  id: id,
  width: width,
  height: height,
  objects: [
    createInkStroke(const [
      InkPoint(1, 1),
      InkPoint(3, 1),
    ], const BrushPreset(width: .5)),
  ],
);

class _AssetReads extends MemoryKeyValueStore {
  final reads = <String>[];

  @override
  Future<Uint8List?> read(String key) {
    if (key.startsWith('asset/')) reads.add(key.substring(6));
    return super.read(key);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    // Deterministic host-only stand-in for the system sans family.
    await (FontLoader(
      'sans-serif',
    )..addFont(loadFontFixture('assets/fonts/NotoSansSC-Regular.ttf'))).load();
  });
  late LibraryRepository repository;
  late MediaService media;
  late ExportService service;
  setUp(() async {
    repository = await LibraryRepository.open(store: MemoryKeyValueStore());
    media = MediaService(repository);
    service = ExportService(media);
    // The native PDF engine cache is a rebuildable test-local directory.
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
  tearDown(() {
    media.dispose();
  });

  test(
    'page range supports selected order, deduplication and Chinese separators',
    () {
      expect(parsePageRange('3,1-2, 2, 5–6', 6), [2, 0, 1, 4, 5]);
      expect(parsePageRange('1，3', 3), [0, 2]);
      expect(parsePageRange('', 3), [0, 1, 2]);
      for (final invalid in ['0', '3-1', '1-9', '1,,2', '1.5', '-2']) {
        expect(() => parsePageRange(invalid, 5), throwsFormatException);
      }
    },
  );

  test(
    'export reads consecutive PDF pages once and switches source by asset',
    () async {
      final store = _AssetReads();
      final repo = await LibraryRepository.open(store: store);
      final local = MediaService(repo);
      addTearDown(local.dispose);
      final exporter = ExportService(local);
      Future<List<NotePage>> source(String id, int count) async {
        final result = await exporter.export(
          Notebook(
            id: id,
            title: id,
            pages: [
              for (var i = 0; i < count; i++)
                _markedPage('$id$i', 80 + i * 5.0, 60),
            ],
          ),
          const ExportOptions(),
        );
        return local.importPdf(result.bytes, '$id.pdf');
      }

      final a = await source('a', 3), b = await source('b', 1);
      store.reads.clear();
      final note = Notebook(
        id: 'mixed',
        title: '',
        pages: [a[0], a[1], b[0], a[2]],
      );
      final result = await exporter.export(note, const ExportOptions());
      expect(result.pageCount, 4);
      expect(store.reads, [
        a.first.background.assetId,
        b.first.background.assetId,
        a.first.background.assetId,
      ]);
    },
  );

  test(
    'PDF embeds original image dimensions for objects and image backgrounds',
    () async {
      final original = img.Image(width: 4800, height: 80);
      img.fill(original, color: img.ColorRgb8(80, 120, 160));
      final object = await media.importImage(
        Uint8List.fromList(img.encodePng(original)),
        'source.png',
      );
      final note = Notebook(
        id: 'original',
        title: 'Original',
        pages: [
          NotePage(
            id: 'object',
            width: 300,
            height: 200,
            objects: [
              object.copyWith(
                width: 60,
                height: 20,
                crop: const ui.Rect.fromLTWH(.25, 0, .5, 1),
              ),
            ],
          ),
          NotePage(
            id: 'background',
            width: 300,
            height: 200,
            background: PageBackground(
              kind: BackgroundKind.image,
              assetId: object.assetId,
            ),
          ),
        ],
      );
      for (final scale in [.25, 2.0]) {
        final result = await service.export(note, ExportOptions(scale: scale));
        final text = latin1.decode(result.bytes);
        expect(RegExp(r'/Width\s+4800\b').hasMatch(text), isTrue);
        expect(RegExp(r'/Height\s+80\b').hasMatch(text), isTrue);
        expect(result.pageCount, 2);
        // One RGB image and its alpha mask, reused at both display sizes.
        expect(RegExp(r'/Width\s+4800\b').allMatches(text).length, 2);
        await Directory('artifacts/reports/verification/library-reference/export')
            .create(recursive: true);
        await File(
          'artifacts/reports/verification/library-reference/export/original-$scale.pdf',
        ).writeAsBytes(result.bytes);
      }
    },
  );

  test(
    'PNG has requested dimensions, transparent background and exact crop',
    () async {
      final image = img.Image(width: 20, height: 10, numChannels: 4);
      for (var y = 0; y < 10; y++) {
        for (var x = 0; x < 20; x++) {
          image.setPixelRgba(x, y, x < 10 ? 255 : 0, 0, x >= 10 ? 255 : 0, 255);
        }
      }
      final object = await media.importImage(
        Uint8List.fromList(img.encodePng(image)),
        'original.png',
      );
      final page = NotePage(
        id: 'page',
        width: 80,
        height: 60,
        objects: [
          object.copyWith(
            position: const ui.Offset(20, 10),
            width: 30,
            height: 30,
            crop: const ui.Rect.fromLTWH(.5, 0, .5, 1),
          ),
        ],
      );
      final note = Notebook(id: 'note', title: 'Crop', pages: [page]);
      final result = await service.export(
        note,
        const ExportOptions(
          format: ExportFormat.png,
          scale: 2,
          includeBackground: false,
        ),
      );
      final decoded = img.decodePng(result.bytes)!;
      expect(decoded.width, 160);
      expect(decoded.height, 120);
      expect(decoded.getPixel(2, 2).a, 0);
      expect(decoded.getPixel(65, 40).b, greaterThan(245));
      expect(decoded.getPixel(65, 40).r, lessThan(10));
      expect(page.objects.first.crop, const ui.Rect.fromLTWH(.5, 0, .5, 1));
    },
  );

  test(
    'more than 24 unique images survive cache eviction and batch compositing',
    () async {
      final objects = <NoteObject>[];
      for (var i = 0; i < 40; i++) {
        final image = img.Image(width: 8, height: 8);
        img.fill(
          image,
          color: img.ColorRgb8(20 + i * 4, 40 + i * 3, 160 - i * 2),
        );
        final object = await media.importImage(
          Uint8List.fromList(img.encodePng(image)),
          'image_$i.png',
        );
        objects.add(
          object.copyWith(
            position: ui.Offset((i % 8) * 30.0, (i ~/ 8) * 20.0),
            width: 25,
            height: 16,
          ),
        );
      }
      final note = Notebook(
        id: 'many',
        title: '40 unique images',
        pages: [
          NotePage(id: 'page', width: 240, height: 100, objects: objects),
        ],
      );
      final result = await service.export(
        note,
        const ExportOptions(format: ExportFormat.png, scale: 1),
      );
      final decoded = img.decodePng(result.bytes)!;
      for (var i = 0; i < 40; i++) {
        final pixel = decoded.getPixel((i % 8) * 30 + 12, (i ~/ 8) * 20 + 8);
        expect(pixel.r, closeTo(20 + i * 4, 1));
        expect(pixel.g, closeTo(40 + i * 3, 1));
        expect(pixel.b, closeTo(160 - i * 2, 1));
      }
    },
  );

  test('JPG composites white when background is disabled', () async {
    final note = Notebook(
      id: 'note',
      title: 'JPG',
      pages: [_markedPage('page', 40, 30)],
    );
    final result = await service.export(
      note,
      const ExportOptions(
        format: ExportFormat.jpg,
        scale: 1,
        includeBackground: false,
        quality: 96,
      ),
    );
    final decoded = img.decodeJpg(result.bytes)!;
    expect(result.mimeType, 'image/jpeg');
    expect(decoded.getPixel(10, 10).r, greaterThan(245));
    expect(decoded.getPixel(10, 10).g, greaterThan(245));
    expect(decoded.getPixel(10, 10).b, greaterThan(245));
  });

  test(
    'multi-page image export ZIP keeps explicit page order and names',
    () async {
      final note = Notebook(
        id: 'note',
        title: 'Sequence',
        pages: [
          _markedPage('a', 40, 30),
          NotePage(id: 'b', width: 50, height: 60),
          _markedPage('c', 70, 80),
        ],
      );
      final result = await service.export(
        note,
        const ExportOptions(
          format: ExportFormat.png,
          pageIndices: [2, 1, 0],
          scale: 1,
        ),
      );
      final zip = ZipDecoder().decodeBytes(result.bytes, verify: true);
      expect(result.extension, 'zip');
      expect(zip.map((e) => e.name).toList(), [
        'page_0003.png',
        'page_0001.png',
      ]);
      expect(img.decodePng(zip.first.content)!.width, 70);
      expect(img.decodePng(zip.last.content)!.width, 40);
    },
  );

  test(
    'watermark changes only lower right and never modifies notebook JSON',
    () async {
      final note = Notebook(
        id: 'note',
        title: 'Watermark',
        pages: [_markedPage('page', 200, 140)],
      );
      final original = jsonEncode(note.toJson());
      final without = await service.export(
        note,
        const ExportOptions(format: ExportFormat.png, scale: 1),
      );
      final withMark = await service.export(
        note,
        const ExportOptions(
          format: ExportFormat.png,
          scale: 1,
          watermark: true,
          watermarkText: '品牌',
          watermarkSize: 12,
          watermarkMargin: 8,
          watermarkOpacity: 1,
        ),
      );
      final a = img.decodePng(without.bytes)!,
          b = img.decodePng(withMark.bytes)!;
      var differences = 0;
      for (var y = 0; y < 140; y++) {
        for (var x = 0; x < 200; x++) {
          final p = a.getPixel(x, y), q = b.getPixel(x, y);
          if (p.r != q.r || p.g != q.g || p.b != q.b) {
            differences++;
            expect(x, greaterThan(100));
            expect(y, greaterThan(100));
          }
        }
      }
      expect(differences, greaterThan(20));
      expect(jsonEncode(note.toJson()), original);
    },
  );

  test(
    'native PDF keeps Latin text vector and only rasterizes Chinese text',
    () async {
      final note = Notebook(
        id: 'note',
        title: 'PDF',
        pages: [
          NotePage(
            id: 'a',
            width: 300,
            height: 200,
            objects: [
              NoteObject(
                id: 'text',
                type: ObjectType.text,
                text: '可编辑中文',
                position: const ui.Offset(20, 20),
                width: 250,
                height: 80,
                fontSize: 18,
              ),
              NoteObject(
                id: 'latin',
                type: ObjectType.text,
                text: 'Hello',
                position: const ui.Offset(20, 90),
                width: 250,
                height: 25,
                fontSize: 18,
              ),
              NoteObject(
                id: 'shape',
                type: ObjectType.shape,
                shape: ShapeKind.rectangle,
                position: const ui.Offset(30, 120),
                width: 70,
                height: 35,
                color: 0xffff0000,
                fillColor: 0xffff0000,
              ),
              NoteObject(
                id: 'ink',
                type: ObjectType.ink,
                position: const ui.Offset(160, 130),
                width: 60,
                height: 10,
                points: [const InkPoint(0, 0), const InkPoint(60, 10)],
              ),
            ],
          ),
          _markedPage('b', 150, 260),
        ],
      );
      final result = await service.export(
        note,
        const ExportOptions(format: ExportFormat.pdf, scale: 1),
      );
      await media.initializePdf();
      final pdf = await PdfDocument.openData(result.bytes);
      try {
        expect(pdf.pages.length, 2);
        expect(pdf.pages[0].width, 300);
        expect(pdf.pages[1].height, 260);
        final text = await pdf.pages.first.loadText();
        expect(text!.fullText, contains('Hello'));
        expect(result.warnings.any((w) => w.contains('字体')), isTrue);
        final contents = latin1.decode(result.bytes);
        expect(contents, isNot(contains('/FontFile2')));
        expect(contents, contains('/Helvetica'));
        expect(RegExp(r'/Subtype\s*/Image').hasMatch(contents), isTrue);
        expect(RegExp(r'/Width\s+500\b').hasMatch(contents), isTrue);
        expect(RegExp(r'/Height\s+160\b').hasMatch(contents), isTrue);
        final image = await pdf.pages.first.render(width: 300, height: 200);
        expect(image, isNotNull);
        // PDFium gives BGRA pixels. A red rectangle at document (30,120) must
        // remain in the lower half, proving the page y-axis transform.
        final offset = (135 * 300 + 50) * 4;
        expect(image!.pixels[offset + 2], greaterThan(240));
        expect(image.pixels[offset], lessThan(20));
        image.dispose();
      } finally {
        await pdf.dispose();
      }
    },
  );

  test('PNG and vector PDF share rotated image crop coordinates', () async {
    final image = img.Image(width: 20, height: 20);
    img.fill(image, color: img.ColorRgb8(20, 180, 60));
    final object = await media.importImage(
      Uint8List.fromList(img.encodePng(image)),
      'green.png',
    );
    final note = Notebook(
      id: 'note',
      title: 'geometry',
      pages: [
        NotePage(
          id: 'page',
          width: 120,
          height: 100,
          objects: [
            object.copyWith(
              position: const ui.Offset(35, 25),
              width: 40,
              height: 30,
              rotation: .4,
              crop: const ui.Rect.fromLTWH(.2, .1, .5, .7),
            ),
          ],
        ),
      ],
    );
    final png = img.decodePng(
      (await service.export(
        note,
        const ExportOptions(format: ExportFormat.png, scale: 1),
      )).bytes,
    )!;
    final result = await service.export(
      note,
      const ExportOptions(format: ExportFormat.pdf, scale: 1),
    );
    await media.initializePdf();
    final document = await PdfDocument.openData(result.bytes);
    try {
      final raster = (await document.pages.first.render(
        width: 120,
        height: 100,
      ))!;
      var error = 0.0, samples = 0;
      for (var y = 30; y < 50; y += 2) {
        for (var x = 43; x < 65; x += 2) {
          final p = png.getPixel(x, y), offset = (y * 120 + x) * 4;
          error +=
              (p.r - raster.pixels[offset + 2]).abs() +
              (p.g - raster.pixels[offset + 1]).abs() +
              (p.b - raster.pixels[offset]).abs();
          samples += 3;
        }
      }
      expect(error / samples, lessThan(5));
      raster.dispose();
    } finally {
      await document.dispose();
    }
  });

  test('pressure and rotated side nibs match PNG and PDF raster geometry', () async {
    final samples = List.generate(
      40,
      (i) => InkPoint(
        i * 3.0,
        (i % 10) * 1.4,
        time: i * 8.0,
        pressure: .2 + i / 60,
        tilt: 1.1,
        orientation: .3 + i / 35,
      ),
    );
    final brush =
        createInkStroke(
          samples,
          const BrushPreset(
            kind: BrushKind.brush,
            width: 16,
            color: 0xff234a69,
          ),
        ).copyWith(
          position: const ui.Offset(30, 45),
          rotation: .35,
          scaleX: 1.2,
          scaleY: .9,
        );
    final pencil =
        createInkStroke(
          samples,
          const BrushPreset(
            kind: BrushKind.pencil,
            width: 9,
            color: 0xff7a234b,
          ),
        ).copyWith(
          position: const ui.Offset(40, 130),
          rotation: -.2,
          scaleX: .9,
          scaleY: 1.1,
        );
    final note = Notebook(
      id: 'side',
      title: 'Side nibs',
      pages: [
        NotePage(id: 'page', width: 230, height: 210, objects: [brush, pencil]),
      ],
    );
    final png = img.decodePng(
      (await service.export(
        note,
        const ExportOptions(format: ExportFormat.png, scale: 2),
      )).bytes,
    )!;
    final result = await service.export(
      note,
      const ExportOptions(format: ExportFormat.pdf, scale: 2),
    );
    await media.initializePdf();
    final document = await PdfDocument.openData(result.bytes);
    try {
      final raster = (await document.pages.first.render(
        width: 460,
        height: 420,
        fullWidth: 460,
        fullHeight: 420,
      ))!;
      var difference = 0.0, union = 0, intersection = 0;
      for (var y = 0; y < 420; y++) {
        for (var x = 0; x < 460; x++) {
          final p = png.getPixel(x, y), offset = (y * 460 + x) * 4;
          final r = raster.pixels[offset + 2],
              g = raster.pixels[offset + 1],
              b = raster.pixels[offset];
          difference += (p.r - r).abs() + (p.g - g).abs() + (p.b - b).abs();
          final aInk = p.r < 210 || p.g < 210 || p.b < 210;
          final bInk = r < 210 || g < 210 || b < 210;
          if (aInk || bInk) union++;
          if (aInk && bInk) intersection++;
        }
      }
      await File('artifacts/reports/legacy-build-root/side_reference.png').writeAsBytes(img.encodePng(png));
      final compared = img.Image.fromBytes(
        width: 460,
        height: 420,
        bytes: raster.pixels.buffer,
        bytesOffset: raster.pixels.offsetInBytes,
        numChannels: 4,
        order: img.ChannelOrder.bgra,
      );
      await File('artifacts/reports/legacy-build-root/side_pdf.png').writeAsBytes(img.encodePng(compared));
      print(
        'side nib average difference=${difference / (460 * 420 * 3)}, IoU=${intersection / union}',
      );
      expect(difference / (460 * 420 * 3), lessThan(2));
      expect(intersection / union, greaterThan(.96));
      raster.dispose();
    } finally {
      await document.dispose();
    }
  });

  test(
    'v2 pencil screen y azimuth and rotated nibs agree in PNG and PDF',
    () async {
      final objects = [
        for (var i = 0; i < 4; i++)
          createInkStroke(
            [
              InkPoint(
                0,
                0,
                pressure: .9,
                tilt: 1.4,
                orientation: i.isEven ? 0 : 1.5707963267948966,
              ),
            ],
            const BrushPreset(
              kind: BrushKind.pencil,
              color: 0xff000000,
              width: 20,
              inkVersion: 2,
            ),
          ).copyWith(
            position: ui.Offset(40 + i * 70, 70),
            rotation: i < 2 ? 0 : 1.5707963267948966,
          ),
      ];
      final note = Notebook(
        id: 'axis',
        title: 'axis',
        pages: [NotePage(id: 'p', width: 300, height: 140, objects: objects)],
      );
      final png = img.decodePng(
        (await service.export(
          note,
          const ExportOptions(format: ExportFormat.png, scale: 1),
        )).bytes,
      )!;
      final pdf = await service.export(
        note,
        const ExportOptions(format: ExportFormat.pdf),
      );
      await media.initializePdf();
      final document = await PdfDocument.openData(pdf.bytes);
      try {
        final raster = (await document.pages.single.render(
          width: 300,
          height: 140,
          fullWidth: 300,
          fullHeight: 140,
        ))!;
        for (var i = 0; i < 4; i++) {
          final x = 40 + i * 70;
          final vertical = i == 0 || i == 3;
          expect(
            png.getPixel(x, 88).r,
            vertical ? lessThan(180) : greaterThan(240),
          );
          expect(
            png.getPixel(x + 18, 70).r,
            vertical ? greaterThan(240) : lessThan(180),
          );
          for (final p in [(x, 88), (x + 18, 70), (x, 70)]) {
            expect(
              (png.getPixel(p.$1, p.$2).r -
                      raster.pixels[(p.$2 * 300 + p.$1) * 4 + 2])
                  .abs(),
              lessThan(6),
            );
          }
        }
        raster.dispose();
      } finally {
        await document.dispose();
      }
    },
  );

  for (final opacity in [1.0, .6]) {
    test(
      'local tilt vector export opacity $opacity matches PNG and legacy',
      () async {
        final points = [
          for (var i = 0; i <= 40; i++)
            InkPoint(
              20 + i * 24,
              40,
              time: i * 10,
              pressure: .5,
              orientation: 1.57079632679,
              tilt: i < 10
                  ? 0
                  : i > 30
                  ? 1.57079632679
                  : (i - 10) * 1.57079632679 / 20,
            ),
        ];
        final fresh = createInkStroke(
          [...points, ...points.reversed],
          BrushPreset(
            kind: BrushKind.brush,
            color: 0xff000000,
            width: 10,
            opacity: opacity,
            speedEnabled: false,
          ),
        );
        final oldJson = fresh.toJson()..remove('tiltShading');
        final legacy = NoteObject.fromJson(oldJson).copyWith(
          id: 'legacy',
          position: fresh.position + const ui.Offset(0, 380),
        );
        final note = Notebook(
          id: 'tilt',
          title: 'Tilt density',
          pages: [
            NotePage(
              id: 'p',
              width: 1350,
              height: 660,
              objects: [fresh, legacy],
            ),
          ],
        );
        final png = img.decodePng(
          (await service.export(
            note,
            const ExportOptions(format: ExportFormat.png, scale: 1),
          )).bytes,
        )!;
        // At half pressure v8 upright wash deposits 86.25% density.
        expect(png.getPixel(40, 40).r, closeTo(255 * (1 - opacity * .8625), 2));
        expect(png.getPixel(940, 40).r, greaterThan(130));
        expect(png.getPixel(940, 420).r, closeTo(255 * (1 - opacity), 2));
        final result = await service.export(
          note,
          const ExportOptions(format: ExportFormat.pdf),
        );
        expect(
          RegExp(r'/Subtype\s*/Image').hasMatch(latin1.decode(result.bytes)),
          isFalse,
        );
        await media.initializePdf();
        final document = await PdfDocument.openData(result.bytes);
        try {
          final raster = (await document.pages.single.render(
            width: 1350,
            height: 660,
            fullWidth: 1350,
            fullHeight: 660,
          ))!;
          for (final x in [40, 260, 500, 740, 940]) {
            expect(
              (png.getPixel(x, 40).r - raster.pixels[(40 * 1350 + x) * 4 + 2])
                  .abs(),
              lessThan(5),
            );
          }
          await File('artifacts/reports/legacy-build-root/tilt-shading-reference.png')
              .writeAsBytes(img.encodePng(png));
          raster.dispose();
        } finally {
          await document.dispose();
        }
      },
    );
  }

  test(
    'unbundled font uses only a local text image and reports the fallback',
    () async {
      final note = Notebook(
        id: 'note',
        title: 'Typography',
        pages: [
          NotePage(
            id: 'page',
            width: 200,
            height: 100,
            objects: [
              NoteObject(
                id: 'text',
                type: ObjectType.text,
                text: 'SERIF',
                fontFamily: 'serif',
                color: 0x88775522,
                opacity: .65,
                width: 160,
                height: 60,
                position: const ui.Offset(20, 20),
                fontSize: 22,
              ),
            ],
          ),
        ],
      );
      final original = jsonEncode(note.toJson());
      final result = await service.export(
        note,
        const ExportOptions(format: ExportFormat.pdf, scale: 2),
      );
      expect(result.warnings.any((w) => w.contains('字体')), isTrue);
      expect(
        RegExp(r'/Subtype\s*/Image').hasMatch(latin1.decode(result.bytes)),
        isTrue,
      );
      expect(jsonEncode(note.toJson()), original);
      await media.initializePdf();
      final document = await PdfDocument.openData(result.bytes);
      try {
        expect(document.pages.single.width, 200);
        final png = img.decodePng(
          (await service.export(
            note,
            const ExportOptions(format: ExportFormat.png, scale: 2),
          )).bytes,
        )!;
        final raster = (await document.pages.single.render(
          width: 400,
          height: 200,
          fullWidth: 400,
          fullHeight: 200,
        ))!;
        var difference = 0.0;
        for (var y = 0; y < 200; y++) {
          for (var x = 0; x < 400; x++) {
            final p = png.getPixel(x, y), offset = (y * 400 + x) * 4;
            difference +=
                (p.r - raster.pixels[offset + 2]).abs() +
                (p.g - raster.pixels[offset + 1]).abs() +
                (p.b - raster.pixels[offset]).abs();
          }
        }
        expect(difference / (400 * 200 * 3), lessThan(2));
        raster.dispose();
      } finally {
        await document.dispose();
      }
    },
  );

  test(
    'archived link fields do not change vector or raster PDF text rendering',
    () async {
      await media.initializePdf();
      for (final text in ['Reference', '公式引用']) {
        final object = NoteObject(
          id: 'link',
          type: ObjectType.text,
          text: text,
          position: const ui.Offset(20, 20),
          width: 160,
          height: 60,
          fontSize: 22,
        );
        Future<Uint8List> pixels(bool linked) async {
          final note = Notebook(
            id: 'note',
            title: 'Links',
            pages: [
              NotePage(
                id: 'page',
                width: 200,
                height: 100,
                objects: [
                  linked
                      ? object.copyWith(
                          link: NoteLink(noteId: 'target', pageId: 'p'),
                        )
                      : object,
                ],
              ),
            ],
          );
          final before = jsonEncode(note.toJson());
          final result = await service.export(note, const ExportOptions());
          expect(jsonEncode(note.toJson()), before);
          final document = await PdfDocument.openData(result.bytes);
          try {
            final raster = (await document.pages.single.render(
              width: 400,
              height: 200,
              fullWidth: 400,
              fullHeight: 200,
            ))!;
            final bytes = Uint8List.fromList(raster.pixels);
            raster.dispose();
            return bytes;
          } finally {
            await document.dispose();
          }
        }

        final plain = await pixels(false), linked = await pixels(true);
        var changedPixels = 0;
        for (var i = 0; i < plain.length; i += 4) {
          if (plain[i] != linked[i] ||
              plain[i + 1] != linked[i + 1] ||
              plain[i + 2] != linked[i + 2]) {
            changedPixels++;
          }
        }
        expect(changedPixels, 0, reason: text);
      }
    },
  );

  test(
    'blank paper is excluded in every export format before rendering',
    () async {
      final note = Notebook(
        id: 'blank',
        title: 'Blank',
        pages: [
          NotePage(id: 'manual'),
          NotePage(
            id: 'ruled',
            background: const PageBackground(kind: BackgroundKind.ruled),
          ),
          NotePage(id: 'auto', automaticBlank: true),
        ],
      );
      for (final format in ExportFormat.values) {
        await expectLater(
          service.export(note, ExportOptions(format: format)),
          throwsA(
            isA<FormatException>().having(
              (e) => e.message,
              'message',
              contains('空白'),
            ),
          ),
        );
      }
      expect(note.pages, hasLength(3));
    },
  );

  test(
    'invalid output ranges and excessive image dimensions fail before render',
    () async {
      final note = Notebook(
        id: 'note',
        title: 'Limits',
        pages: [_markedPage('page', 20000, 20000)],
      );
      await expectLater(
        service.export(note, const ExportOptions(format: ExportFormat.png)),
        throwsFormatException,
      );
      await expectLater(
        service.export(note, const ExportOptions(pageIndices: [2])),
        throwsFormatException,
      );
      await expectLater(
        service.export(note, const ExportOptions(scale: double.nan)),
        throwsFormatException,
      );
    },
  );
}
