import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:pdf/pdf.dart' as pdf;
import 'package:pdfrx/pdfrx.dart';
import 'package:vector_math/vector_math_64.dart' as vm;
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/export_service.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/data/pdf_ink_form.dart';

const _output = 'artifacts/reports/verification/pdf-size-next-20261124/integration';

Future<Uint8List> _legacy(List<NotePage> pages) async {
  final doc = pdf.PdfDocument();
  for (final source in pages) {
    final page = pdf.PdfPage(
      doc,
      pageFormat: pdf.PdfPageFormat(source.width, source.height, marginAll: 0),
    );
    final canvas = page.getGraphics();
    canvas.setTransform(
      vm.Matrix4.identity()
        ..translateByDouble(0, source.height, 0, 1)
        ..scaleByDouble(1, -1, 1, 1),
    );
    canvas.drawRect(0, 0, source.width, source.height);
    canvas.clipPath();
    canvas.setFillColor(pdf.PdfColor.fromInt(source.background.color));
    canvas.drawRect(0, 0, source.width, source.height);
    canvas.fillPath();
    for (final object in source.objects) {
      canvas.saveContext();
      canvas.setTransform(
        vm.Matrix4.identity()
          ..translateByDouble(object.center.dx, object.center.dy, 0, 1)
          ..rotateZ(object.rotation)
          ..scaleByDouble(object.scaleX, object.scaleY, 1, 1)
          ..translateByDouble(-object.width / 2, -object.height / 2, 0, 1),
      );
      _LegacyInk().paint(canvas, doc, object);
      canvas.restoreContext();
    }
  }
  return doc.save();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late MediaService media;
  late ExportService service;
  setUpAll(() async {
    await Directory('$_output-cache').create(recursive: true);
    Pdfrx.cacheDirectoryPath = Directory('$_output-cache').absolute.path;
    for (final path in [
      'build/native_assets/windows/pdfium.dll',
      'build/native_assets/linux/libpdfium.so',
      'build/native_assets/macos/libpdfium.dylib',
    ]) {
      if (File(path).existsSync()) {
        Pdfrx.pdfiumModulePath = File(path).absolute.path;
        break;
      }
    }
    media = MediaService(
      await LibraryRepository.open(store: MemoryKeyValueStore()),
    );
    service = ExportService(media);
    await media.initializePdf();
  });
  tearDownAll(() => media.dispose());

  List<InkPoint> trajectory(int count) => [
    for (var i = 0; i < count; i++)
      InkPoint(
        20 + i * .55,
        45 + 22 * math.sin(i / 17),
        time: i * 8,
        pressure: .2 + .75 * (1 + math.sin(i / 29)) / 2,
        tilt: .8 + .6 * math.sin(i / 37),
        orientation: i / 43,
      ),
  ];

  test('adaptive PDF decimals bound transformed nib and connector error', () {
    const k = .5522847498307936;
    const scales = [
      (1.0, 1.0),
      (-1.0, .1),
      (.00000001, -.00000001),
      (1.0000001, .5),
      (-10.0, 2.0),
      (.1, -10.0),
      (9.9999999, -3.0),
      (10.0000001, 1.0),
      (-1000.0, .5),
    ];
    final random = math.Random(241124);
    double serialized(double n) => double.parse(n.toStringAsFixed(5));
    var maximum = 0.0;
    for (var i = 0; i < 10000; i++) {
      final (sx, sy) = scales[i % scales.length];
      final scale = math.max(sx.abs(), sy.abs());
      final encoding = PdfInkEncoding(sx, sy);
      expect(
        encoding.decimals,
        scale <= 1
            ? 3
            : scale <= 10
            ? 4
            : 5,
      );
      final x = random.nextDouble() * 4000 - 2000;
      final y = random.nextDouble() * 4000 - 2000;
      final major = .05 + random.nextDouble() * 75;
      final minor = major * (.2 + random.nextDouble() * .8);
      final angle = random.nextDouble() * math.pi * 2;
      final c = math.cos(angle), sn = math.sin(angle);
      final coefficients = [
        major * c,
        major * sn,
        -minor * sn,
        minor * c,
        x - major * c + minor * sn,
        y - major * sn - minor * c,
      ];
      final encoded = coefficients
          .map(encoding.coordinate)
          .map(serialized)
          .toList();
      if (scale > 10) {
        for (var n = 0; n < 6; n++) {
          expect(encoding.coordinate(coefficients[n]), coefficients[n]);
          expect(encoded[n], serialized(coefficients[n]));
        }
        expect(encoding.coordinate(x), x);
        continue;
      }
      void check(double dx, double dy) {
        final transformedX = c * sx * dx - sn * sy * dy;
        final transformedY = sn * sx * dx + c * sy * dy;
        maximum = math.max(
          maximum,
          math.sqrt(transformedX * transformedX + transformedY * transformedY),
        );
      }

      for (final p in [
        const Offset(0, -1),
        const Offset(k, -1),
        const Offset(1, -k),
        const Offset(1, 0),
        const Offset(1, k),
        const Offset(k, 1),
        const Offset(0, 1),
        const Offset(-k, 1),
        const Offset(-1, k),
        const Offset(-1, 0),
        const Offset(-1, -k),
        const Offset(-k, -1),
      ]) {
        final oldX = x + p.dx * major * c - p.dy * minor * sn;
        final oldY = y + p.dx * major * sn + p.dy * minor * c;
        final newX =
            encoded[0] * (p.dx + 1) + encoded[2] * (p.dy + 1) + encoded[4];
        final newY =
            encoded[1] * (p.dx + 1) + encoded[3] * (p.dy + 1) + encoded[5];
        check(oldX - newX, oldY - newY);
      }
      check(x - encoding.coordinate(x), y - encoding.coordinate(y));
    }
    print('COMPACT maximum transformed nib/connector error=$maximum pt');
    expect(maximum, lessThan(.004));
  });

  test(
    'opaque nibs reuse one resource; translucent foldbacks keep alpha once',
    () async {
      final doc = pdf.PdfDocument(compress: false);
      final page = pdf.PdfPage(
        doc,
        pageFormat: const pdf.PdfPageFormat(100, 100, marginAll: 0),
      );
      final canvas = page.getGraphics();
      canvas.setFillColor(pdf.PdfColors.white);
      canvas.drawRect(0, 0, 100, 100);
      canvas.fillPath();
      canvas.setFillColor(pdf.PdfColors.green);
      final forms = PdfInkForms(doc), encoding = PdfInkEncoding(1, 1);
      void stroke(double opacity, double x, double y, int repeats) {
        forms.drawLayer(
          canvas,
          page: page,
          left: x - 11,
          top: y - 11,
          width: 22,
          height: 22,
          opacity: opacity,
          color: pdf.PdfColors.red,
          paint: (layer) {
            for (var i = 0; i < repeats; i++) {
              forms.drawNib(layer, x, y, 10, 10, 1, 0, encoding: encoding);
            }
          },
        );
      }

      stroke(1, 20, 20, 2);
      expect(page.xObjects.length, 1);
      expect(page.xObjects.keys.every((k) => k.startsWith('/')), isTrue);
      stroke(.4, 30, 60, 2);
      stroke(.4, 40, 60, 1);
      canvas.drawRect(75, 5, 15, 15);
      canvas.fillPath();
      final bytes = await doc.save();
      final text = latin1.decode(bytes);
      expect(RegExp(r'/Subtype\s*/Form').allMatches(text).length, 3);
      expect(RegExp(r'/I\s+true').allMatches(text).length, 2);
      await File('$_output-alpha.pdf').writeAsBytes(bytes);
      final rendered = await PdfDocument.openData(bytes);
      try {
        final raster = (await rendered.pages.single.render(
          width: 100,
          height: 100,
          fullWidth: 100,
          fullHeight: 100,
        ))!;
        int green(int x, int y) => raster.pixels[(y * 100 + x) * 4 + 1];
        final redGreen = pdf.PdfColors.red.green * 255;
        expect(green(20, 80), closeTo(redGreen, 1));
        expect(green(25, 40), closeTo(255 * .6 + redGreen * .4, 2));
        expect(green(35, 40), closeTo(255 * .36 + redGreen * .64, 2));
        expect(
          raster.pixels[(85 * 100 + 80) * 4 + 2],
          closeTo(pdf.PdfColors.green.red * 255, 1),
        );
        print(
          'COMPACT alpha green: opaque=${green(20, 80)}, '
          'foldback=${green(25, 40)}, separate crossing=${green(35, 40)}',
        );
        expect(green(80, 85), greaterThan(100));
        raster.dispose();
      } finally {
        await rendered.dispose();
      }
    },
  );

  test(
    'actual nib matrices and connector coordinates use object scale precision',
    () async {
      String number(double n) => double.parse(n.toStringAsFixed(5)).toString();
      List<String> streams(Uint8List bytes) => [
        for (final m in RegExp(
          r'stream\n(.*?)\nendstream',
          dotAll: true,
        ).allMatches(latin1.decode(bytes)))
          (() {
            final data = latin1.encode(m.group(1)!);
            try {
              return latin1.decode(ZLibDecoder().convert(data));
            } on FormatException {
              return latin1.decode(data);
            }
          })(),
      ];
      for (final (sx, sy) in [
        (1.0, -.2),
        (1.0000001, 1.0),
        (-10.0, .4),
        (10.0000001, 1.0),
        (.00000001, -.00000001),
      ]) {
        final object = createInkStroke(
          [
            const InkPoint(1.234567, 3.456789, pressure: .61),
            const InkPoint(12.345678, 8.765432, pressure: .72),
          ],
          const BrushPreset(
            width: 3.456789,
            inkVersion: 1,
            smoothing: 0,
            speedEnabled: false,
          ),
        ).copyWith(scaleX: sx, scaleY: sy, rotation: .37);
        final samples = inkDisplaySamples(object);
        final encoding = PdfInkEncoding(sx, sy);
        final first = samples.first, next = samples[1];
        final angle = inkNibAngle(first.point, object.brushPreset);
        final major = first.width / 2,
            minor = major * inkNibMinorRatio(first.point, object.brushPreset);
        final c = math.cos(angle), sn = math.sin(angle);
        final matrix = [
          major * c,
          major * sn,
          -minor * sn,
          minor * c,
          first.point.x - major * c + minor * sn,
          first.point.y - major * sn - minor * c,
        ].map(encoding.coordinate).map(number).toList();
        final result = await service.export(
          Notebook(
            id: 'precision',
            title: 'precision',
            pages: [
              NotePage(id: 'p', width: 100, height: 100, objects: [object]),
            ],
          ),
          const ExportOptions(),
        );
        final contents = streams(result.bytes).join(' ');
        final matrices =
            RegExp(
                  r'q ((?:-?[0-9.]+ ){5}-?[0-9.]+) cm q 1 0 0 1 0 0 cm /X[0-9]+ Do',
                )
                .allMatches(contents)
                .map(
                  (m) => m
                      .group(1)!
                      .split(' ')
                      .map(double.parse)
                      .map(number)
                      .toList(),
                )
                .toList();
        expect(matrices, isNotEmpty);
        expect(matrices.first, matrix, reason: 'object scale=($sx,$sy)');
        final delta = next.point.offset - first.point.offset;
        final normal = Offset(-delta.dy, delta.dx) / delta.distance;
        final a = inkNibSupport(
          first.point,
          first.width,
          normal,
          object.brushPreset,
        );
        final b = inkNibSupport(
          next.point,
          next.width,
          normal,
          object.brushPreset,
        );
        final expected = [
          first.point.x - a.dx,
          first.point.y - a.dy,
          next.point.x - b.dx,
          next.point.y - b.dy,
          next.point.x + b.dx,
          next.point.y + b.dy,
          first.point.x + a.dx,
          first.point.y + a.dy,
        ].map(encoding.coordinate).map(number).toList();
        final quad = RegExp(
          r'(-?[0-9.]+) (-?[0-9.]+) m (-?[0-9.]+) (-?[0-9.]+) l (-?[0-9.]+) (-?[0-9.]+) l (-?[0-9.]+) (-?[0-9.]+) l h f',
        ).firstMatch(contents)!;
        final actual = [
          for (var i = 1; i <= 8; i++) number(double.parse(quad.group(i)!)),
        ];
        expect(actual, expected, reason: 'connector scale=($sx,$sy)');
      }
    },
  );

  test(
    'shared vector nib retains foldback alpha, transforms and tone order',
    () async {
      final objects = <NoteObject>[];
      for (final (kind, version) in [
        (BrushKind.fountain, 1),
        (BrushKind.brush, 1),
        (BrushKind.highlighter, 1),
        (BrushKind.pencil, 1),
        (BrushKind.pencil, 2),
        (BrushKind.brush, 3),
        (BrushKind.highlighter, 8),
      ]) {
        for (final opacity in [1.0, .45]) {
          final points = trajectory(110);
          final object = createInkStroke(
            [...points, ...points.reversed],
            BrushPreset(
              kind: kind,
              width: 13,
              opacity: opacity,
              inkVersion: version,
              speedEnabled: false,
            ),
          );
          final index = objects.length;
          objects.add(
            object.copyWith(
              position: Offset(index.isEven ? -7 : 115, 20 + (index ~/ 2) * 92),
              rotation: index.isEven ? .21 : -.31,
              scaleX: index.isEven ? 1.2 : -1.1,
              scaleY: .82,
            ),
          );
        }
      }
      // A separate translucent crossing stroke must compound opacity normally.
      objects.add(
        createInkStroke([
          const InkPoint(4, 30),
          const InkPoint(230, 650),
        ], const BrushPreset(width: 11, opacity: .4, inkVersion: 1)),
      );
      final pages = [
        NotePage(id: 'p', width: 260, height: 690, objects: objects),
      ];
      final before = await _legacy(pages);
      final after = (await service.export(
        Notebook(id: 'n', title: 'n', pages: pages),
        const ExportOptions(),
      )).bytes;
      await File('$_output-equivalence-before.pdf').writeAsBytes(before);
      await File('$_output-equivalence-after.pdf').writeAsBytes(after);
      final a = await PdfDocument.openData(before),
          b = await PdfDocument.openData(after);
      try {
        final x = (await a.pages.single.render(
          width: 1040,
          height: 2760,
          fullWidth: 1040,
          fullHeight: 2760,
        ))!;
        final y = (await b.pages.single.render(
          width: 1040,
          height: 2760,
          fullWidth: 1040,
          fullHeight: 2760,
        ))!;
        for (final (label, raster) in [('before', x), ('after', y)]) {
          final image = img.Image.fromBytes(
            width: raster.width,
            height: raster.height,
            bytes: raster.pixels.buffer,
            bytesOffset: raster.pixels.offsetInBytes,
            numChannels: 4,
            order: img.ChannelOrder.bgra,
          );
          await File('$_output-equivalence-$label.jpg')
              .writeAsBytes(img.encodeJpg(image, quality: 88));
        }
        var total = 0, changed = 0, maximum = 0;
        for (var i = 0; i < x.pixels.length; i += 4) {
          for (var c = 0; c < 3; c++) {
            final d = (x.pixels[i + c] - y.pixels[i + c]).abs();
            total += d;
            maximum = math.max(maximum, d);
            if (d > 8) changed++;
          }
        }
        final mean = total / (1040 * 2760 * 3);
        final fraction = changed / (1040 * 2760 * 3);
        print(
          'FORM pixels: mean=$mean fractionAbove8=$fraction maximum=$maximum',
        );
        await File('$_output-pixels.txt').writeAsString(
          'mean=$mean fractionAbove8=$fraction maximum=$maximum\n',
        );
        expect(mean, lessThan(.5));
        expect(fraction, lessThan(.005));
        x.dispose();
        y.dispose();
      } finally {
        await a.dispose();
        await b.dispose();
      }
    },
  );

  test('dense multi-page export shares nib and reduces vector stream size', () async {
    final points = trajectory(900);
    final objects = [
      for (var i = 0; i < 45; i++)
        createInkStroke(
          points,
          const BrushPreset(width: 2.6, inkVersion: 1),
        ).copyWith(position: Offset(5, i * 17.0)),
    ];
    final pages = [
      for (var i = 0; i < 3; i++)
        NotePage(id: 'p$i', width: 550, height: 800, objects: objects),
    ];
    final before = await _legacy(pages);
    final after = (await service.export(
      Notebook(id: 'dense', title: 'dense', pages: pages),
      const ExportOptions(),
    )).bytes;
    await File('$_output-size-before.pdf').writeAsBytes(before);
    await File('$_output-size-after.pdf').writeAsBytes(after);
    print(
      'FORM size: before=${before.length} after=${after.length} ratio=${after.length / before.length}',
    );
    expect(after.length, lessThan(before.length * .75));
  });
}

