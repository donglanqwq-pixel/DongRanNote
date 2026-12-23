import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('v2 tone ramps have bounded pixel steps and retain v1 wash', () async {
    final recorder = PictureRecorder();
    final canvas = Canvas(recorder);
    for (final version in [1, 2]) {
      for (final kind in [BrushKind.pencil, BrushKind.brush]) {
        final y =
            (version - 1) * 150 + (kind == BrushKind.pencil ? 40.0 : 110.0);
        final brush = BrushPreset(
          kind: kind,
          color: 0xff000000,
          width: 18,
          speedEnabled: false,
          inkVersion: version,
        );
        final points = [
          for (var i = 0; i <= 240; i++)
            InkPoint(
              30 + i * 2.5,
              y,
              time: i * 8,
              pressure: kind == BrushKind.pencil ? i / 240 : .5,
              tilt: kind == BrushKind.brush ? i / 240 * math.pi / 2 : 0,
              orientation: 0,
            ),
        ];
        // Isolate material tone from the intentionally discrete pencil grain.
        final outline = InkOutlineBuilder(brush);
        for (final p in points) {
          outline.add(p);
        }
        paintInkOutline(canvas, outline, brush);
      }
    }
    final picture = recorder.endRecording();
    final image = await picture.toImage(660, 310);
    final bytes = (await image.toByteData(format: ImageByteFormat.rawRgba))!
        .buffer
        .asUint8List();
    final steps = <String, int>{};
    for (final (name, y) in [('pencil', 190), ('brush', 260)]) {
      var largest = 0;
      for (var x = 45; x < 615; x++) {
        final a = bytes[(y * 660 + x) * 4 + 3];
        final b = bytes[(y * 660 + x + 1) * 4 + 3];
        largest = math.max(largest, (a - b).abs());
      }
      steps[name] = largest;
      // No former 15–23 alpha-unit plateaus/steps along the wash ramp.
      expect(largest, lessThanOrEqualTo(7), reason: name);
    }
    expect(bytes[(110 * 660 + 625) * 4 + 3], inInclusiveRange(113, 116));
    await Directory('build/material-review').create(recursive: true);
    final paperRecorder = PictureRecorder();
    final paperCanvas = Canvas(paperRecorder);
    paperCanvas.drawColor(const Color(0xffffffff), BlendMode.src);
    paperCanvas.drawImage(image, Offset.zero, Paint());
    final paperPicture = paperRecorder.endRecording();
    final paper = await paperPicture.toImage(660, 310);
    await File('build/material-review/tone-ramps.png').writeAsBytes(
      (await paper.toByteData(format: ImageByteFormat.png))!.buffer
          .asUint8List(),
    );
    paper.dispose();
    paperPicture.dispose();
    print('v2 largest centerline alpha steps: $steps');
    image.dispose();
    picture.dispose();
  });
  test(
    'same-host long input update and rendering cost for 8 versus 32 tones',
    () async {
      final results = <String, Object>{};
      for (final kind in [BrushKind.brush, BrushKind.pencil]) {
        for (final version in [1, 2]) {
          final brush = BrushPreset(
            kind: kind,
            width: 7,
            inkVersion: version,
            speedEnabled: false,
            color: 0xff000000,
          );
          final builder = InkOutlineBuilder(brush);
          final updates = <int>[], frames = <int>[];
          for (var chunk = 0; chunk < 16; chunk++) {
            final update = Stopwatch()..start();
            for (var j = 0; j < 64; j++) {
              final i = chunk * 64 + j;
              builder.add(
                InkPoint(
                  20 + i * .45,
                  100 + math.sin(i / 13) * 60,
                  time: i * 8,
                  pressure: .2 + .6 * (math.sin(i / 41) + 1) / 2,
                  tilt: .7 + .6 * math.sin(i / 57),
                  orientation: math.sin(i / 79),
                ),
              );
            }
            updates.add(update.elapsedMicroseconds);
            final frame = Stopwatch()..start();
            final recorder = PictureRecorder();
            paintInkOutline(Canvas(recorder), builder, brush);
            final picture = recorder.endRecording();
            final image = await picture.toImage(512, 220);
            image.dispose();
            picture.dispose();
            frames.add(frame.elapsedMicroseconds);
          }
          updates.sort();
          frames.sort();
          results['${kind.name}-v$version'] = {
            'samples': 1024,
            'chunkSamples': 64,
            'tones': builder.tonePaths.length,
            'updateChunkMedianUs': updates[8],
            'updateChunkP95Us': updates[15],
            'rasterFrameMedianUs': frames[8],
            'rasterFrameP95Us': frames[15],
            'geometryEdges': builder.geometryEdges,
            'totalGeometryEdges': builder.totalGeometryEdges,
          };
          expect(builder.geometryEdges, lessThan(1024 * 66));
          if (version == 2) {
            expect(
              builder.totalGeometryEdges,
              lessThan(builder.geometryEdges * 4),
            );
          }
        }
      }
      await Directory('build/material-review').create(recursive: true);
      await File('build/material-review/long-input-cost.json')
          .writeAsString(const JsonEncoder.withIndent('  ').convert(results));
      print('long-input cost (debug, same host): ${jsonEncode(results)}');
    },
  );
}
