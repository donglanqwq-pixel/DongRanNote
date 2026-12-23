import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/paper_appearance.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/ui/note_painter.dart';
import 'package:lightweight_notes/ui/retained_paper_paint.dart';
import 'package:lightweight_notes/ui/ink_raster_cache.dart';

List<NoteObject> strokes(BrushKind kind, int count, {double width = 3}) => [
  for (var i = 0; i < count; i++)
    createInkStroke(
      [
        for (var p = 0; p < 12; p++)
          InkPoint(
            p * 1.6,
            math.sin(p * .4) * 4,
            pressure: .3 + p % 5 * .1,
            tilt: .8,
            orientation: p * .03,
            time: p * .01,
          ),
      ],
      BrushPreset(
        kind: kind,
        inkVersion: 10,
        width: width,
        opacity: .45,
        color: i.isEven ? 0xffcc3344 : 0xff3344cc,
      ),
      id: '$i',
    ).copyWith(position: Offset(25 + i % 6 * 43.0, 35 + i ~/ 6 * 43.0)),
];

Map<Key, ui.Picture> runPictures(WidgetTester tester) => {
  for (final element
      in find
          .byWidgetPredicate(
            (w) =>
                w is Positioned &&
                w.key is ValueKey &&
                (w.key as ValueKey).value is (String, (String, String, int)) &&
                ((w.key as ValueKey).value as (String, (String, String, int)))
                        .$1 ==
                    'paper-run',
          )
          .evaluate())
    element.widget.key!:
        ((tester
                    .renderObject<RenderRepaintBoundary>(
                      find
                          .descendant(
                            of: find.byWidget(element.widget),
                            matching: find.byType(RepaintBoundary),
                          )
                          .first,
                    )
                    .debugLayer!
                    .firstChild!
                as PictureLayer)
            .picture!),
};

Map<Key, int?> runRasterGenerations(WidgetTester tester) => {
  for (final element
      in find
          .byWidgetPredicate(
            (w) =>
                w is Positioned &&
                w.key is ValueKey &&
                (w.key as ValueKey).value is (String, (String, String, int)) &&
                ((w.key as ValueKey).value as (String, (String, String, int)))
                        .$1 ==
                    'paper-run',
          )
          .evaluate())
    element.widget.key!:
        (tester
                        .widget<CustomPaint>(
                          find
                              .descendant(
                                of: find.byWidget(element.widget),
                                matching: find.byType(CustomPaint),
                              )
                              .first,
                        )
                        .painter
                    as dynamic)
                .run
                .lastRasterGeneration
            as int?,
};

class PaperHarness {
  PaperHarness(this.media);
  final MediaService media;
  final cache = InkRenderCache();
  final boundary = GlobalKey();

