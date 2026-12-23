import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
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

class _TrackingPainter extends NotePainter {
  _TrackingPainter({
    required super.page,
    required super.media,
    required super.inkCache,
    this.countOnly = false,
  });
  final bool countOnly;
  bool preparing = false;
  final prepared = <String>[], rendered = <String>[];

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
    (preparing ? prepared : rendered).add(object.id);
    if (countOnly) {
      canvas.drawRect(
        Rect.fromLTWH(object.position.dx, object.position.dy, 1, 1),
        Paint(),
      );
    } else {
      super.paintObject(
        canvas,
        object,
        useInkCache: useInkCache,
        clipInkToCanvas: clipInkToCanvas,
        inkPixelScale: inkPixelScale,
      );
    }
  }
}

Future<void> _show(
  WidgetTester tester,
  NotePainter painter, {
  GlobalKey? boundary,
}) => tester.pumpWidget(
  Directionality(
    textDirection: TextDirection.ltr,
    child: Align(
      alignment: Alignment.topLeft,
      child: RepaintBoundary(
        key: boundary,
        child: RetainedPaperPaint(painter: painter),
      ),
    ),
  ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('default-budget append never prepares unchanged overflow', (
    tester,
  ) async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    final media = MediaService(repo), cache = InkRenderCache();
    try {
      final objects = [
        // Count admission and repaint work at the real 250000-point limit.
        // Coincident samples keep this a layer test, not a material benchmark.
        for (var i = 0; i < 4000; i++)
          NoteObject(
            id: 's$i',
            type: ObjectType.ink,
            brush: BrushKind.pencil,
            inkVersion: 10,
            width: 1,
            height: 1,
            position: Offset(10 + i % 50 * 3.0, 10 + i ~/ 50 * 2.0),
            points: [for (var j = 0; j < 80; j++) const InkPoint(0, 0)],
          ),
      ];
      final page = NotePage(id: 'p', width: 240, height: 240, objects: objects);
      await _show(
        tester,
        _TrackingPainter(
          page: page,
          media: media,
          inkCache: cache,
          countOnly: true,
        ),
      );
      final before = fixture.runPictures(tester);
      final next = page.copyWith(
        objects: [
          ...objects,
          objects.last.copyWith(id: 'new'),
        ],
      );
      final painter = _TrackingPainter(
        page: next,
        media: media,
        inkCache: cache,
        countOnly: true,
      );
      await _show(tester, painter);
      final after = fixture.runPictures(tester);
      for (final entry in before.entries) {
        expect(after[entry.key], same(entry.value));
      }
      expect(before.length, 125);
      expect(painter.prepared, ['new']);
      expect(painter.rendered, isEmpty);
      expect(cache.batches.maxSamples, 250000);
      expect(cache.batches.sampleCount, lessThanOrEqualTo(250000));
      expect(cache.batches.entryCount, lessThanOrEqualTo(128));
      expect(cache.batches.strokePictureCount, lessThanOrEqualTo(4096));
    } finally {
      await tester.pumpWidget(const SizedBox());
      cache.dispose();
      media.dispose();
      await repo.close();
    }
  });

  for (final kind in [BrushKind.pencil, BrushKind.brush]) {
    testWidgets('uncacheable $kind still paints complete paper once', (
      tester,
    ) async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final media = MediaService(repo), cache = InkRenderCache(capacity: 0);
      final boundary = GlobalKey();
      try {
        final page = NotePage(
          id: 'uncached',
          width: 320,
          height: 240,
          objects: fixture.strokes(kind, 24),
        );
        final painter = _TrackingPainter(
          page: page,
          media: media,
          inkCache: cache,
        );
        await _show(tester, painter, boundary: boundary);
        expect(painter.prepared, isEmpty);
        expect(painter.rendered.length, 24);
        final equal = await tester.runAsync(() async {
          final actual =
              await (boundary.currentContext!.findRenderObject()!
                      as RenderRepaintBoundary)
                  .toImage();
          final recorder = ui.PictureRecorder();
          NotePainter(
            page: page,
            media: media,
          ).paint(Canvas(recorder), page.size);
          final picture = recorder.endRecording();
          final expected = await picture.toImage(320, 240);
          try {
            final a = (await actual.toByteData())!.buffer.asUint8List();
            final b = (await expected.toByteData())!.buffer.asUint8List();
            return listEquals(a, b);
          } finally {
            actual.dispose();
            expected.dispose();
            picture.dispose();
          }
        });
        expect(equal, isTrue);
        expect(cache.batches.entryCount, 0);
        expect(cache.batches.strokePictureCount, 0);
      } finally {
        await tester.pumpWidget(const SizedBox());
        cache.dispose();
        media.dispose();
        await repo.close();
      }
    });
  }

  test(
    'prepare retains admitted parents without leaves and cleans failed work',
    () {
      final cache = InkBatchCache(chunkSize: 1, maxChunks: 2, maxSamples: 1);
      addTearDown(cache.dispose);
      final objects = [
        for (final id in ['a', 'b']) NoteObject(id: id, type: ObjectType.ink),
        NoteObject(id: 'text', type: ObjectType.text),
      ];
      final recorded = <String>[];
      void draw(Canvas canvas, NoteObject object) {
        recorded.add(object.id);
        canvas.drawRect(const Rect.fromLTWH(0, 0, 1, 1), Paint());
      }

      expect(
        () => cache.prepare('p', objects, (_, _) => throw StateError('draw')),
        throwsStateError,
      );
      expect(cache.entryCount, 0);
      expect(cache.strokePictureCount, 0);
      cache.prepare('p', objects, draw);
      expect(recorded, ['a', 'b']);
      expect(cache.entryCount, 2);
      expect(cache.strokePictureCount, 1);
      expect(cache.hasStrokePicture('p', 'b'), isFalse);
      recorded.clear();
      final recorder = ui.PictureRecorder();
      cache.paint(Canvas(recorder), 'p', objects, draw);
      recorder.endRecording().dispose();
      expect(recorded, ['text']);
    },
  );
}
