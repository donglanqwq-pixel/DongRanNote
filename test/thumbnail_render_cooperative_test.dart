import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/export_service.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';

class _DelayedImageMedia extends MediaService {
  _DelayedImageMedia(super.repository);
  final loading = Completer<void>();
  final resume = Completer<void>();

  @override
  Future<ui.Image> loadImage(String id, {bool displayRequest = false}) async {
    if (!loading.isCompleted) loading.complete();
    await resume.future;
    return super.loadImage(id, displayRequest: displayRequest);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late MediaService media;
  late ExportService service;
  setUp(() async {
    media = MediaService(
      await LibraryRepository.open(store: MemoryKeyValueStore()),
    );
    service = ExportService(media);
  });
  tearDown(() => media.dispose());

  const options = ExportOptions(format: ExportFormat.png, scale: 1);

  test('cancelled thumbnail stops before invalid media is loaded', () async {
    final page = NotePage(
      id: 'cancelled',
      objects: [
        NoteObject(id: 'missing', type: ObjectType.image, assetId: 'missing'),
      ],
    );
    await expectLater(
      service.renderImage(page, options, shouldContinue: () => false),
      throwsA(isA<ThumbnailRenderCancelled>()),
    );
  });

  test('one large plain stroke yields and observes cancellation', () async {
    final stroke = createInkStroke(
      List.generate(
        60000,
        (i) => InkPoint(i / 1000, 20 + math.sin(i / 20) * 10, time: i * 1.0),
      ),
      const BrushPreset(tiltShading: false),
    );
    final page = NotePage(
      id: 'large',
      width: 100,
      height: 100,
      objects: [stroke],
    );
    var active = true;
    final timer = Timer(Duration.zero, () => active = false);
    try {
      await expectLater(
        service.renderImage(page, options, shouldContinue: () => active),
        throwsA(isA<ThumbnailRenderCancelled>()),
      );
      expect(active, isFalse);
      // The abandoned recorder must not interfere with the next render.
      expect(
        await service.renderImage(NotePage(id: 'next'), options),
        isNotEmpty,
      );
    } finally {
      timer.cancel();
    }
  });

  test('thumbnail checks cancellation after async media loading', () async {
    final delayed = _DelayedImageMedia(
      await LibraryRepository.open(store: MemoryKeyValueStore()),
    );
    addTearDown(delayed.dispose);
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawColor(const ui.Color(0xff336699), ui.BlendMode.src);
    final picture = recorder.endRecording();
    final source = await picture.toImage(8, 8);
    late Uint8List png;
    try {
      png = (await source.toByteData(format: ui.ImageByteFormat.png))!.buffer
          .asUint8List();
    } finally {
      source.dispose();
      picture.dispose();
    }
    final image = await delayed.importImage(png, 'source.png');
    var active = true;
    final rendering = ExportService(delayed).renderImage(
      NotePage(id: 'media', objects: [image]),
      options,
      shouldContinue: () => active,
    );
    final cancelled = expectLater(
      rendering,
      throwsA(isA<ThumbnailRenderCancelled>()),
    );
    await delayed.loading.future;
    active = false;
    delayed.resume.complete();
    await cancelled;
  });

  test(
    'cooperative thumbnails preserve full-page brush pixels and appearance',
    () async {
      for (final kind in BrushKind.values) {
        for (final version in [1, currentInkVersion]) {
          for (final smoothing in [0.0, .65, 1.0]) {
            final stroke =
                createInkStroke(
                  List.generate(
                    24,
                    (i) => InkPoint(
                      i * 2.0,
                      18 + math.sin(i / 2) * 10,
                      time: i * 8.0,
                      pressure: .2 + i / 40,
                      tilt: 1.0,
                      orientation: i / 15,
                    ),
                  ),
                  BrushPreset(
                    kind: kind,
                    width: 7,
                    opacity: .6,
                    color: 0xff754b97,
                    inkVersion: version,
                    smoothing: smoothing,
                  ),
                ).copyWith(
                  position: const ui.Offset(24, 20),
                  rotation: .3,
                  scaleX: 1.2,
                );
            final page = NotePage(
              id: 'pixels',
              width: 120,
              height: 90,
              objects: [stroke],
            );
            for (final theme in [PaperTheme.original, PaperTheme.dark]) {
              final appearance = ExportOptions(
                format: ExportFormat.png,
                scale: 1,
                paperTheme: theme,
              );
              final normal = await service.renderImage(page, appearance);
              final cooperative = await service.renderImage(
                page,
                appearance,
                shouldContinue: () => true,
              );
              expect(
                cooperative,
                normal,
                reason: '$kind v$version smoothing=$smoothing $theme',
              );
            }
          }
        }
      }
    },
  );
}
