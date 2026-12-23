import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/ink_batch_cache.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/ui/note_painter.dart';
import 'package:lightweight_notes/ui/retained_paper_paint.dart';

import 'retained_paper_paint_test.dart' as fixture;

class _LayerCounter extends NotePainter {
  _LayerCounter({
    required super.page,
    required super.media,
    required super.inkCache,
  });
  bool preparing = false;
  var layerDraws = 0;
  @override
  void prepareInkCache() {
    preparing = true;
    try {
      super.prepareInkCache();
    } finally {
      preparing = false;
    }
  }

  @override
  void paintObject(
    Canvas canvas,
    NoteObject object, {
    bool useInkCache = true,
    bool clipInkToCanvas = false,
    double inkPixelScale = 1,
  }) {
    if (!preparing) layerDraws++;
    canvas.drawRect(
      Rect.fromLTWH(object.position.dx, object.position.dy, 1, 1),
      Paint(),
    );
  }
}

class _RefreshingMedia extends MediaService {
  _RefreshingMedia(super.repository);
  void refresh() => notifyListeners();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'default leaf cap reuses complete parents instead of904 redraws',
    (tester) async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final media = MediaService(repo), cache = InkRenderCache();
      try {
        final objects = [
          for (var i = 0; i < 5000; i++)
            NoteObject(
              id: 's$i',
              type: ObjectType.ink,
              width: 1,
              height: 1,
              position: Offset(10 + i % 70 * 2.0, 10 + i ~/ 70 * 2.0),
              points: [for (var j = 0; j < 8; j++) const InkPoint(0, 0)],
            ),
        ];
        final painter = _LayerCounter(
          page: NotePage(id: 'p', width: 240, height: 240, objects: objects),
          media: media,
          inkCache: cache,
        );
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Align(
              alignment: Alignment.topLeft,
              child: RetainedPaperPaint(painter: painter),
            ),
          ),
        );
        expect(
          objects.every((o) => cache.batches.containsObject('p', o.id)),
          isTrue,
        );
        expect(cache.batches.strokePictureCount, 4096);
        expect(cache.batches.entryCount, lessThanOrEqualTo(128));
        expect(cache.batches.sampleCount, 40000);
        // This is a count-only painter. No material/raster timing is inferred.
        expect(painter.layerDraws, 0);
      } finally {
        await tester.pumpWidget(const SizedBox());
        cache.dispose();
        media.dispose();
        await repo.close();
      }
    },
  );

  test(
    'parent query is atomic,read-only and uses the original recorded frame',
    () async {
      final cache = InkBatchCache(chunkSize: 2, maxChunks: 4);
      addTearDown(cache.dispose);
      final original = [
        for (var i = 0; i < 4; i++)
          NoteObject(
            id: 's$i',
            type: ObjectType.ink,
            position: Offset(4 + i * 4.0, 5 + i * 3.0),
            color: i.isEven ? 0x884422aa : 0x88cc2233,
            points: const [InkPoint(0, 0)],
          ),
      ];
      void draw(Canvas canvas, NoteObject object) => canvas.drawRect(
        Rect.fromLTWH(object.position.dx, object.position.dy, 14, 14),
        Paint()..color = Color(object.color),
      );
      Future<List<int>> pixels(void Function(Canvas) render) async {
        final recorder = ui.PictureRecorder();
        render(Canvas(recorder));
        final picture = recorder.endRecording();
        final image = await picture.toImage(80, 80);
        try {
          return (await image.toByteData())!.buffer.asUint8List().toList();
        } finally {
          image.dispose();
          picture.dispose();
        }
      }

      cache.prepare('p', original, draw);
      final moved = [
        for (final o in original)
          o.copyWith(position: o.position + const Offset(20, 10)),
      ];
      cache.prepare('p', moved, draw);
      final before = (
        cache.entryCount,
        cache.sampleCount,
        cache.strokePictureCount,
        cache.strokeSampleCount,
        cache.hits,
        cache.recordings,
        cache.bypassedStrokes,
      );
      final actual = await pixels(
        (canvas) =>
            expect(cache.paintRecordedRun(canvas, 'p', original), isTrue),
      );
      final expected = await pixels((canvas) {
        for (final o in original) {
          draw(canvas, o);
        }
      });
      expect(actual, expected);
      final changed = [...original];
      changed.last = changed.last.copyWith(color: 0xff113355);
      final empty = await pixels(
        (canvas) =>
            expect(cache.paintRecordedRun(canvas, 'p', changed), isFalse),
      );
      expect(empty.every((v) => v == 0), isTrue);
      final partial = await pixels(
        (canvas) => expect(
          cache.paintRecordedRun(canvas, 'p', original.sublist(1, 3)),
          isFalse,
        ),
      );
      expect(partial.every((v) => v == 0), isTrue);
      expect((
        cache.entryCount,
        cache.sampleCount,
        cache.strokePictureCount,
        cache.strokeSampleCount,
        cache.hits,
        cache.recordings,
        cache.bypassedStrokes,
      ), before);
    },
  );

  for (final kind in [BrushKind.pencil, BrushKind.brush]) {
    testWidgets(
      '$kind parent pixels survive translated metadata and media repaint',
      (tester) async {
        final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
        final media = _RefreshingMedia(repo),
            harness = fixture.PaperHarness(media);
        try {
          final page = NotePage(
            id: 'p',
            width: 320,
            height: 600,
            objects: fixture.strokes(kind, 64),
          );
          await harness.show(tester, page);
          await harness.matches(tester, page);
          final moved = page.copyWith(
            objects: [
              for (final o in page.objects)
                o.copyWith(position: o.position + const Offset(12, 8)),
            ],
          );
          await harness.show(tester, moved);
          final appended = moved.copyWith(
            objects: [
              ...moved.objects,
              fixture
                  .strokes(kind, 1)
                  .single
                  .copyWith(id: 'new', position: const Offset(110, 530)),
            ],
          );
          await harness.show(tester, appended);
          media.refresh();
          await tester.pump();
          await harness.matches(tester, appended);
          await harness.show(tester, page);
          media.refresh();
          await tester.pump();
          await harness.matches(tester, page);
        } finally {
          await tester.pumpWidget(const SizedBox());
          harness.cache.dispose();
          media.dispose();
          await repo.close();
        }
      },
    );
  }
}
