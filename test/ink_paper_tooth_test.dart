import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:pdfrx/pdfrx.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/geometry.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/data/export_service.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';

const output = 'build/material-review/v3';
List<InkPoint> line(double y, double tilt, {double pressure = .65}) => [
  for (var i = 0; i <= 80; i++)
    InkPoint(30 + i * 6, y, time: i * 8, pressure: pressure, tilt: tilt),
];
Future<Uint8List> render(
  BrushPreset brush,
  List<InkPoint> points, {
  bool live = false,
}) async {
  final recorder = PictureRecorder();
  final canvas = Canvas(recorder);
  if (live) {
    final outline = InkOutlineBuilder(brush);
    for (final p in points) {
      outline.add(p);
    }
    paintInkOutline(canvas, outline, brush);
  } else {
    final object = createInkStroke(points, brush);
    canvas.translate(object.position.dx, object.position.dy);
    paintInk(canvas, object);
  }
  final picture = recorder.endRecording();
  final image = await picture.toImage(550, 150);
  final result = Uint8List.fromList(
    (await image.toByteData(format: ImageByteFormat.rawRgba))!.buffer
        .asUint8List(),
  );
  image.dispose();
  picture.dispose();
  return result;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('new writing upgrades saved presets while history preserves v1/v2/v3', () {
    for (final version in [1, 2, 3]) {
      final saved = BrushPreset.fromJson(
        BrushPreset(
          kind: BrushKind.pencil,
          width: 7,
          opacity: .62,
          inkVersion: version,
        ).toJson(),
      );
      final old = createInkStroke(line(60, 1.4), saved);
      final editor = EditorController(Notebook.blank(width: 550, height: 150));
      final fresh = editor.addInk(line(60, 1.4), saved);
      expect(fresh.inkVersion, currentInkVersion);
      expect(fresh.strokeWidth, saved.width);
      expect(fresh.opacity, saved.opacity);
      expect(createInkStroke(old.points, old.brushPreset).inkVersion, version);
      expect(NoteObject.fromJson(old.toJson()).inkVersion, version);
      final erased = eraseInkObjects([old], [const Offset(220, 60)], radius: 3);
      expect(erased.changed, isTrue);
      expect(erased.objects.every((o) => o.inkVersion == version), isTrue);
      editor.dispose();
    }
  });
  test('paper tooth exposes more paper and less graphite in side strokes', () async {
    const brush = BrushPreset(
      kind: BrushKind.pencil,
      width: 16,
      inkVersion: 3,
      color: 0xff000000,
    );
    final upright = await render(brush, line(75, 0));
    final side = await render(brush, line(75, 1.5));
    double mean(Uint8List bytes) {
      var sum = 0;
      for (var y = 69; y < 81; y++) {
        for (var x = 50; x < 490; x++) {
          sum += bytes[(y * 550 + x) * 4 + 3];
        }
      }
      return sum / (12 * 440);
    }

    int paper(Uint8List bytes) {
      var count = 0;
      for (var y = 69; y < 81; y++) {
        for (var x = 50; x < 490; x++) {
          if (bytes[(y * 550 + x) * 4 + 3] < 24) count++;
        }
      }
      return count;
    }

    expect(mean(side), lessThan(mean(upright) * .65));
    expect(paper(side), greaterThan(paper(upright) * 1.3));
    expect(paper(upright), greaterThan(100));
    expect(await render(brush, line(75, 1.5), live: true), side);
    print(
      'v3 graphite alpha upright=${mean(upright)}, side=${mean(side)}; paper pixels upright=${paper(upright)}, side=${paper(side)}',
    );
  });
  test(
    'brush side envelope expands and highlighter remains uniform on retrace',
    () async {
      const point = InkPoint(100, 75, tilt: math.pi / 2);
      for (final kind in [BrushKind.brush, BrushKind.highlighter]) {
        final v3 = BrushPreset(kind: kind, width: 12, color: 0xff000000, inkVersion: 3);
        final v2 = v3.copyWith(inkVersion: 2);
        final oldWidth = inkPointWidth(point, null, v2);
        expect(inkPointWidth(point, null, v3), greaterThan(oldWidth * 1.45));
        final object = createInkStroke([point], v3);
        expect(
          hitTestObject(object, const Offset(100, 85), tolerance: 0),
          isTrue,
        );
        if (kind == BrushKind.highlighter) {
          final once = line(75, 1.5);
          final twice = [
            ...once,
            ...once.reversed.map((p) => p.copyWith(time: 1400 - p.time)),
          ];
          final a = await render(v3, once), b = await render(v3, twice);
          final alpha = a[(75 * 550 + 220) * 4 + 3];
          expect(alpha, inInclusiveRange(96, 98));
          expect(b[(75 * 550 + 220) * 4 + 3], alpha);
        }
      }
    },
  );
  test('v3 comparison PNG and PDF reopen with visible paper texture', () async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    final media = MediaService(repo);
    final service = ExportService(media);
    Pdfrx.cacheDirectoryPath = Directory('build/test_pdf_cache').absolute.path;
    Pdfrx.pdfiumModulePath = File('build/native_assets/windows/pdfium.dll')
        .absolute
        .path;
    await media.initializePdf();
    final objects = <NoteObject>[];
    for (final version in [2, 3]) {
      for (var row = 0; row < 4; row++) {
        final brush = BrushPreset(
          kind: row < 2
              ? BrushKind.pencil
              : row == 2
              ? BrushKind.brush
              : BrushKind.highlighter,
          color: row == 3 ? 0xffe4ac14 : 0xff243346,
          width: row == 2 ? 10 : 14,
          inkVersion: version,
        );
        objects.add(
          createInkStroke(
            line(55 + (version - 2) * 260 + row * 62, row == 0 ? 0 : 1.5),
            brush,
          ),
        );
      }
    }
    final note = Notebook(
      id: 'v3',
      title: 'material',
      pages: [NotePage(id: 'p', width: 550, height: 540, objects: objects)],
    );
    await Directory(output).create(recursive: true);
    final png = await service.export(
      note,
      const ExportOptions(format: ExportFormat.png, scale: 2),
    );
    await File('$output/comparison.png').writeAsBytes(png.bytes);
    final pdfBytes = await service.export(
      note,
      const ExportOptions(format: ExportFormat.pdf),
    );
    await File('$output/comparison.pdf').writeAsBytes(pdfBytes.bytes);
    final pdf = await PdfDocument.openData(pdfBytes.bytes);
    try {
      final raster = (await pdf.pages.first.render(
        width: 1100,
        height: 1080,
        fullWidth: 1100,
        fullHeight: 1080,
      ))!;
      try {
        final image = img.Image.fromBytes(
          width: 1100,
          height: 1080,
          bytes: raster.pixels.buffer,
          numChannels: 4,
          order: img.ChannelOrder.bgra,
        );
        await File('$output/comparison-pdf.png')
            .writeAsBytes(img.encodePng(image));
        final canvas = img.decodePng(png.bytes)!;
        double darkness(img.Image im, int top) {
          var sum = 0.0;
          for (var y = top; y < top + 12; y++) {
            for (var x = 100; x < 980; x++) {
              sum += 255 - im.getPixel(x, y).r;
            }
          }
          return sum / (12 * 880);
        }

        final canvasDark = darkness(canvas, 744),
            pdfDark = darkness(image, 744);
        expect(pdfDark, greaterThan(1));
        expect((canvasDark - pdfDark).abs(), lessThan(16));
        print('side graphite PNG/PDF darkness: $canvasDark / $pdfDark');
      } finally {
        raster.dispose();
      }
    } finally {
      await pdf.dispose();
      media.dispose();
    }
  });
  test('v3 tone snapshots discard every replaced provisional tail', () {
    const brush = BrushPreset(kind: BrushKind.pencil, width: 5, inkVersion: 3);
    final builder = InkOutlineBuilder(brush);
    final points = <InkPoint>[];
    for (var i = 0; i < 12; i++) {
      final point = InkPoint(
        30 + i * 4,
        30 + (i % 3) * 9,
        pressure: (i % 4) / 3,
        tilt: (i % 3) * .7,
        time: i * 8,
      );
      points.add(point);
      builder.add(point);
      final fresh = InkOutlineBuilder(brush);
      for (final p in points) {
        fresh.add(p);
      }
      final actual = builder.tonePaths.toList(),
          expected = fresh.tonePaths.toList();
      for (var j = 0; j < actual.length; j++) {
        expect(actual[j].getBounds(), expected[j].getBounds());
        expect(
          actual[j].computeMetrics().length,
          expected[j].computeMetrics().length,
        );
      }
    }
  });
  test('long v3 input has fixed slots and bounded per-edge grain work', () async {
    const brush = BrushPreset(kind: BrushKind.pencil, width: 7, inkVersion: 3);
    final builder = InkOutlineBuilder(brush);
    final timer = Stopwatch()..start();
    for (var i = 0; i < 1500; i++) {
      builder.add(
        InkPoint(
          20 + i * .3,
          75 + math.sin(i / 19) * 20,
          time: i * 8,
          tilt: 1.3,
        ),
      );
    }
    expect(builder.tonePaths.length, 32);
    expect(
      builder.paperGrainCount,
      lessThan(builder.totalGeometryEdges * 256 * 96),
    );
    print(
      'v3 1500 update ${timer.elapsedMilliseconds} ms; grains=${builder.paperGrainCount}; edges=${builder.totalGeometryEdges}',
    );
    final extreme = inkPaperGrains(
      const InkDisplaySample(InkPoint(1e9, 1e9), 450),
      const InkDisplaySample(InkPoint(0, 0), 450),
      brush,
      Offset.zero,
    ).length;
    expect(extreme, lessThanOrEqualTo(256 * 96));
  });
}
