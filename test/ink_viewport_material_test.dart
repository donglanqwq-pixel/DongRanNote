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
  test(
    'every material and version survives viewport admission at full tilt',
    () async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final media = MediaService(repo);
      addTearDown(repo.close);
      addTearDown(media.dispose);
      for (final kind in BrushKind.values) {
        for (final version in [1, 2, 3, 4]) {
          final cache = InkRenderCache();
          final page = NotePage(
            id: 'page',
            width: 160,
            height: 600,
            objects: [
              for (var i = 0; i < 32; i++)
                createInkStroke(
                  [
                    for (var j = 0; j < 5; j++)
                      InkPoint(
                        30 + j * 18,
                        i * 17 + j % 2 * 9.0,
                        pressure: .1 + j * .2,
                        tilt: 1.57,
                        orientation: j * .6,
                        time: j / 100,
                      ),
                  ],
                  BrushPreset(
                    kind: kind,
                    width: 12,
                    opacity: .6,
                    inkVersion: version,
                  ),
                  id: 'ink-$i',
                ),
            ],
          );
          Future<List<int>> render(Rect view, {required bool cached}) async {
            final recorder = PictureRecorder();
            final canvas = Canvas(recorder)
              ..translate(-view.left, -view.top)
              ..clipRect(view);
            NotePainter(
              page: page,
              media: media,
              inkCache: cached ? cache : null,
              inkViewport: cached ? view.inflate(2) : null,
            ).paint(canvas, page.size);
            final picture = recorder.endRecording();
            final image = await picture.toImage(
              view.width.ceil(),
              view.height.ceil(),
            );
            final pixels = (await image.toByteData())!.buffer
                .asUint8List()
                .toList();
            image.dispose();
            picture.dispose();
            return pixels;
          }

          for (final y in [0.0, 185.0, 420.0]) {
            final view = Rect.fromLTWH(0, y, 160, 100);
            expect(
              await render(view, cached: true),
              await render(view, cached: false),
              reason: '$kind v$version at $y',
            );
          }
          cache.dispose();
        }
      }
    },
  );
  test('viewport releases offscreen budget instead of rebuilding visible ink forever', () {
    final cache = InkBatchCache(chunkSize: 1, maxChunks: 2, maxSamples: 8);
    addTearDown(cache.dispose);
    final objects = [
      for (var i = 0; i < 6; i++)
        createInkStroke(
          [InkPoint(0, i * 10.0), InkPoint(5, i * 10.0)],
          const BrushPreset(),
          id: '$i',
        ),
    ];
    var draws = 0;
    void render(double top) {
      final recorder = PictureRecorder();
      cache.paint(Canvas(recorder), 'page', objects, (c, o) {
        draws++;
        paintInk(c, o);
      }, mayPaintInk: (o) => o.position.dy >= top && o.position.dy < top + 20);
      recorder.endRecording().dispose();
    }

    render(0);
    expect(draws, 2);
    render(40);
    expect(draws, 4);
    render(40);
    expect(draws, 4);
    expect(cache.entryCount, 2);
    expect(cache.sampleCount, 4);
  });
}
