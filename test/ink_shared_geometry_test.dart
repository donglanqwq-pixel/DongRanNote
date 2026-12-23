import 'dart:ui';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/ui/note_painter.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final kind in [BrushKind.pencil, BrushKind.brush]) {
    test(
      '$kind dark paper retains adapted shared material and releases old themes',
      () async {
        final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
        final media = MediaService(repo);
        final cache = InkRenderCache();
        addTearDown(repo.close);
        addTearDown(media.dispose);
        addTearDown(cache.dispose);
        final original = createInkStroke(
          [
            for (var i = 0; i < 80; i++)
              InkPoint(
                i / 4,
                i % 4 * 2.0,
                pressure: .4,
                tilt: .7,
                time: i / 100,
              ),
          ],
          BrushPreset(kind: kind, color: 0xff111111, width: 4),
          id: 'source',
        );
        final dark = NotePage(
          id: 'page',
          background: const PageBackground(theme: PaperTheme.dark),
          objects: [
            for (var i = 0; i < 5000; i++)
              original.copyWith(
                id: 'copy-$i',
                position: Offset(i % 60 * 8.0, i ~/ 60 * 8.0),
              ),
          ],
        );
        void render(NotePage page) {
          final recorder = PictureRecorder();
          NotePainter(
            page: page,
            media: media,
            inkCache: cache,
          ).paint(Canvas(recorder), page.size);
          recorder.endRecording().dispose();
        }

        render(dark);
        render(dark);
        expect(cache.misses, 1);
        final light = dark.copyWith(
          background: const PageBackground(theme: PaperTheme.light),
        );
        render(light);
        render(light);
        expect(cache.misses, 2);
        expect(cache.entryCount, 1);
        render(dark);
        render(dark);
        expect(cache.misses, 3);
        expect(cache.entryCount, 1);
      },
    );
  }
  test('sharing respects capacity and does not evict the warm template', () {
    final cache = InkRenderCache(capacity: 1);
    addTearDown(cache.dispose);
    final original = createInkStroke(
      const [InkPoint(0, 0), InkPoint(10, 10)],
      const BrushPreset(),
      id: 'source',
    );
    void paint(NoteObject object) {
      final recorder = PictureRecorder();
      cache.paint(Canvas(recorder), object, shareGeometry: true);
      recorder.endRecording().dispose();
    }

    paint(original);
    paint(original.copyWith(id: 'other', color: 0xffcc2244));
    expect(cache.entryCount, 1);
    expect(cache.bypasses, 1);
    paint(original.copyWith(id: 'clone'));
    expect(cache.hits, 1);
  });
  test(
    'shared samples retain appearance variants and release with page lifetime',
    () {
      final cache = InkRenderCache(capacity: 2);
      addTearDown(cache.dispose);
      final original = createInkStroke(
        const [InkPoint(0, 0), InkPoint(10, 10)],
        const BrushPreset(),
        id: 'source',
      );
      final clone = original.copyWith(
        id: 'clone',
        position: const Offset(30, 40),
      );
      void paint(NoteObject object, String page) {
        final recorder = PictureRecorder();
        cache.paint(
          Canvas(recorder),
          object,
          pageId: page,
          shareGeometry: true,
        );
        recorder.endRecording().dispose();
      }

      paint(original, 'a');
      paint(clone, 'b');
      expect(cache.entryCount, 1);
      expect(cache.misses, 1);
      expect(cache.hits, 1);
      cache.retainPages({'b'});
      expect(cache.entryCount, 1);
      cache.retainPage('b', [clone]);
      expect(cache.entryCount, 1);
      final recolored = clone.copyWith(color: 0xffcc2244);
      paint(recolored, 'b');
      expect(cache.entryCount, 2);
      paint(clone, 'b');
      paint(recolored, 'b');
      expect(cache.misses, 2);
      cache.retainPage('b', [recolored]);
      expect(cache.entryCount, 1);
      cache.retainPages({});
      expect(cache.entryCount, 0);
    },
  );
  test('copied dense page reuses material beyond the default sample budget', () async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    final media = MediaService(repo);
    final cache = InkRenderCache();
    addTearDown(repo.close);
    addTearDown(media.dispose);
    addTearDown(cache.dispose);
    final original = createInkStroke(
      [
        for (var i = 0; i < 80; i++)
          InkPoint(i / 4, i % 4 * 2.0, pressure: .4, tilt: .7, time: i / 100),
      ],
      const BrushPreset(kind: BrushKind.pencil, width: 4),
      id: 'source',
    );
    final page = NotePage(
      id: 'page',
      objects: [
        for (var i = 0; i < 5000; i++)
          original.copyWith(
            id: 'copy-$i',
            position: Offset(i % 60 * 8.0, i ~/ 60 * 8.0),
          ),
      ],
    );
    void render() {
      final recorder = PictureRecorder();
      NotePainter(
        page: page,
        media: media,
        inkCache: cache,
      ).paint(Canvas(recorder), page.size);
      recorder.endRecording().dispose();
    }

    render();
    expect(cache.misses, 1);
    expect(cache.entryCount, 1);
    expect(cache.batches.maxSamples, 250000);
    expect(cache.batches.sampleCount, lessThanOrEqualTo(250000));
    final firstBypass = cache.batches.bypassedStrokes;
    expect(firstBypass, greaterThan(0));
    render();
    expect(cache.misses, 1);
    print(
      'default_budget_copies=5000 points_each=80 uncached_objects_per_frame=${cache.batches.bypassedStrokes - firstBypass} material_builds_total=${cache.misses}',
    );
  });
  for (final kind in BrushKind.values) {
    for (final version in [1, 2, 3, 4]) {
      test(
        '$kind v$version copies reuse geometry and preserve translucent layered pixels',
        () async {
          final repo = await LibraryRepository.open(
            store: MemoryKeyValueStore(),
          );
          final media = MediaService(repo);
          final cache = InkRenderCache();
          addTearDown(repo.close);
          addTearDown(media.dispose);
          addTearDown(cache.dispose);
          final original = createInkStroke(
            [
              for (var i = 0; i < 8; i++)
                InkPoint(
                  i * 5.0,
                  i % 3 * 7.0,
                  pressure: .15 + i / 10,
                  tilt: .9,
                  orientation: i / 5,
                  time: i / 100,
                ),
            ],
            BrushPreset(kind: kind, width: 5, opacity: .4, inkVersion: version),
            id: 'source',
          );
          final page = NotePage(
            id: 'page',
            width: 150,
            height: 150,
            objects: [
              for (var i = 0; i < 48; i++)
                original.copyWith(
                  id: 'copy-$i',
                  position: Offset(50 + i % 8 * 4.0, 20 + i ~/ 8 * 7.0),
                  rotation: i * .07,
                  scaleX: i.isEven ? -1 : .8,
                  color: i.isEven ? 0xff3344cc : 0xffbb2244,
                ),
            ],
          );
          Future<List<int>> render(NotePage page, bool cached) async {
            final recorder = PictureRecorder();
            NotePainter(
              page: page,
              media: media,
              inkCache: cached ? cache : null,
            ).paint(Canvas(recorder), page.size);
            final picture = recorder.endRecording();
            final image = await picture.toImage(150, 150);
            final data = (await image.toByteData())!;
            final bytes = data.buffer.asUint8List().toList();
            if (cached &&
                version == 4 &&
                (kind == BrushKind.pencil || kind == BrushKind.brush)) {
              final bitmap = img.Image.fromBytes(
                width: 150,
                height: 150,
                bytes: data.buffer,
                numChannels: 4,
                order: img.ChannelOrder.rgba,
              );
              final file = File(
                'artifacts/reports/verification/ink-motion-20261123/shared-copies-${kind.name}.jpg',
              );
              await file.parent.create(recursive: true);
              await file.writeAsBytes(img.encodeJpg(bitmap, quality: 84));
            }
            image.dispose();
            picture.dispose();
            return bytes;
          }

          expect(await render(page, true), await render(page, false));
          expect(cache.misses, 2);
          expect(cache.entryCount, 2);
          final moved = page.copyWith(
            objects: [
              for (final object in page.objects)
                object.copyWith(position: object.position + const Offset(2, 3)),
            ],
          );
          expect(await render(moved, true), await render(moved, false));
          expect(cache.misses, 2);
          cache.batches.clear();
          expect(await render(moved, true), await render(moved, false));
          expect(cache.misses, 2);
        },
      );
    }
  }
}
