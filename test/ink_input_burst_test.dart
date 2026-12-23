import 'dart:math' as math;
import 'dart:ui' as ui;
import 'dart:io';

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:image/image.dart' as img;
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/core/interaction.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/ink_compaction.dart';
import 'package:lightweight_notes/core/viewport.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';

void main() {
  for (final brush in [
    const BrushPreset(),
    const BrushPreset(kind: BrushKind.pencil, width: 5),
    const BrushPreset(
      kind: BrushKind.brush,
      width: 8,
      tiltEnabled: true,
      tiltShading: true,
    ),
    const BrushPreset(kind: BrushKind.highlighter, width: 12, opacity: .45),
  ]) {
    testWidgets(
      'event burst keeps raw ${brush.kind.name} samples without eager geometry',
      (tester) async {
        final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
        final editor = EditorController(
          Notebook.blank(width: 400, height: 400),
        );
        final media = MediaService(repo);
        final viewport = ViewportController();
        final key = GlobalKey<NoteCanvasState>();
        final capture = GlobalKey();
        final coordinator = InteractionCoordinator(
          viewport: viewport,
          onAction: (action) => key.currentState!.handleAction(action),
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: RepaintBoundary(
                key: capture,
                child: NoteCanvas(
                  key: key,
                  editor: editor,
                  media: media,
                  viewport: viewport,
                  coordinator: coordinator,
                  brush: brush,
                  settings: const {
                    'smartErase': false,
                    'shapeAssist': false,
                    'gestureAuditEnabled': false,
                  },
                  recognizer: null,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        viewport.setTransform(scale: 1, rotation: 0, translation: Offset.zero);
        await tester.pump();
        final source = List.generate(
          321,
          (i) => PointerSample(
            pointer: 90,
            position: Offset(40 + i * .8, 170 + 60 * math.sin(i / 15)),
            timeStamp: Duration(microseconds: 10000 + i * 4167),
            device: InputDevice.stylus,
            pressure: .2 + .7 * i / 320,
            tilt: i / 400,
            orientation: i / 150,
          ),
        );
        coordinator.handleDown(source.first);
        final watch = Stopwatch()..start();
        for (final sample in source.skip(1)) {
          coordinator.handleMove(sample);
        }
        watch.stop();
        expect(key.currentState!.previewSampleCount, source.length);
        expect(key.currentState!.previewGeometrySampleCount, 0);
        await tester.pump();
        expect(key.currentState!.previewGeometrySampleCount, source.length);
        await tester.runAsync(() async {
          final raster =
              await (capture.currentContext!.findRenderObject()!
                      as RenderRepaintBoundary)
                  .toImage();
          final bytes = (await raster.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          ))!;
          final decoded = img.Image.fromBytes(
            width: raster.width,
            height: raster.height,
            bytes: bytes.buffer,
            bytesOffset: bytes.offsetInBytes,
            numChannels: 4,
          );
          final out = Directory(
            'artifacts/reports/verification/ipad-inking-20261117/preview',
          );
          await out.create(recursive: true);
          await File('${out.path}/${brush.kind.name}.jpg')
              .writeAsBytes(img.encodeJpg(decoded, quality: 86));
          raster.dispose();
        });
        // A second event burst only invalidates the overlay. Existing geometry
        // remains settled; exactly the new points are consumed at the next paint.
        final end = PointerSample(
          pointer: 90,
          position: const Offset(310, 150),
          timeStamp: const Duration(microseconds: 1500000),
          device: InputDevice.stylus,
          pressure: .37,
          tilt: .4,
          orientation: .8,
        );
        coordinator.handleMove(end);
        expect(key.currentState!.previewGeometrySampleCount, source.length);
        expect(key.currentState!.previewSampleCount, source.length + 1);
        // Complete reception is checked before lift. Commit may perform one
        // bounded, render-verified compaction; compare the exact lawful result,
        // not an arbitrary reduced point count.
        final rawStroke = createInkStroke([
          for (final sample in [...source, end])
            InkPoint(
              sample.position.dx,
              sample.position.dy,
              time: sample.timeStamp.inMicroseconds / 1000,
              pressure: sample.pressure,
              tilt: sample.tilt,
              orientation: sample.orientation,
            ),
        ], brush);
        final expected = InkCompaction.compact(rawStroke);
        coordinator.handleUp(end);
        final stroke = editor.page.objects.single;
        expect(stroke.inkCompacted, isTrue);
        expect(stroke.position, expected.position);
        expect(stroke.inkVersion, expected.inkVersion);
        expect(
          stroke.points.map((p) => p.toJson()).toList(),
          expected.points.map((p) => p.toJson()).toList(),
        );
        expect(key.currentState!.previewSampleCount, 0);
        print(
          '${brush.kind.name}: ${source.length} raw events accepted in ${watch.elapsedMicroseconds} us; zero geometry before paint',
        );
        await tester.pumpWidget(const SizedBox());
        coordinator.dispose();
        viewport.dispose();
        editor.dispose();
        media.dispose();
        await repo.close();
      },
    );
  }
}
