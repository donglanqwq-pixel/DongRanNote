import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/ui/note_painter.dart';

import 'package:lightweight_notes/core/ink_batch_cache.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  void paint(
    InkBatchCache cache,
    String page,
    List<NoteObject> objects, {
    bool Function(NoteObject)? visible,
  }) {
    final recorder = PictureRecorder();
    cache.paint(
      Canvas(recorder),
      page,
      objects,
      (_, _) {},
      mayPaintInk: visible,
    );
    recorder.endRecording().dispose();
  }

  List<NoteObject> objects(int count, int samples) => [
    for (var i = 0; i < count; i++)
      NoteObject(
        id: '$i',
        type: ObjectType.ink,
        points: [
          for (var p = 0; p < samples; p++)
            InkPoint(p.toDouble(), i.toDouble()),
        ],
      ),
  ];

  test('leaf handles and empty stroke charge stay bounded while appending', () {
    final cache = InkBatchCache(chunkSize: 2, maxChunks: 2, maxSamples: 5);
    addTearDown(cache.dispose);
    for (var count = 1; count <= 20; count++) {
      paint(cache, 'page', objects(count, 0));
      expect(cache.entryCount, lessThanOrEqualTo(2));
      expect(cache.strokePictureCount, lessThanOrEqualTo(4));
      expect(cache.strokeSampleCount, cache.strokePictureCount);
      expect(cache.strokeSampleCount, lessThanOrEqualTo(5));
    }
    cache.clear();
    expect(cache.strokePictureCount, 0);
    expect(cache.strokeSampleCount, 0);
  });

  test(
    'sample budget only retains leaf records belonging to admitted chunks',
    () {
      final cache = InkBatchCache(chunkSize: 2, maxChunks: 4, maxSamples: 10);
      addTearDown(cache.dispose);
      paint(cache, 'page', objects(12, 2));
      expect(cache.sampleCount, 8);
      expect(cache.strokeSampleCount, 8);
      expect(cache.strokePictureCount, 4);
      expect(cache.bypassedStrokes, 8);
      paint(cache, 'page', []);
      expect(cache.sampleCount, 0);
      expect(cache.strokeSampleCount, 0);
      expect(cache.strokePictureCount, 0);
    },
  );

  test(
    'offscreen leaf budget is released before admitting the new viewport',
    () {
      final cache = InkBatchCache(chunkSize: 2, maxChunks: 2, maxSamples: 8);
      addTearDown(cache.dispose);
      final values = objects(8, 2);
      paint(cache, 'page', values, visible: (o) => int.parse(o.id) < 4);
      expect(cache.strokePictureCount, 4);
      paint(cache, 'page', values, visible: (o) => int.parse(o.id) >= 4);
      expect(cache.strokePictureCount, 4);
      var draws = 0;
      final recorder = PictureRecorder();
      cache.paint(
        Canvas(recorder),
        'page',
        [
          for (final object in values)
            int.parse(object.id) >= 4 && int.parse(object.id).isEven
                ? object.copyWith(position: const Offset(2, 1))
                : object,
        ],
        (_, _) => draws++,
        mayPaintInk: (o) => int.parse(o.id) >= 4,
      );
      recorder.endRecording().dispose();
      expect(draws, 0);
    },
  );

  test(
    'same IDs on different pages have separate lifetimes and release fully',
    () {
      final cache = InkBatchCache(chunkSize: 2, maxChunks: 4);
      final oldCreate = Picture.onCreate, oldDispose = Picture.onDispose;
      final live = <Picture>{};
      Picture.onCreate = (picture) {
        oldCreate?.call(picture);
        live.add(picture);
      };
      Picture.onDispose = (picture) {
        oldDispose?.call(picture);
        live.remove(picture);
      };
      addTearDown(() {
        cache.dispose();
        Picture.onCreate = oldCreate;
        Picture.onDispose = oldDispose;
      });
      paint(cache, 'a', objects(3, 2));
      paint(cache, 'b', objects(3, 3));
      expect(cache.strokePictureCount, 6);
      cache.retainPages({'b'});
      expect(cache.strokePictureCount, 3);
      expect(cache.strokeSampleCount, 9);
      cache.dispose();
      expect(live, isEmpty);
    },
  );

  for (final kind in [BrushKind.pencil, BrushKind.brush]) {
    test('$kind translated leaves keep pixels and bounded lifecycle', () async {
      final cache = InkBatchCache(chunkSize: 8, maxChunks: 80);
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
      var draws = 0;
      Future<List<int>> render(
        List<NoteObject> values,
        bool cached, {
        bool evidence = false,
      }) async {
        final recorder = PictureRecorder();
        final canvas = Canvas(recorder);
        void draw(Canvas c, NoteObject o) {
          draws++;
          c.save();
          applyObjectTransform(c, o);
          paintInk(c, o);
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
        final data = (await image.toByteData())!;
        final bytes = data.buffer.asUint8List().toList();
        if (evidence) {
          final bitmap = img.Image.fromBytes(
            width: 90,
            height: 90,
            bytes: data.buffer,
            numChannels: 4,
            order: img.ChannelOrder.rgba,
          );
          final file = File(
            'artifacts/reports/verification/cold-stroke-cache-20261123/first-move-${kind.name}.jpg',
          );
          await file.parent.create(recursive: true);
          await file.writeAsBytes(img.encodeJpg(bitmap, quality: 84));
        }
        image.dispose();
        picture.dispose();
        return bytes;
      }

      expect(await render(objects, true), await render(objects, false));
      for (var frame = 1; frame <= 3; frame++) {
        final moved = [
          for (var i = 0; i < objects.length; i++)
            i.isEven
                ? objects[i].copyWith(
                    position:
                        objects[i].position +
                        Offset(frame * 2.0, frame.toDouble()),
                  )
                : objects[i],
        ];
        draws = 0;
        final actual = await render(moved, true, evidence: frame == 1);
        expect(draws, 0);
        expect(actual, await render(moved, false));
      }
      final changed = [...objects];
      changed[2] = changed[2].copyWith(color: 0xff1188aa);
      draws = 0;
      final actual = await render(changed, true);
      expect(draws, 1);
      expect(actual, await render(changed, false));
      expect(
        cache.strokePictureCount,
        lessThanOrEqualTo(cache.maxStrokePictures),
      );
      cache.clear();
      expect(cache.strokePictureCount, 0);
    });
  }
  test('failed recording releases new leaves and a later repaint recovers', () {
    final cache = InkBatchCache();
    addTearDown(cache.dispose);
    final objects = [
      for (var i = 0; i < 5; i++)
        NoteObject(
          id: '$i',
          type: ObjectType.ink,
          points: const [InkPoint(0, 0), InkPoint(5, 5)],
        ),
    ];
    final recorder = PictureRecorder();
    expect(
      () => cache.paint(Canvas(recorder), 'page', objects, (_, o) {
        if (o.id == '2') throw StateError('fixture');
      }),
      throwsStateError,
    );
    recorder.endRecording().dispose();
    expect(cache.strokePictureCount, 0);
    expect(cache.strokeSampleCount, 0);
    expect(cache.entryCount, 0);
    expect(cache.sampleCount, 0);
    final retry = PictureRecorder();
    cache.paint(Canvas(retry), 'page', objects, (_, _) {});
    retry.endRecording().dispose();
    expect(cache.entryCount, 1);
  });
}