// Independent copy of the pre-Form PDF path, retained only as a test oracle.
class _LegacyInk {
  pdf.PdfColor _color(int value) => pdf.PdfColor.fromInt(value);
  void paint(
    pdf.PdfGraphics canvas,
    pdf.PdfDocument document,
    NoteObject object,
  ) {
    final opacity =
        (object.opacity *
                (object.brush == BrushKind.highlighter
                    ? .38
                    : object.brush == BrushKind.pencil
                    ? .76
                    : 1))
            .clamp(0.0, 1.0);
    final shaded = usesInkTones(object.brushPreset);
    final levels = inkToneLevelsFor(object.brushPreset);
    final samples = inkDisplaySamples(object);
    if (usesPaperTooth(object.brushPreset) ||
        usesBrushWash(object.brushPreset)) {
      throw StateError("Legacy oracle only covers ordinary vector ink");
    }
    for (var level = 0; level < (shaded ? levels.length : 1); level++) {
      canvas.setGraphicState(
        pdf.PdfGraphicState(
          opacity: shaded ? inkPdfToneAlpha(opacity, level, levels) : opacity,
        ),
      );
      canvas.setFillColor(_color(object.color));
      for (var i = 0; i < samples.length; i++) {
        final rawPrevious = i == 0 ? null : samples[i - 1];
        final edge = !shaded || level == 0
            ? (samples[i], rawPrevious)
            : clipInkToneEdge(
                samples[i],
                rawPrevious,
                levels[level],
                object.brushPreset,
              );
        if (edge == null) continue;
        final sample = edge.$1, prior = edge.$2;
        if (usesRectangularInkNib(object.brushPreset)) {
          _rectangularInkEdge(canvas, sample, prior, object.brushPreset);
          continue;
        }
        final point = sample.point;
        final previous = prior?.point;
        final width = sample.width;
        final minor = width / 2 * inkNibMinorRatio(point, object.brushPreset);
        // Keep the whole ink silhouette in one coordinate system and one fill,
        // rotating the Bézier control points rather than changing the path CTM.
        _nibEllipse(canvas, point, width / 2, minor, object.brushPreset);
        if (previous == null) continue;
        final delta = point.offset - previous.offset;
        if (delta.distance < .00001) continue;
        final previousWidth = prior!.width;
        final normal = Offset(-delta.dy, delta.dx) / delta.distance;
        final priorNib = inkNibSupport(
          previous,
          previousWidth,
          normal,
          object.brushPreset,
        );
        final currentNib = inkNibSupport(
          point,
          width,
          normal,
          object.brushPreset,
        );
        canvas.moveTo(previous.x - priorNib.dx, previous.y - priorNib.dy);
        canvas.lineTo(point.x - currentNib.dx, point.y - currentNib.dy);
        canvas.lineTo(point.x + currentNib.dx, point.y + currentNib.dy);
        canvas.lineTo(previous.x + priorNib.dx, previous.y + priorNib.dy);
        canvas.closePath();
      }
      canvas.fillPath();
    }
    if (object.brush == BrushKind.pencil && object.strokeWidth > 1.5) {
      canvas.setGraphicState(pdf.PdfGraphicState(opacity: opacity * .2));
      for (final dot in inkGrainDots(object)) {
        canvas.drawEllipse(dot.$1.dx, dot.$1.dy, dot.$2, dot.$2);
      }
      canvas.fillPath();
    }
  }

