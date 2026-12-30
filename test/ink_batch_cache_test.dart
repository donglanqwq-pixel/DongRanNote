import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/ink_batch_cache.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/paper_appearance.dart';
import 'package:lightweight_notes/ui/note_painter.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';

NoteObject stroke(
  int i, {
  BrushKind kind = BrushKind.pencil,
  int points = 20,
}) => createInkStroke(
  List.generate(
    points,
    (j) => InkPoint(
      j.toDouble() + 5,
      20 + 10 * math.sin(j * .2),
      pressure: .5,
      tilt: .7,
    ),
  ),
  BrushPreset(kind: kind, opacity: .4, tiltShading: true),
  id: 's$i',
);
void draw(Canvas c, NoteObject o) {
  c.save();
  applyObjectTransform(c, o);
  if (o.type == ObjectType.ink) {
    paintInk(c, o);
  } else {
    c.drawRect(Offset.zero & o.size, Paint()..color = const Color(0x804422aa));
  }
  c.restore();
}

void pass(InkBatchCache cache, List<NoteObject> objects, {String page = 'p'}) {
  final r = PictureRecorder();
  cache.paint(Canvas(r), page, objects, draw);
  r.endRecording().dispose();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('moving the viewport reveals complete chunks at original fidelity', () async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    final media = MediaService(repo);
    final cache = InkRenderCache();
    addTearDown(cache.dispose);
    addTearDown(media.dispose);
    addTearDown(repo.close);
    final page = NotePage(
      id: 'viewport',
      width: 250,
      height: 600,
      objects: [
        // These validated ink samples extend beyond the nominal object's box,
        // which is itself offscreen. Transforming the raw hull must keep them.
        NoteObject(
          id: 'extends-to-upper-view',
          type: ObjectType.ink,
          width: 2,
          height: 2,
          position: const Offset(105, 231),
          scaleX: -1,
          rotation: .4,
          points: const [InkPoint(5, -169), InkPoint(27, -139)],
        ),
        for (var i = 1; i < 320; i++)
          stroke(i, kind: BrushKind.ballpoint, points: 5).copyWith(
            position: Offset(
              9 + i % 20 * 9.0,
              i < 32 ? 21 : 350 + i % 3 * 12.0,
            ),
          ),
      ],
    );
    Future<List<int>> paint(Rect view, {required bool culled}) async {
      final r = PictureRecorder();
      final c = Canvas(r)..translate(-view.left, -view.top);
      c.clipRect(view);
      NotePainter(
        page: page,
        media: media,
        inkCache: culled ? cache : null,
        inkViewport: culled ? view.inflate(2) : null,
      ).paint(c, page.size);
      final picture = r.endRecording();
      final image = await picture.toImage(
        view.width.ceil(),
        view.height.ceil(),
      );
      final pixels = (await image.toByteData())!.buffer.asUint8List().toList();
      image.dispose();
      picture.dispose();
      return pixels;
    }

    const top = Rect.fromLTWH(0, 0, 250, 140);
    const bottom = Rect.fromLTWH(0, 311, 250, 130);
    expect(await paint(top, culled: true), await paint(top, culled: false));
    expect(cache.batches.recordings, 1);
    expect(
      await paint(bottom, culled: true),
      await paint(bottom, culled: false),
    );
    expect(cache.batches.recordings, 10);
    expect(await paint(top, culled: true), await paint(top, culled: false));
    expect(cache.batches.recordings, 10);
  });

  test(
    'NotePainter uses chunk cache without duplicate single-stroke pictures',
    () async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final media = MediaService(repo);
      final cache = InkRenderCache();
      final page = NotePage(
        id: 'page',
        objects: List.generate(1000, (i) => stroke(i)),
      );
      for (var i = 0; i < 2; i++) {
        final r = PictureRecorder();
        NotePainter(
          page: page,
          media: media,
          inkCache: cache,
        ).paint(Canvas(r), page.size);
        r.endRecording().dispose();
      }
      expect(cache.batches.recordings, 32);
      expect(cache.batches.hits, 32);
      expect(cache.entryCount, 0);
      cache.clear();
      expect(cache.batches.entryCount, 0);
      media.dispose();
    },
  );
  test('paper appearance invalidates only its own admitted page', () async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    final media = MediaService(repo);
    final cache = InkRenderCache();
    addTearDown(cache.dispose);
    addTearDown(media.dispose);
    addTearDown(repo.close);
    final a = NotePage(id: 'a', objects: [stroke(1)]);
    // Page-local membership must also tolerate the same object ID on two pages.
    final b = NotePage(id: 'b', objects: [stroke(1)]);
    void prepare(NotePage page, {bool dark = false}) => NotePainter(
      page: page,
      media: media,
      inkCache: cache,
      appearance: PaperRenderOptions(
        theme: dark ? PaperTheme.dark : PaperTheme.light,
      ),
    ).prepareInkCache();

    prepare(a);
    prepare(b);
    expect(cache.batches.recordings, 2);
    prepare(a, dark: true);
    expect(cache.batches.recordings, 3);
    expect(cache.batches.containsObject('b', 's1'), isTrue);
    expect(cache.batches.hasStrokePicture('b', 's1'), isTrue);
    prepare(b);
    expect(cache.batches.recordings, 3);
    expect(cache.batches.hits, 1);
    expect(cache.batches.entryCount, 2);
    cache.batches.clearPage('a');
    expect(cache.batches.containsObject('a', 's1'), isFalse);
    expect(cache.batches.hasStrokePicture('a', 's1'), isFalse);
    expect(cache.batches.entryCount, 1);
    expect(cache.batches.strokePictureCount, 1);
    expect(cache.batches.sampleCount, b.objects.first.points.length);
    expect(cache.batches.strokeSampleCount, b.objects.first.points.length);
  });
  test('page plans keep no ownership for cold overflow or removed pages', () {
    final cache = InkBatchCache(chunkSize: 1, maxChunks: 1, maxSamples: 3);
    addTearDown(cache.dispose);
    final objects = List.generate(3, (i) => stroke(i, points: 3));
    cache.prepare('a', objects, draw);
    expect(cache.containsObject('a', 's0'), isTrue);
    expect(cache.containsObject('a', 's1'), isFalse);
    expect(cache.hasStrokePicture('a', 's1'), isFalse);
    cache.prepare('b', objects, draw);
    expect(cache.containsObject('b', 's0'), isFalse);
    cache.retainPages({'b'});
    expect(cache.entryCount, 0);
    expect(cache.sampleCount, 0);
    expect(cache.strokePictureCount, 0);
    expect(cache.strokeSampleCount, 0);
    cache.prepare('b', objects, draw);
    expect(cache.containsObject('b', 's0'), isTrue);
    expect(cache.containsObject('a', 's0'), isFalse);
  });
  test('1000 strokes reuse chunks; append only records tail', () {
    final cache = InkBatchCache();
    final objects = List.generate(1000, (i) => stroke(i));
    pass(cache, objects);
    expect(cache.recordings, 32);
    final before = cache.recordings;
    pass(cache, objects);
    expect(cache.recordings, before);
    pass(cache, [...objects, stroke(1000)]);
    expect(cache.recordings, before + 1);
    expect(cache.entryCount, 32);
    cache.dispose();
    expect(cache.entryCount, 0);
    expect(cache.sampleCount, 0);
  });
  test('front deletion and insertion preserve later admitted chunks', () {
    final cache = InkBatchCache(chunkSize: 4);
    final objects = List.generate(40, (i) => stroke(i));
    pass(cache, objects);
    final recorded = cache.recordings;
    pass(cache, objects.sublist(1));
    expect(cache.recordings, recorded + 1);
    expect(cache.hits, 9);
    final beforeInsert = cache.recordings;
    pass(cache, [stroke(100), ...objects.sublist(1)]);
    expect(cache.recordings, beforeInsert + 1);
    expect(cache.hits, 19);
    cache.dispose();
  });
  test('middle insertion cannot invalidate unrelated following chunks', () {
    final cache = InkBatchCache(chunkSize: 4);
    final objects = List.generate(40, (i) => stroke(i));
    pass(cache, objects);
    final before = cache.recordings;
    pass(cache, [...objects.take(2), stroke(100), ...objects.skip(2)]);
    expect(cache.recordings - before, 2);
    expect(cache.hits, 9);
    cache.dispose();
  });
  test(
    'repeated local edit records only the changed stroke after the split',
    () async {
      final cache = InkBatchCache(chunkSize: 8, maxChunks: 8);
      addTearDown(cache.dispose);
      final objects = List.generate(64, (i) => stroke(i, points: 4));
      final draws = <String>[];
      void paint() {
        final recorder = PictureRecorder();
        cache.paint(Canvas(recorder), 'p', objects, (c, o) {
          draws.add(o.id);
          draw(c, o);
        });
        recorder.endRecording().dispose();
      }

      paint();
      for (var i = 1; i <= 3; i++) {
        objects[11] = objects[11].copyWith(position: Offset(i * 3.0, 2));
        draws.clear();
        paint();
        if (i > 1) expect(draws, isEmpty);
        expect(cache.entryCount, lessThanOrEqualTo(8));
        expect(cache.sampleCount, 256);
        expect(await render(cache, objects, 1), await render(null, objects, 1));
      }
    },
  );
  test('stable chunks preserve pixels after front and middle edits', () async {
    final cache = InkBatchCache(chunkSize: 4);
    final objects = List.generate(
      12,
      (i) => stroke(i).copyWith(
        color: i.isEven ? 0xffcc2244 : 0xff2244cc,
        position: Offset(i * 1.5, i * 0.7),
        rotation: i * 0.03,
      ),
    );
    await render(cache, objects, 1);
    final changes = [
      objects.sublist(1),
      [stroke(100), ...objects.sublist(1)],
      [...objects.take(2), stroke(101), ...objects.skip(2)],
      objects.reversed.toList(),
      [
        ...objects.take(3),
        NoteObject(
          id: 'separator',
          type: ObjectType.shape,
          position: const Offset(15, 20),
          width: 20,
          height: 20,
        ),
        ...objects.skip(3),
      ],
    ];
    for (final changed in changes) {
      expect(await render(cache, changed, 1), await render(null, changed, 1));
    }
    cache.dispose();
  });
  test('duplicate chunk IDs fall back without wrong picture reuse', () async {
    final cache = InkBatchCache(chunkSize: 1);
    final a = stroke(0);
    final objects = [
      a,
      a.copyWith(color: 0xffee2211, position: const Offset(8, 4)),
    ];
    expect(await render(cache, objects, 1), await render(null, objects, 1));
    expect(cache.entryCount, 0);
    expect(cache.bypassedStrokes, 2);
    cache.dispose();
  });
  test('edit delete reorder page isolation and budgets', () {
    final cache = InkBatchCache(chunkSize: 2, maxChunks: 3, maxSamples: 100);
    final objects = List.generate(6, (i) => stroke(i, points: 10));
    pass(cache, objects);
    expect(cache.sampleCount, 60);
    pass(cache, [objects[0].copyWith(color: 0xffaa0000), ...objects.skip(1)]);
    expect(cache.recordings, 4);
    pass(cache, [objects[5], objects[0]]);
    expect(cache.entryCount, 2);
    pass(cache, [objects[1]], page: 'b');
    expect(cache.entryCount, 3);
    pass(cache, [], page: 'p');
    expect(cache.entryCount, 1);
    cache.clear();
    expect(cache.sampleCount, 0);
    pass(cache, [stroke(9, points: 101)]);
    expect(cache.entryCount, 0);
    expect(cache.bypassedStrokes, greaterThan(0));
    cache.dispose();
    final none = InkBatchCache(maxChunks: 0);
    pass(none, objects);
    expect(none.entryCount, 0);
    none.dispose();
  });
  test('all brushes mixed transparent transforms scale and invalidation are pixel exact', () async {
    for (final scale in [0.75, 1.0, 2.0]) {
      for (final kind in BrushKind.values) {
        final cache = InkBatchCache(chunkSize: 2);
        final a = stroke(0, kind: kind),
            b = stroke(1, kind: kind).copyWith(
              position: const Offset(8, 4),
              rotation: .2,
              scaleX: -1.1,
              scaleY: .8,
            );
        final shape = NoteObject(
          id: 'shape',
          type: ObjectType.shape,
          position: const Offset(10, 15),
          width: 20,
          height: 20,
        );
        final objects = [
          a,
          b,
          shape,
          a.copyWith(id: 's2', position: const Offset(4, 5)),
        ];
        expect(
          await render(cache, objects, scale),
          await render(null, objects, scale),
        );
        expect(
          await render(cache, objects, scale),
          await render(null, objects, scale),
        );
        final changed = [b, shape, a];
        expect(
          await render(cache, changed, scale),
          await render(null, changed, scale),
        );
        cache.dispose();
      }
    }
  });
  test('non-ink remains live and draw ordering is unchanged', () {
    final cache = InkBatchCache(chunkSize: 2);
    final objects = [
      stroke(1),
      NoteObject(id: 'dynamic', type: ObjectType.text),
      stroke(2),
    ];
    final calls = <String>[];
    void tracked(Canvas c, NoteObject o) {
      calls.add(o.id);
      draw(c, o);
    }

    for (var i = 0; i < 2; i++) {
      final r = PictureRecorder();
      cache.paint(Canvas(r), 'p', objects, tracked);
      r.endRecording().dispose();
    }
    expect(calls, ['s1', 'dynamic', 's2', 'dynamic']);
    cache.dispose();
  });
  test('dense cold pages pack prefixes and keep append geometry bounded', () {
    final cache = InkBatchCache();
    final objects = List.generate(5100, (i) => stroke(i));
    var geometry = 0;
    void tracked(Canvas canvas, NoteObject object) {
      geometry++;
      draw(canvas, object);
    }

    void paint(int length) {
      final recorder = PictureRecorder();
      cache.paint(Canvas(recorder), 'p', objects.sublist(0, length), tracked);
      recorder.endRecording().dispose();
    }

    paint(5000);
    expect(geometry, 5000);
    expect(cache.entryCount, lessThanOrEqualTo(128));
    expect(cache.sampleCount, 100000);
    expect(cache.bypassedStrokes, 0);
    final sw = Stopwatch()..start();
    for (var length = 5001; length <= 5100; length++) {
      final before = geometry;
      paint(length);
      expect(geometry - before, inInclusiveRange(1, 32));
    }
    sw.stop();
    final before = geometry;
    paint(5100);
    expect(geometry, before);
    expect(cache.sampleCount, 102000);
    expect(cache.bypassedStrokes, 0);
    print(
      'dense append frame mean_us=${sw.elapsedMicroseconds / 100} '
      'geometry_draws=${geometry - 5000} chunks=${cache.entryCount}',
    );
    cache.dispose();
  });
  test('dense default-budget pictures are pixel exact after append', () async {
    final cache = InkBatchCache();
    final objects = List.generate(
      5001,
      (i) => stroke(i, points: 3).copyWith(
        position: Offset(i % 71 * 0.9, i % 41 * 0.8),
        color: i.isEven ? 0x70cc2244 : 0x702244cc,
        rotation: i * 0.03,
      ),
    );
    for (final page in [objects.sublist(0, 5000), objects]) {
      expect(await render(cache, page, 1), await render(null, page, 1));
    }
    expect(cache.bypassedStrokes, 0);
    cache.dispose();
  });
  test('explicit sample ceiling keeps its bounded bypass behavior', () {
    final bounded = InkBatchCache(maxSamples: 4096 * 20);
    final page = List.generate(5000, (i) => stroke(i));
    pass(bounded, page);
    final bypassed = bounded.bypassedStrokes;
    final baseline = Stopwatch()..start();
    for (var i = 0; i < 10; i++) {
      pass(bounded, page);
    }
    baseline.stop();
    expect((bounded.bypassedStrokes - bypassed) ~/ 10, 904);
    print(
      '4096-stroke ceiling frame mean_us=${baseline.elapsedMicroseconds / 10} '
      'geometry_draws_per_frame=904',
    );
    bounded.dispose();
  });
  test(
    'gradual growth crosses chunk capacity without redrawing old geometry',
    () {
      final cache = InkBatchCache();
      final objects = List.generate(5100, (i) => stroke(i, points: 3));
      var geometry = 0;
      void paint(int length) {
        final recorder = PictureRecorder();
        cache.paint(Canvas(recorder), 'p', objects.sublist(0, length), (c, o) {
          geometry++;
          c.drawRect(const Rect.fromLTWH(1, 1, 2, 2), Paint());
        });
        recorder.endRecording().dispose();
      }

      for (var length = 1; length < 3900; length += 31) {
        final before = geometry;
        paint(length);
        expect(geometry - before, lessThanOrEqualTo(62));
      }
      paint(3900);
      for (var length = 3901; length <= 5100; length++) {
        final before = geometry;
        paint(length);
        expect(geometry - before, inInclusiveRange(1, 32), reason: '$length');
        expect(cache.entryCount, lessThanOrEqualTo(128));
        expect(cache.bypassedStrokes, 0);
      }
      expect(cache.sampleCount, 15300);
      cache.dispose();
    },
  );
  test(
    'packed pictures preserve pixels across append, edits and separators',
    () async {
      final cache = InkBatchCache(chunkSize: 4, maxChunks: 8);
      final objects = List.generate(
        70,
        (i) => stroke(i, points: 3).copyWith(
          color: i.isEven ? 0x70cc2244 : 0x702244cc,
          position: Offset(i % 13 * 1.5, i % 7 * 0.7),
          rotation: i * 0.03,
        ),
      );
      final separator = NoteObject(
        id: 'split',
        type: ObjectType.shape,
        position: const Offset(10, 15),
        width: 20,
        height: 20,
      );
      final changes = [
        objects.sublist(0, 65),
        objects.sublist(0, 66),
        objects,
        objects.sublist(1),
        objects.reversed.toList(),
        [...objects.take(35), separator, ...objects.skip(35)],
      ];
      for (final changed in changes) {
        expect(await render(cache, changed, 1), await render(null, changed, 1));
        expect(await render(cache, changed, 1), await render(null, changed, 1));
        expect(cache.entryCount, lessThanOrEqualTo(8));
      }
      cache.dispose();
    },
  );
  test('packing respects shared page slots, sample budgets and release', () {
    final cache = InkBatchCache(chunkSize: 2, maxChunks: 8, maxSamples: 100);
    final a = List.generate(6, (i) => stroke(i, points: 2));
    final b = List.generate(30, (i) => stroke(i + 100, points: 2));
    pass(cache, a, page: 'a');
    pass(cache, b, page: 'b');
    expect(cache.entryCount, 8);
    expect(cache.sampleCount, 72);
    final before = cache.recordings;
    pass(cache, a, page: 'a');
    pass(cache, b, page: 'b');
    expect(cache.recordings, before);
    expect(cache.bypassedStrokes, 0);
    cache.retainPages({'b'});
    expect(cache.entryCount, 5);
    expect(cache.sampleCount, 60);
    pass(
      cache,
      List.generate(60, (i) => stroke(i + 100, points: 2)),
      page: 'b',
    );
    expect(cache.sampleCount, lessThanOrEqualTo(100));
    expect(cache.bypassedStrokes, greaterThan(0));
    cache.retainPages({});
    expect(cache.entryCount, 0);
    expect(cache.sampleCount, 0);
    cache.dispose();
  });
  test('1000x100 point repaint diagnostic', () {
    final objects = List.generate(1000, (i) => stroke(i, points: 100));
    final old = InkRenderCache();
    void oldPass() {
      final r = PictureRecorder();
      final c = Canvas(r);
      old.retainPage('p', objects);
      for (final o in objects) {
        c.save();
        applyObjectTransform(c, o);
        old.paint(c, o, pageId: 'p');
        c.restore();
      }
      r.endRecording().dispose();
    }

    oldPass();
    final baseline = Stopwatch()..start();
    for (var i = 0; i < 5; i++) {
      oldPass();
    }
    baseline.stop();
    print(
      'single-cache warm repaint mean_us=${baseline.elapsedMicroseconds / 5}',
    );
    old.dispose();
    final cache = InkBatchCache();
    pass(cache, objects);
    final sw = Stopwatch()..start();
    for (var i = 0; i < 5; i++) {
      pass(cache, objects);
    }
    sw.stop();
    print(
      'batch warm repaint mean_us=${sw.elapsedMicroseconds / 5} chunks=${cache.entryCount} samples=${cache.sampleCount}',
    );
    expect(cache.recordings, 32);
    cache.dispose();
  });
}

Future<List<int>> render(
  InkBatchCache? cache,
  List<NoteObject> objects,
  double scale,
) async {
  final r = PictureRecorder();
  final canvas = Canvas(r);
  canvas.scale(scale);
  canvas.clipRect(const Rect.fromLTWH(0, 0, 80, 60));
  if (cache == null) {
    for (final o in objects) {
      draw(canvas, o);
    }
  } else {
    cache.paint(canvas, 'p', objects, draw);
  }
  final p = r.endRecording();
  final im = await p.toImage(160, 120);
  final bytes = await im.toByteData();
  final result = bytes!.buffer.asUint8List().toList();
  im.dispose();
  p.dispose();
  return result;
}
