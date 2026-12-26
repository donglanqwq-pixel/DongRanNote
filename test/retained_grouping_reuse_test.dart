import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/paper_appearance.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/ui/retained_paper_paint.dart';

import 'retained_paper_paint_test.dart' show PaperHarness, strokes;

dynamic runPaint(WidgetTester tester) => tester
    .widgetList<CustomPaint>(
      find.descendant(
        of: find.byType(RetainedPaperPaint),
        matching: find.byType(CustomPaint),
      ),
    )
    .last
    .painter;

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
  testWidgets(
    'unchanged grouping survives zoom but invalidates content inputs',
    (tester) async {
      tester.view.physicalSize = const Size(320, 240);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final ink = strokes(BrushKind.brush, 2);
      final page = NotePage(
        id: 'grouping',
        width: 320,
        height: 240,
        objects: [
          ink.first,
          NoteObject(id: 'shape', type: ObjectType.shape),
          ink.last,
        ],
      );
      await h.show(tester, page, maxRuns: 1, chunkSize: 1);
      var frames = runPaint(tester).subframes as Object;
      await h.show(
        tester,
        page.copyWith(label: 'unchanged content'),
        maxRuns: 1,
        chunkSize: 1,
        pixelScale: 3,
        rotation: .4,
        canRasterize: false,
        rasterViewport: const Rect.fromLTWH(0, 0, 160, 120),
      );
      expect(runPaint(tester).subframes, same(frames));
      expect(runPaint(tester).pixelScale, 3);
      expect(runPaint(tester).rotation, .4);
      expect(runPaint(tester).canRasterize, isFalse);
      expect(runPaint(tester).viewport, isNotNull);
      await h.matches(tester, page);

      // Each change affects the grouping/cleanup contract, even with the same
      // page ID. Temporary hiding uses the same filtered painting-page input.
      final changedPages = [
        page.copyWith(
          objects: [
            ink.first.copyWith(color: 0xff112244),
            ...page.objects.skip(1),
          ],
        ),
        page.copyWith(
          objects: [
            ink.first.copyWith(position: const Offset(5, 8)),
            ...page.objects.skip(1),
          ],
        ),
        page.copyWith(objects: page.objects.reversed.toList()),
        page.copyWith(objects: page.objects.take(2).toList()),
        page,
      ];
      for (final changed in changedPages) {
        await h.show(tester, changed, maxRuns: 1, chunkSize: 1);
        expect(runPaint(tester).subframes, isNot(same(frames)));
        frames = runPaint(tester).subframes as Object;
        await h.matches(tester, changed);
      }
      await h.show(
        tester,
        page,
        maxRuns: 1,
        chunkSize: 1,
        viewport: const Rect.fromLTWH(0, 0, 60, 240),
      );
      expect(runPaint(tester).subframes, isNot(same(frames)));
      frames = runPaint(tester).subframes as Object;
      await h.show(
        tester,
        page,
        maxRuns: 1,
        chunkSize: 1,
        viewport: const Rect.fromLTWH(0, 0, 60, 240),
        appearance: const PaperRenderOptions(theme: PaperTheme.dark),
      );
      expect(runPaint(tester).subframes, isNot(same(frames)));
      await tester.pumpWidget(const SizedBox());
    },
  );
}
