import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/core/ink.dart' as ink;
import 'package:lightweight_notes/ui/note_painter.dart' as painter;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final kind in [BrushKind.pencil, BrushKind.brush]) {
    for (final version in [4, 10]) {
      test(
        '$kind v$version leaf overflow preserves pixels and material through lifecycle',
        () async {
          final repo = await LibraryRepository.open(
            store: MemoryKeyValueStore(),
          );
          final media = MediaService(repo);
          final cache = ink.InkRenderCache(capacity: 2);
          addTearDown(repo.close);
          addTearDown(media.dispose);
          addTearDown(cache.dispose);
          final original = NotePage(
            id: 'page',
            width: 384,
            height: 384,
            objects: [
              for (var i = 0; i < cache.batches.maxStrokePictures; i++)
                NoteObject(
                  id: 'filler-$i',
                  type: ObjectType.ink,
                  brush: BrushKind.ballpoint,
                  opacity: 0,
                  points: [InkPoint(0, 0), InkPoint(1, 1)],
                ),
              for (var i = 0; i < 6; i++)
                ink
                    .createInkStroke(
                      [
                        for (var p = 0; p < 8; p++)
                          InkPoint(
                            p * 3.0,
                            p % 3 * 3.0,
                            pressure: .2 + p * .08,
                            tilt: .8,
                            orientation: p * .03,
                            time: p * .01,
                          ),
                      ],
                      BrushPreset(
                        kind: kind,
                        inkVersion: version,
                        width: 1.8,
                        opacity: .43,
                        color: i.isEven ? 0xffcc2244 : 0xff2244cc,
                      ),
                      id: '$i',
                    )
                    .copyWith(
                      position: Offset(100 + i % 8 * 15.0, 100 + i ~/ 8 * 15.0),
                      rotation: i * .03,
                      scaleX: i.isEven ? -1 : 1,
                    ),
            ],
          );
          final page = original;
          final firstMaterial = cache.batches.maxStrokePictures;
          Future<List<int>> render(
            NotePage page,
            bool cached, {
            Rect? viewport,
            bool evidence = false,
          }) async {
            final recorder = PictureRecorder();
            final c = Canvas(recorder);
            if (viewport != null) c.clipRect(viewport);
            painter.NotePainter(
              page: page,
              media: media,
              inkCache: cached ? cache : null,
              inkViewport: viewport,
            ).paint(c, page.size);
            final picture = recorder.endRecording(),
                image = await picture.toImage(384, 384);
            final data = (await image.toByteData())!,
                pixels = data.buffer.asUint8List().toList();
            if (evidence) {
              final bitmap = img.Image.fromBytes(
                width: 384,
                height: 384,
                bytes: data.buffer,
                numChannels: 4,
                order: img.ChannelOrder.rgba,
              );
              final outputFile = File(
                'artifacts/reports/verification/leaf-slot-motion-20261123/leaf-${kind.name}-v$version.jpg',
              );
              await outputFile.parent.create(recursive: true);
              await outputFile.writeAsBytes(img.encodeJpg(bitmap, quality: 84));
            }
            image.dispose();
            picture.dispose();
            return pixels;
          }

          Future<void> check(
            NotePage page, {
            Rect? viewport,
            bool evidence = false,
          }) async {
            expect(
              await render(page, true, viewport: viewport, evidence: evidence),
              await render(page, false, viewport: viewport),
            );
            expect(cache.entryCount, lessThanOrEqualTo(2));
            expect(cache.batches.sampleCount, lessThanOrEqualTo(250000));
            expect(cache.batches.strokeSampleCount, lessThanOrEqualTo(250000));
            expect(cache.batches.entryCount, lessThanOrEqualTo(128));
          }

          await check(page);
          expect(cache.entryCount, 2);
          expect(cache.batches.containsObject(page.id, '0'), isTrue);
          expect(cache.batches.hasStrokePicture(page.id, '0'), isFalse);
          expect(cache.batches.strokePictureCount, 4096);
          final moved = page.copyWith(
            objects: [
              for (final object in page.objects)
                !object.id.startsWith('filler-') && int.parse(object.id).isEven
                    ? object.copyWith(
                        position: object.position + const Offset(4, 2),
                        rotation: .4,
                      )
                    : object,
            ],
          );
          await check(moved, evidence: version == 10);
          final changed = [...moved.objects];
          changed[firstMaterial] = changed[firstMaterial].copyWith(
            color: 0xff112266,
          );
          changed[firstMaterial + 2] = changed[firstMaterial + 2].copyWith(
            color: 0xff9955aa,
            opacity: .2,
            strokeWidth: 2.1,
            scaleY: .8,
          );
          await check(moved.copyWith(objects: changed));
          await check(
            page.copyWith(
              objects: [
                ...page.objects.take(firstMaterial),
                ...page.objects.skip(firstMaterial).toList().reversed,
              ],
            ),
          );
          await check(page.copyWith(objects: page.objects.skip(1).toList()));
          await check(page);
          await check(page, viewport: const Rect.fromLTWH(100, 0, 284, 384));
          await check(
            page.copyWith(
              background: const PageBackground(theme: PaperTheme.dark),
            ),
          );
          await check(page);
          cache.retainPages({});
          expect(cache.entryCount, 0);
          expect(cache.batches.strokePictureCount, 0);
        },
      );
    }
  }
}