  Future<void> show(
    WidgetTester tester,
    NotePage page, {
    int maxRuns = 128,
    int chunkSize = 32,
    Rect? viewport,
    Rect? rasterViewport,
    bool refineDuringMotion = false,
    PaperRenderOptions appearance = const PaperRenderOptions(),
    InkRasterCache? rasterCache,
    double pixelScale = 1,
    double rotation = 0,
    int pdfPixels = 1600,
    bool canRasterize = true,
    bool allowReplacementRaster = false,
  }) async {
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Align(
          alignment: Alignment.topLeft,
          child: RepaintBoundary(
            key: boundary,
            child: RetainedPaperPaint(
              maxRuns: maxRuns,
              chunkSize: chunkSize,
              rasterCache: rasterCache,
              rasterViewport: rasterViewport,
              refineDuringMotion: refineDuringMotion,
              pixelScale: pixelScale,
              rotation: rotation,
              canRasterize: canRasterize,
              allowReplacementRaster: allowReplacementRaster,
              painter: NotePainter(
                page: page,
                media: media,
                inkCache: cache,
                inkViewport: viewport,
                appearance: appearance,
                pdfPixels: pdfPixels,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<List<int>> pixels(WidgetTester tester) async =>
      (await tester.runAsync(() async {
        final image =
            await (boundary.currentContext!.findRenderObject()!
                    as RenderRepaintBoundary)
                .toImage();
        try {
          return (await image.toByteData())!.buffer.asUint8List().toList();
        } finally {
          image.dispose();
        }
      }))!;

  Future<void> matches(
    WidgetTester tester,
    NotePage page, {
    PaperRenderOptions appearance = const PaperRenderOptions(),
    int tolerance = 0,
  }) async {
    final actual = await pixels(tester);
    final expected = (await tester.runAsync(() async {
      final recorder = ui.PictureRecorder();
      NotePainter(
        page: page,
        media: media,
        appearance: appearance,
      ).paint(Canvas(recorder), page.size);
      final picture = recorder.endRecording();
      final image = await picture.toImage(
        page.width.toInt(),
        page.height.toInt(),
      );
      try {
        return (await image.toByteData())!.buffer.asUint8List().toList();
      } finally {
        image.dispose();
        picture.dispose();
      }
    }))!;
    expect(actual.length, expected.length);
    var maximum = 0, different = 0;
    for (var i = 0; i < actual.length; i++) {
      final delta = (actual[i] - expected[i]).abs();
      maximum = math.max(maximum, delta);
      if (delta != 0) different++;
    }
    expect(
      maximum,
      lessThanOrEqualTo(tolerance),
      reason: '$different differing channels, maximum delta $maximum',
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late LibraryRepository repo;
  late PaperHarness h;
  setUp(() async {
    repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    h = PaperHarness(MediaService(repo));
  });
  tearDown(() async {
    h.cache.dispose();
    h.media.dispose();
    await repo.close();
  });

  for (final kind in [BrushKind.pencil, BrushKind.brush]) {
    for (final count in [12, 24]) {
      for (final mixed in [false, true]) {
        testWidgets('$kind $count strokes retain run pictures mixed=$mixed', (
          tester,
        ) async {
          tester.view.physicalSize = const Size(320, 240);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          final page = NotePage(
            id: 'page',
            width: 320,
            height: 240,
            objects: strokes(kind, count),
          );
          await h.show(tester, page);
          final coldRecordings = h.cache.batches.recordings;
          expect(h.cache.batches.strokePictureCount, count);
          late NotePage moved;
          Map<Key, ui.Picture>? previous;
          for (var frame = 1; frame <= 5; frame++) {
            moved = page.copyWith(
              objects: [
                for (var i = 0; i < count; i++)
                  !mixed || i.isEven
                      ? page.objects[i].copyWith(
                          position:
                              page.objects[i].position +
                              Offset(frame * 2.0, frame.toDouble()),
                        )
                      : page.objects[i],
              ],
            );
            await h.show(tester, moved);
            final next = runPictures(tester);
            expect(next.length, mixed ? count : 1);
            if (previous != null) {
              expect(next.keys, previous.keys);
              for (final key in next.keys) {
                expect(next[key], same(previous[key]));
              }
            }
            previous = next;
          }
          expect(h.cache.batches.recordings, coldRecordings);
          await h.matches(tester, moved);
          await tester.pumpWidget(const SizedBox());
        }, timeout: const Timeout(Duration(minutes: 2)));
      }
    }
  }

  testWidgets(
    'interleaved objects, paper appearance, edits, clipping and bounded packing',
    (tester) async {
      tester.view.physicalSize = const Size(320, 240);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final ink = strokes(BrushKind.brush, 12, width: 9);
      final page = NotePage(
        id: 'mixed',
        width: 320,
        height: 240,
        objects: [
          ...ink.take(4),
          NoteObject(
            id: 'shape',
            type: ObjectType.shape,
            shape: ShapeKind.ellipse,
            position: const Offset(20, 30),
            width: 80,
            height: 50,
            color: 0xff7755bb,
            fillColor: 0xffdd7788,
            opacity: .4,
            strokeWidth: 5,
          ),
          ...ink.skip(4).take(4),
          NoteObject(
            id: 'text',
            type: ObjectType.text,
            text: 'NOTE',
            position: const Offset(45, 68),
            width: 80,
            height: 35,
            fontSize: 18,
          ),
          NoteObject(
            id: 'image',
            type: ObjectType.image,
            position: const Offset(80, 30),
            width: 60,
            height: 60,
            opacity: .5,
          ),
          ...ink.skip(8),
        ],
      );
      final variants = <NotePage>[
        page,
        page.copyWith(
          objects: [
            for (final o in page.objects)
              o.copyWith(position: o.position + const Offset(3, 2)),
          ],
        ),
        page.copyWith(objects: page.objects.reversed.toList()),
        page.copyWith(
          objects: [
            for (final o in page.objects)
              o.id == '0'
                  ? o.copyWith(
                      color: 0xff5533cc,
                      opacity: .8,
                      strokeWidth: 5,
                      rotation: .4,
                      scaleX: -1.3,
                      scaleY: .8,
                    )
                  : o,
          ],
        ),
        page.copyWith(
          objects: [
            for (final o in page.objects)
              o.id == '1'
                  ? o.copyWith(
                      points: [const InkPoint(-8, 3), const InkPoint(35, -12)],
                    )
                  : o,
          ],
        ),
        page.copyWith(objects: page.objects.skip(3).toList()),
        page.copyWith(
          objects: [
            for (final o in page.objects)
              o.copyWith(position: o.position - const Offset(45, 35)),
          ],
        ),
        page,
      ];
      for (final current in variants) {
        await h.show(tester, current, maxRuns: 4, chunkSize: 2);
        expect(runPictures(tester).length, lessThanOrEqualTo(4));
        await h.matches(tester, current);
      }
      const dark = PaperRenderOptions(
        theme: PaperTheme.dark,
        adaptInkLightness: true,
      );
      await h.show(tester, page, appearance: dark);
      await h.matches(tester, page, appearance: dark);
      await h.show(tester, page);
      await h.matches(tester, page);
      await tester.pumpWidget(const SizedBox());
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );

  testWidgets(
    'viewport revisits reuse budget and reveal previously hidden ink',
    (tester) async {
      tester.view.physicalSize = const Size(320, 240);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final page = NotePage(
        id: 'viewport',
        width: 320,
        height: 240,
        objects: strokes(BrushKind.pencil, 24),
      );
      for (final viewport in [
        const Rect.fromLTWH(0, 0, 140, 240),
        const Rect.fromLTWH(140, 0, 180, 240),
        const Rect.fromLTWH(0, 0, 320, 240),
      ]) {
        await h.show(tester, page, viewport: viewport, maxRuns: 3);
        expect(runPictures(tester).length, lessThanOrEqualTo(3));
      }
      await h.matches(tester, page);
      expect(h.cache.batches.strokePictureCount, lessThanOrEqualTo(4096));
      await tester.pumpWidget(const SizedBox());
    },
  );
}
