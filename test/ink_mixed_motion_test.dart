import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/ink_batch_cache.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/ui/note_painter.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'default slots retain 1000 strokes with alternating selected blocks',
    () {
      final cache = InkBatchCache();
      addTearDown(cache.dispose);
      final objects = [
        for (var i = 0; i < 1000; i++)
          NoteObject(
            id: '$i',
            type: ObjectType.ink,
            position: Offset(i * .137, i * .231),
            points: const [InkPoint(0, 0), InkPoint(10, 10)],
          ),
      ];
      var draws = 0;
      void paint(List<NoteObject> values) {
        final recorder = PictureRecorder();
        cache.paint(Canvas(recorder), 'page', values, (_, _) => draws++);
        recorder.endRecording().dispose();
      }

      paint(objects);
      for (var frame = 1; frame <= 3; frame++) {
        draws = 0;
        paint([
          for (var i = 0; i < objects.length; i++)
            i % 16 < 8
                ? objects[i].copyWith(
                    position:
                        objects[i].position +
                        Offset(frame * .123, frame * .876),
                  )
                : objects[i],
        ]);
        expect(draws, 0);
        expect(cache.entryCount, lessThanOrEqualTo(128));
        expect(cache.bypassedStrokes, 0);
      }
    },
  );
  test('default ceiling for distinct samples remains bounded and explicit', () {
    final cache = InkBatchCache();
    addTearDown(cache.dispose);
    final objects = [
      for (var i = 0; i < 5000; i++)
        NoteObject(
          id: '$i',
          type: ObjectType.ink,
          points: [
            for (var p = 0; p < 80; p++) InkPoint(p.toDouble(), i.toDouble()),
          ],
        ),
    ];
    void paint() {
      final recorder = PictureRecorder();
      cache.paint(Canvas(recorder), 'page', objects, (_, _) {});
      recorder.endRecording().dispose();
    }

    paint();
    final before = cache.bypassedStrokes;
    paint();
    expect(cache.sampleCount, lessThanOrEqualTo(250000));
    expect(cache.entryCount, lessThanOrEqualTo(128));
    expect(cache.bypassedStrokes - before, 1888);
  });
  test('interleaved selected strokes become reusable translation runs', () {
    final cache = InkBatchCache(chunkSize: 8, maxChunks: 80);
    addTearDown(cache.dispose);
    final original = [
      for (var i = 0; i < 64; i++)
        NoteObject(
          id: '$i',
          type: ObjectType.ink,
          position: Offset(i * .137, i * .231),
          points: const [InkPoint(0, 0), InkPoint(10, 10)],
        ),
    ];
    var draws = 0;
    void paint(List<NoteObject> objects) {
      final recorder = PictureRecorder();
      cache.paint(Canvas(recorder), 'page', objects, (_, _) => draws++);
      recorder.endRecording().dispose();
    }

    paint(original);
    for (var frame = 1; frame <= 4; frame++) {
      draws = 0;
      paint([
        for (var i = 0; i < original.length; i++)
          i.isEven
              ? original[i].copyWith(
                  position:
                      original[i].position + Offset(frame * .123, frame * .876),
                )
              : original[i],
      ]);
      if (frame > 1) expect(draws, 0);
      expect(cache.entryCount, lessThanOrEqualTo(cache.maxChunks));
      expect(cache.sampleCount, 128);
    }
  });
  for (final kind in [BrushKind.pencil, BrushKind.brush]) {
    for (final slots in [8, 80]) {
      test(
        '$kind mixed motion retains pixels, paint order and $slots slot limit',
        () async {
          final cache = InkBatchCache(chunkSize: 8, maxChunks: slots);
          addTearDown(cache.dispose);
          final objects = [
            for (var i = 0; i < 64; i++)
              createInkStroke(
                [
                  for (var j = 0; j < 8; j++)
                    InkPoint(
                      j * 3.0,
                      j % 3 * 4.0,
                      pressure: .2 + j / 20,
                      tilt: .9,
                      orientation: j / 10,
                      time: j / 100,
                    ),
                ],
                BrushPreset(
                  kind: kind,
                  width: 4,
                  opacity: .4,
                  color: i.isEven ? 0xffcc2244 : 0xff2244cc,
                ),
                id: '$i',
              ).copyWith(
                position: Offset(10 + i % 8 * 4.0, 10 + i ~/ 8 * 4.0),
                rotation: i * .03,
                scaleX: i.isEven ? -1 : 1,
              ),
          ];
          final separator = NoteObject(
            id: 'separator',
            type: ObjectType.shape,
            width: 15,
            height: 15,
            position: const Offset(12, 12),
          );
          var draws = 0;
          Future<List<int>> render(
            List<NoteObject> values, {
            bool cached = true,
          }) async {
            final recorder = PictureRecorder();
            final canvas = Canvas(recorder);
            void draw(Canvas c, NoteObject o) {
              c.save();
              applyObjectTransform(c, o);
              if (o.type == ObjectType.ink) {
                draws++;
                paintInk(c, o);
              } else {
                c.drawRect(
                  Offset.zero & o.size,
                  Paint()..color = const Color(0x803322aa),
                );
              }
              c.restore();
            }

            if (cached) {
              cache.paint(canvas, 'page', values, draw);
            } else {
              for (final object in values) {
                draw(canvas, object);
              }
            }
            final picture = recorder.endRecording();
            final image = await picture.toImage(90, 90);
            final bytes = (await image.toByteData())!.buffer
                .asUint8List()
                .toList();
            image.dispose();
            picture.dispose();
            return bytes;
          }

          List<NoteObject> scene(int step) => [
            for (var i = 0; i < objects.length; i++) ...[
              if (i == 32) separator,
              i.isEven
                  ? objects[i].copyWith(
                      position:
                          objects[i].position +
                          Offset(step * 2.0, step.toDouble()),
                    )
                  : objects[i],
            ],
          ];
          expect(await render(scene(0)), await render(scene(0), cached: false));
          for (var frame = 1; frame <= 4; frame++) {
            draws = 0;
            final actual = await render(scene(frame));
            if (slots == 80 && frame > 1) expect(draws, 0);
            expect(cache.entryCount, lessThanOrEqualTo(slots));
            expect(cache.sampleCount, lessThanOrEqualTo(512));
            expect(actual, await render(scene(frame), cached: false));
          }
          expect(await render(scene(0)), await render(scene(0), cached: false));
          final recolored = [...scene(0)];
          recolored[2] = recolored[2].copyWith(color: 0xff1188aa);
          expect(
            await render(recolored),
            await render(recolored, cached: false),
          );
        },
      );
    }
  }
}
