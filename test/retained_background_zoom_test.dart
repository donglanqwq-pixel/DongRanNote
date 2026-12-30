import 'support/test_view.dart';

import 'package:flutter/widgets.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/paper_appearance.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/ui/retained_paper_paint.dart';

import 'retained_paper_paint_test.dart'
    show PaperHarness, strokes, runPictures, runRasterGenerations;
import 'canvas_pencil_history_test.dart' as canvas_fixture;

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
    'actual canvas pan and zoom retain static paper with 100 strokes',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.useView(const Size(800, 700));
      final canvas = canvas_fixture.Harness(
        repo,
        notebook: Notebook(
          id: 'note',
          title: 'viewport',
          pages: [
            NotePage(
              id: 'page',
              width: 400,
              height: 400,
              background: const PageBackground(kind: BackgroundKind.dots),
              objects: strokes(BrushKind.pencil, 100),
            ),
          ],
        ),
      );
      Object? picture() {
        final background = find
            .descendant(
              of: find.byType(RetainedPaperPaint),
              matching: find.byType(CustomPaint),
            )
            .first;
        final boundary = find
            .ancestor(of: background, matching: find.byType(RepaintBoundary))
            .first;
        return (tester
                    .renderObject<RenderRepaintBoundary>(boundary)
                    .debugLayer!
                    .firstChild
                as PictureLayer)
            .picture;
      }

      try {
        await canvas.pump(tester);
        final initial = picture();
        var ink = runPictures(tester);
        var generations = runRasterGenerations(tester);
        expect(ink, isNotEmpty);
        for (var i = 1; i <= 24; i++) {
          canvas.viewport.setTransform(
            scale: 1,
            rotation: 0,
            translation: Offset(-i.toDouble(), -i * .5),
          );
          await tester.pump(const Duration(milliseconds: 16));
          expect(picture(), same(initial));
          final next = runPictures(tester);
          expect(next.keys, ink.keys);
          final nextGenerations = runRasterGenerations(tester);
          for (final key in ink.keys) {
            if (nextGenerations[key] == generations[key]) {
              expect(next[key], same(ink[key]));
            }
          }
          ink = next;
          generations = nextGenerations;
        }
        final scales = <double>{};
        for (var i = 0; i <= 24; i++) {
          canvas.viewport.setTransform(
            scale: 1 + i / 12,
            rotation: 0,
            translation: Offset(-i.toDouble(), -i * .5),
          );
          await tester.pump(const Duration(milliseconds: 16));
          final paper = tester.widget<RetainedPaperPaint>(
            find.byType(RetainedPaperPaint),
          );
          scales.add(paper.pixelScale);
          // Dotted paper is vector content: only the ink density follows zoom.
          expect(paper.painter.pdfPixels, 1600);
          expect(picture(), same(initial));
        }
        expect(scales.length, 25);
        expect(scales.last / scales.first, closeTo(3, 1e-6));
        expect(canvas.editor.notebook.pages.single.objects.length, 100);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox());
        canvas.coordinator.dispose();
        canvas.viewport.dispose();
        canvas.editor.dispose();
        canvas.media.dispose();
        await tester.runAsync(canvas.autosave.flush);
      }
    },
  );
  testWidgets('source backgrounds keep pixel-demand invalidation', (
    tester,
  ) async {
    for (final kind in [
      BackgroundKind.pdf,
      BackgroundKind.image,
      BackgroundKind.markdown,
    ]) {
      final page = NotePage(
        id: 'p',
        background: PageBackground(kind: kind),
      );
      await h.show(tester, page);
      await tester.pump();
      final old = tester
          .widgetList<CustomPaint>(
            find.descendant(
              of: find.byType(RetainedPaperPaint),
              matching: find.byType(CustomPaint),
            ),
          )
          .first
          .painter;
      await h.show(tester, page, pdfPixels: 3200);
      await tester.pump();
      final current = tester
          .widgetList<CustomPaint>(
            find.descendant(
              of: find.byType(RetainedPaperPaint),
              matching: find.byType(CustomPaint),
            ),
          )
          .first
          .painter;
      expect(current!.shouldRepaint(old!), isTrue);
    }
    await tester.pumpWidget(const SizedBox());
  });
  for (final kind in [
    BackgroundKind.blank,
    BackgroundKind.ruled,
    BackgroundKind.grid,
    BackgroundKind.dots,
  ]) {
    testWidgets('zoom retains static ${kind.name} background commands', (
      tester,
    ) async {
      final page = NotePage(
        id: 'p',
        width: 320,
        height: 240,
        background: PageBackground(kind: kind),
      );
      Finder background() => find
          .descendant(
            of: find.byType(RetainedPaperPaint),
            matching: find.byType(CustomPaint),
          )
          .first;
      Object? picture() =>
          (tester
                      .renderObject<RenderRepaintBoundary>(
                        find
                            .ancestor(
                              of: background(),
                              matching: find.byType(RepaintBoundary),
                            )
                            .first,
                      )
                      .debugLayer!
                      .firstChild
                  as PictureLayer)
              .picture;
      await h.show(tester, page);
      await tester.pump();
      final initial = picture();
      for (var i = 1; i <= 12; i++) {
        await h.show(
          tester,
          page,
          pdfPixels: 1600 + i * 128,
          pixelScale: 1 + i * .1,
          rasterViewport: Rect.fromLTWH(i.toDouble(), i.toDouble(), 200, 200),
        );
        await tester.pump();
        expect(picture(), same(initial));
      }
      await h.matches(tester, page);
      await h.show(
        tester,
        page,
        appearance: const PaperRenderOptions(theme: PaperTheme.dark),
      );
      await tester.pump();
      expect(picture(), isNot(same(initial)));
      await h.matches(
        tester,
        page,
        appearance: const PaperRenderOptions(theme: PaperTheme.dark),
      );
      await tester.pumpWidget(const SizedBox());
    });
  }
}
