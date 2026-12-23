import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/core/image_display_resolution.dart';
import 'package:lightweight_notes/core/interaction.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/viewport.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';

class _RecordingMedia extends MediaService {
  _RecordingMedia(super.repository);
  final requests = <Map<String, int>>[];
  final images = <Map<String, ImagePixelDemand>>[];
  final backgroundKeys = <List<String>>[];
  @override
  Future<void> preparePages(
    List<NotePage> pages, {
    int pixels = 1600,
    Map<String, int>? pdfPixelsByPage,
    Map<String, ImagePixelDemand>? imageDemandsByAsset,
    bool pin = true,
  }) async {
    requests.add(Map.of(pdfPixelsByPage ?? {}));
    images.add(Map.of(imageDemandsByAsset ?? {}));
    backgroundKeys.add([
      for (final page in pages)
        backgroundKey(page, pixels: pdfPixelsByPage?[page.id] ?? pixels),
    ]);
  }
}

void main() {
  testWidgets(
    'continuous PDF plan keeps one neighbour each side at bounded resolution',
    (tester) async {
      tester.view.physicalSize = const Size(600, 600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final media = _RecordingMedia(repo);
      final editor = EditorController(
        Notebook(
          id: 'n',
          title: 'PDF',
          pages: [
            for (var i = 0; i < 5; i++)
              NotePage(
                id: 'p$i',
                width: 600,
                height: 800,
                background: PageBackground(
                  kind: BackgroundKind.pdf,
                  assetId: 'source',
                  sourcePage: i,
                ),
              ),
          ],
        ),
      );
      final view = ViewportController();
      final coordinator = InteractionCoordinator(
        viewport: view,
        onAction: (_) {},
      );
      await tester.pumpWidget(
        MaterialApp(
          home: NoteCanvas(
            editor: editor,
            media: media,
            viewport: view,
            coordinator: coordinator,
            brush: const BrushPreset(),
            settings: const {},
            recognizer: null,
          ),
        ),
      );
      await tester.pumpAndSettle();
      view.setTransform(
        scale: 1,
        rotation: 0,
        translation: const Offset(0, -1748),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 160));
      expect(media.requests.last.keys.toSet(), {'p1', 'p2', 'p3'});
      expect(media.requests.last['p1'], lessThanOrEqualTo(1024));
      expect(media.requests.last['p3'], lessThanOrEqualTo(1024));
      final count = media.requests.length;
      view.setTransform(
        scale: 1,
        rotation: 0,
        translation: const Offset(0, -1750),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 160));
      expect(
        media.requests.length,
        count,
        reason: 'small pan reuses the same prepared set',
      );
      await tester.pumpWidget(const SizedBox());
      coordinator.dispose();
      view.dispose();
      editor.dispose();
      media.dispose();
      await repo.close();
    },
  );
  testWidgets('viewport zoom schedules upgraded PDF and image demand', (
    tester,
  ) async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    final media = _RecordingMedia(repo);
    final editor = EditorController(
      Notebook(
        id: 'note',
        title: 'Display',
        pages: [
          NotePage(
            id: 'p',
            width: 600,
            height: 800,
            background: const PageBackground(
              kind: BackgroundKind.pdf,
              assetId: 'pdf',
            ),
            objects: [
              NoteObject(
                id: 'image',
                type: ObjectType.image,
                assetId: 'image',
                position: const Offset(10, 10),
                width: 100,
                height: 100,
              ),
            ],
          ),
        ],
      ),
    );
    final viewport = ViewportController();
    final canvasKey = GlobalKey<NoteCanvasState>();
    final coordinator = InteractionCoordinator(
      viewport: viewport,
      onAction: (_) {},
    );
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(devicePixelRatio: 2),
          child: SizedBox(
            width: 600,
            height: 800,
            child: NoteCanvas(
              key: canvasKey,
              editor: editor,
              media: media,
              viewport: viewport,
              coordinator: coordinator,
              brush: const BrushPreset(),
              settings: const {},
              recognizer: null,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 160));
    viewport.setTransform(scale: 1, rotation: 0, translation: Offset.zero);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 160));
    final oldPdf = media.requests.last['p']!;
    final oldImage = media.images.last['image']!.width;
    viewport.setTransform(scale: 3, rotation: 0, translation: Offset.zero);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 160));
    expect(media.requests.last['p'], greaterThan(oldPdf));
    expect(media.images.last['image']!.width, greaterThan(oldImage));
    final beforeCropCount = media.requests.length;
    final beforeCropBucket = media.requests.last['p'];
    final beforeCropKey = media.backgroundKeys.last.single;
    // Width-only crop changes the source geometry without changing the
    // longest-axis resolution bucket. It must still schedule the new cache key.
    editor.updatePage(
      editor.page.copyWith(
        background: editor.page.background.copyWith(
          crop: const Rect.fromLTWH(0, 0, .9, 1),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 160));
    expect(media.requests.length, greaterThan(beforeCropCount));
    expect(media.requests.last['p'], beforeCropBucket);
    expect(media.backgroundKeys.last.single, isNot(beforeCropKey));
    final beforeBurstPlans = canvasKey.currentState!.mediaPlanCount;
    final beforeBurstRequests = media.requests.length;
    for (var step = 1; step <= 6; step++) {
      viewport.setTransform(
        scale: 3 + step / 10,
        rotation: 0,
        translation: Offset.zero,
      );
      await tester.pump(const Duration(milliseconds: 16));
    }
    // No demand scan or decode request for each intermediate pinch frame.
    expect(canvasKey.currentState!.mediaPlanCount, beforeBurstPlans);
    expect(media.requests.length, beforeBurstRequests);
    await tester.pump(const Duration(milliseconds: 160));
    expect(canvasKey.currentState!.mediaPlanCount, beforeBurstPlans + 1);
    expect(media.requests.length, beforeBurstRequests + 1);
    expect(media.images.last['image']!.width, 768);
    await tester.pumpWidget(const SizedBox());
    coordinator.dispose();
    viewport.dispose();
    editor.dispose();
    media.dispose();
  });
}
