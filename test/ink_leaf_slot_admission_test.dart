import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/ink_batch_cache.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/ui/note_painter.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('default leaf handle overflow keeps secondary material across mixed motion', () async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    final media = MediaService(repo), cache = InkRenderCache();
    addTearDown(repo.close);
    addTearDown(media.dispose);
    addTearDown(cache.dispose);
    // Independent coincident samples isolate admission work. Actual curved,
    // translucent v4/v10 materials are checked in ink_leaf_slot_material_test.
    final original = NotePage(
      id: 'page',
      objects: [
        for (var i = 0; i < 5000; i++)
          NoteObject(
            id: '$i',
            type: ObjectType.ink,
            brush: BrushKind.pencil,
            inkVersion: 4,
            strokeWidth: 3,
            position: Offset(i % 70 * 7.0, i ~/ 70 * 8.0),
            points: [
              for (var p = 0; p < 8; p++)
                InkPoint(0, 0, pressure: .4, tilt: .7),
            ],
          ),
      ],
    );
    void paint(NotePage page) {
      final recorder = PictureRecorder();
      NotePainter(
        page: page,
        media: media,
        inkCache: cache,
      ).paint(Canvas(recorder), page.size);
      recorder.endRecording().dispose();
    }

    paint(original);
    expect(cache.entryCount, 512);
    for (var frame = 1; frame <= 3; frame++) {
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
      final hits = cache.hits, misses = cache.misses;
      paint(page);
      expect(cache.hits - hits, 512);
      expect(cache.misses - misses, 384);
      expect(cache.entryCount, 512);
      expect(cache.batches.entryCount, 128);
      expect(cache.batches.sampleCount, 40000);
      expect(cache.batches.strokePictureCount, 4096);
      expect(cache.batches.strokeSampleCount, 32768);
      expect(
        page.objects.every((o) => cache.batches.containsObject(page.id, o.id)),
        isTrue,
      );
    }
    cache.retainPages({});
    expect(cache.entryCount, 0);
    expect(cache.batches.entryCount, 0);
    expect(cache.batches.strokePictureCount, 0);
  });

  test('leaf overflow preserves direct callback contract and recovers from callback failure', () {
    final cache = InkBatchCache(maxChunks: 2, chunkSize: 1);
    addTearDown(cache.dispose);
    final objects = [
      for (var i = 0; i < 3; i++)
        NoteObject(
          id: '$i',
          type: ObjectType.ink,
          points: [InkPoint(0, 0), InkPoint(1, 1)],
        ),
    ];
    void paint(
      List<NoteObject> objects, {
      void Function(Canvas, NoteObject)? fallback,
    }) {
      final recorder = PictureRecorder();
      try {
        cache.paint(
          Canvas(recorder),
          'page',
          objects,
          (_, _) {},
          drawUncached: fallback,
        );
      } finally {
        recorder.endRecording().dispose();
      }
    }

    // Two admitted leaves fill the handle pool. Append folds the new member
    // into a parent while its individual picture cannot be recorded.
    paint(objects.take(2).toList());
    expect(
      () => paint(objects, fallback: (_, _) => throw StateError('synthetic')),
      throwsStateError,
    );
    paint(objects);
    expect(cache.containsObject('page', '2'), isTrue);
    expect(cache.hasStrokePicture('page', '2'), isFalse);
    expect(cache.strokePictureCount, 2);
    cache.retainPages({});
    expect(cache.strokePictureCount, 0);
  });
}