  void _rectangularInkEdge(
    pdf.PdfGraphics canvas,
    InkDisplaySample sample,
    InkDisplaySample? prior,
    BrushPreset brush,
  ) {
    for (final polygon in inkRectangularSweep(sample, prior, brush)) {
      canvas.moveTo(polygon.first.dx, polygon.first.dy);
      for (final point in polygon.skip(1)) {
        canvas.lineTo(point.dx, point.dy);
      }
      canvas.closePath();
    }
  }

  void _nibEllipse(
    pdf.PdfGraphics canvas,
    InkPoint point,
    double major,
    double minor,
    BrushPreset preset,
  ) {
    const k = .5522847498307936;
    final c = math.cos(inkNibAngle(point, preset)),
        s = math.sin(inkNibAngle(point, preset));
    Offset coordinate(double x, double y) =>
        Offset(point.x + x * c - y * s, point.y + x * s + y * c);
    void curve(
      double x1,
      double y1,
      double x2,
      double y2,
      double x3,
      double y3,
    ) {
      final a = coordinate(x1, y1),
          b = coordinate(x2, y2),
          end = coordinate(x3, y3);
      canvas.curveTo(a.dx, a.dy, b.dx, b.dy, end.dx, end.dy);
    }

    final start = coordinate(0, -minor);
    canvas.moveTo(start.dx, start.dy);
    curve(k * major, -minor, major, -k * minor, major, 0);
    curve(major, k * minor, k * major, minor, 0, minor);
    curve(-k * major, minor, -major, k * minor, -major, 0);
    curve(-major, -k * minor, -k * major, -minor, 0, -minor);
    canvas.closePath();
  }
}
