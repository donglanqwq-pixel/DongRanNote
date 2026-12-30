import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/ink_batch_cache.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/ui/note_painter.dart';

NoteObject stroke(int i, BrushKind kind) =>
    createInkStroke(
      [
        for (var j = 0; j < 20; j++)
          InkPoint(
            j.toDouble(),
            8 * math.sin(j * .2),
            pressure: .4 + j / 100,
            tilt: .6,
            orientation: j / 50,
          ),
      ],
      BrushPreset(kind: kind, width: 4, opacity: .45),
      id: 'ink-$i',
    ).copyWith(
      position: Offset(20 + i % 8 * 13.0, 20 + i ~/ 8 * 14.0),
      rotation: i * .03,
      scaleX: i.isEven ? -1.2 : .8,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final kind in [BrushKind.pencil, BrushKind.brush]) {
    test(
      'bulk $kind moves reuse ink pictures without rebuilding material',
      () async {
        final cache = InkBatchCache(chunkSize: 8);
        addTearDown(cache.dispose);
        final objects = List.generate(32, (i) => stroke(i, kind));
        var draws = 0;
        Future<List<int>> render(
          List<NoteObject> values, {
          bool cached = true,
        }) async {
          final recorder = PictureRecorder();
          final canvas = Canvas(recorder);
          void draw(Canvas canvas, NoteObject object) {
            draws++;
            canvas.save();
            applyObjectTransform(canvas, object);
            paintInk(canvas, object);
            canvas.restore();
          }

          if (cached) {
            cache.paint(canvas, 'page', values, draw);
          } else {
            for (final object in values) {
              draw(canvas, object);
            }
          }
          final picture = recorder.endRecording();
          final image = await picture.toImage(200, 150);
          final pixels = (await image.toByteData())!.buffer
              .asUint8List()
              .toList();
          image.dispose();
          picture.dispose();
          return pixels;
        }

        await render(objects);
        final recordings = cache.recordings;
        for (var frame = 1; frame <= 12; frame++) {
          final moved = [
            for (final o in objects)
              o.copyWith(
                position: o.position + Offset(frame * 2.0, frame.toDouble()),
              ),
          ];
          draws = 0;
          final pixels = await render(moved);
          expect(draws, 0, reason: 'frame $frame must not rebuild material');
          expect(cache.recordings, recordings);
          expect(pixels, await render(moved, cached: false));
        }
        // Fractional outer transforms can quantize edge coverage differently
        // from flattened per-object transforms; retain the same vector geometry
        // within one 8-bit coverage quantum rather than demand byte identity.
        final fractional = [
          for (final o in objects)
            o.copyWith(position: o.position + const Offset(.123456, .876543)),
        ];
        draws = 0;
        final retained = await render(fractional);
        expect(draws, 0);
        final direct = await render(fractional, cached: false);
        for (var i = 0; i < retained.length; i++) {
          expect((retained[i] - direct[i]).abs(), lessThanOrEqualTo(1));
        }
        expect(await render(objects), await render(objects, cached: false));
        final shiftedOne = [
          objects.first.copyWith(
            position: objects.first.position + const Offset(.001, 0),
          ),
          ...objects.skip(1),
        ];
        draws = 0;
        final beforeSplit = cache.recordings;
        final separatelyShifted = await render(shiftedOne);
        expect(
          cache.recordings,
          greaterThan(beforeSplit),
          reason: 'relative displacement must split the parent picture',
        );
        expect(draws, 0, reason: 'the split reuses each unchanged stroke');
        expect(separatelyShifted, await render(shiftedOne, cached: false));
        final edited = [
          objects.first.copyWith(color: 0xffaa2255),
          ...objects.skip(1),
        ];
        expect(await render(edited), await render(edited, cached: false));
      },
    );
  }
  test(
    'single ink pictures survive transforms but invalidate every brush field',
    () {
      final cache = InkRenderCache();
      addTearDown(cache.dispose);
      final object = stroke(0, BrushKind.pencil);
      void paint(NoteObject object) {
        final recorder = PictureRecorder();
        cache.paint(Canvas(recorder), object);
        recorder.endRecording().dispose();
      }

      paint(object);
      paint(
        object.copyWith(
          position: const Offset(32, 18),
          rotation: .4,
          scaleX: -2,
        ),
      );
      expect(cache.misses, 1);
      expect(cache.hits, 1);
      for (final changed in [
        object.copyWith(color: 0xffaa2233),
        object.copyWith(opacity: .2),
        object.copyWith(strokeWidth: 3),
        object.copyWith(brush: BrushKind.brush),
        object.copyWith(pressureEnabled: false),
        object.copyWith(speedEnabled: false),
        object.copyWith(tiltEnabled: false),
        object.copyWith(tiltShading: false),
        object.copyWith(inkVersion: 1),
        object.copyWith(smoothing: .3),
        object.copyWith(points: [...object.points]),
      ]) {
        paint(object);
        final before = cache.misses;
        paint(changed);
        expect(cache.misses, before + 1);
      }
    },
  );
  test('editor bulk translation keeps samples, draw order and one undo', () {
    final objects = List.generate(1000, (i) => stroke(i, BrushKind.pencil));
    final editor = EditorController(
      Notebook(
        id: 'note',
        title: 'Motion',
        pages: [
          NotePage(id: 'page', width: 1000, height: 4000, objects: objects),
        ],
      ),
    );
    addTearDown(editor.dispose);
    editor.selectIds(objects.map((o) => o.id));
    editor.beginTransaction('移动');
    for (var i = 1; i <= 8; i++) {
      editor.moveSelectionAcrossPages(Offset(i.toDouble(), i.toDouble()));
    }
    final projected = editor.notebook;
    editor.commitTransaction();
    expect(editor.notebook, same(projected));
    expect(editor.undoCount, 1);
    expect(editor.page.objects.map((o) => o.id), objects.map((o) => o.id));
    for (var i = 0; i < objects.length; i++) {
      expect(identical(editor.page.objects[i].points, objects[i].points), true);
      expect(
        (editor.page.objects[i].position -
                objects[i].position -
                const Offset(8, 8))
            .distance,
        lessThan(1e-10),
      );
    }
    editor.undo();
    expect(editor.page.objects, objects);
    editor.redo();
    expect(editor.page.objects.length, objects.length);
  });
}
