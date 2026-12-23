import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/ui/note_painter.dart';

// Coincident samples keep the budget/membership fixture cheap. Nontrivial
// curves, translucency and transforms are exercised in ink_overflow_material_test.
List<NoteObject> objects(int count) => [
  for (var i = 0; i < count; i++)
    NoteObject(
      id: '$i',
      type: ObjectType.ink,
      brush: BrushKind.pencil,
      inkVersion: 4,
      strokeWidth: 3,
      position: Offset(i % 70 * 7.0, i ~/ 70 * 8.0),
      points: [
        for (var p = 0; p < 80; p++) InkPoint(0, 0, pressure: .4, tilt: .7),
      ],
    ),
];
void paint(
  NotePage page,
  MediaService media,
  InkRenderCache cache, {
  Rect? viewport,
}) {
  final recorder = PictureRecorder();
  NotePainter(
    page: page,
    media: media,
    inkCache: cache,
    inkViewport: viewport,
  ).paint(Canvas(recorder), page.size);
  recorder.endRecording().dispose();
}

void budget(InkRenderCache cache) {
  expect(cache.entryCount, lessThanOrEqualTo(512));
  expect(cache.batches.entryCount, lessThanOrEqualTo(128));
  expect(cache.batches.sampleCount, lessThanOrEqualTo(250000));
  expect(cache.batches.strokePictureCount, lessThanOrEqualTo(4096));
  expect(cache.batches.strokeSampleCount, lessThanOrEqualTo(250000));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'shared templates can replace ordinary entries without scanning eviction',
    () {
      final cache = InkRenderCache(capacity: 2);
      addTearDown(cache.dispose);
      final originals = objects(2);
      void local(NoteObject object, {bool shared = false}) {
        final recorder = PictureRecorder();
        cache.paint(Canvas(recorder), object, shareGeometry: shared);
        recorder.endRecording().dispose();
      }

      local(originals[0]);
      local(originals[1]);
      final template = originals[0].copyWith(id: 'copy');
      local(template, shared: true);
      local(template.copyWith(id: 'second-copy'), shared: true);
      expect(cache.hits, 1);
      local(template.copyWith(color: 0xffbb2244), shared: true);
      final bypasses = cache.bypasses;
      local(template.copyWith(color: 0xff2244bb), shared: true);
      expect(
        cache.bypasses,
        bypasses + 1,
        reason: 'shared templates do not evict one another',
      );
      final hits = cache.hits;
      local(template.copyWith(id: 'last-copy'), shared: true);
      expect(cache.hits, hits + 1);
      expect(cache.entryCount, 2);
    },
  );
  test(
    'copies added after an ordinary overflow cache is full reuse a template',
    () async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final media = MediaService(repo), cache = InkRenderCache();
      addTearDown(repo.close);
      addTearDown(media.dispose);
      addTearDown(cache.dispose);
      final base = NotePage(id: 'page', objects: objects(5000));
      paint(base, media, cache);
      expect(cache.entryCount, 512);
      final initialOverflow = cache.batches.bypassedStrokes;
      final copies = base.copyWith(
        objects: [
          ...base.objects,
          for (var i = 0; i < 1000; i++)
            base.objects.first.copyWith(
              id: 'copy-$i',
              position: Offset(i % 70 * 7.0, i ~/ 70 * 8.0),
            ),
        ],
      );
      for (var frame = 0; frame < 2; frame++) {
        final hits = cache.hits, misses = cache.misses;
        paint(copies, media, cache);
        expect(cache.hits - hits, greaterThanOrEqualTo(1000));
        expect(
          cache.misses - misses,
          lessThan(initialOverflow),
          reason: 'new copies must not all regenerate material',
        );
        budget(cache);
      }
    },
  );
  test(
    'default cache retains inherited material through oversized mixed motion',
    () async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final media = MediaService(repo), cache = InkRenderCache();
      addTearDown(repo.close);
      addTearDown(media.dispose);
      addTearDown(cache.dispose);
      final original = NotePage(id: 'page', objects: objects(5000));
      paint(original, media, cache);
      expect(cache.entryCount, 512);
      for (var frame = 0; frame < 4; frame++) {
        final page = original.copyWith(
          objects: [
            for (var i = 0; i < original.objects.length; i++)
              i % 16 < 8
                  ? original.objects[i].copyWith(
                      position:
                          original.objects[i].position +
                          Offset(frame * 2.0, frame.toDouble()),
                    )
                  : original.objects[i],
          ],
        );
        final misses = cache.misses, hits = cache.hits;
        paint(page, media, cache);
        budget(cache);
        expect(
          cache.hits - hits,
          512,
          reason: 'overflow must reuse the existing local material cache',
        );
        expect(
          cache.misses - misses,
          1376,
          reason: 'mixed splitting must not discard already admitted material',
        );
        expect(cache.batches.sampleCount, 248960);
        expect(
          page.objects
              .where((o) => cache.batches.containsObject(page.id, o.id))
              .length,
          3112,
        );
      }
    },
  );
  test('dense viewport pan releases offscreen parents and repurposes local slots', () async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    final media = MediaService(repo), cache = InkRenderCache();
    addTearDown(repo.close);
    addTearDown(media.dispose);
    addTearDown(cache.dispose);
    final page = NotePage(id: 'page', height: 1400, objects: objects(10000));
    for (final top in [0.0, 300.0]) {
      final view = Rect.fromLTWH(0, top, 595, 650);
      paint(page, media, cache, viewport: view);
      final hits = cache.hits;
      paint(page, media, cache, viewport: view);
      budget(cache);
      expect(
        cache.hits - hits,
        512,
        reason:
            'the new viewport must not inherit occupied, redundant local slots',
      );
      expect(cache.batches.sampleCount, greaterThan(240000));
      // Each viewport has more ink than the budget. Admission pressure should
      // release every fully offscreen group, rather than preserve one giant prefix.
      final retained = page.objects.where(
        (o) => cache.batches.containsObject(page.id, o.id),
      );
      expect(
        retained.every((object) => inkPaintBounds(object).overlaps(view)),
        isTrue,
      );
    }
  });
}
