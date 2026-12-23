import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/ui/note_painter.dart';
import 'package:lightweight_notes/ui/static_paper_paint.dart';

import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';

class _Repo extends Fake implements LibraryRepository {}

NotePage _dense() => NotePage(
  id: 'page',
  width: 800,
  height: 1000,
  objects: [
    for (int i = 0; i < 5000; i++)
      createInkStroke(
        [
          for (int j = 0; j < 5; j++)
            InkPoint(
              12 + (i % 50) * 15 + j * 1.7,
              12 + (i ~/ 50) * 9 + (j % 2) * 1.5,
              time: j * 8,
            ),
        ],
        const BrushPreset(),
        id: 's$i',
      ),
  ],
);

Future<ui.Image> render(
  CustomPainter painter,
  Size page,
  Size view,
  double scale,
  Offset origin,
) async {
  final recorder = ui.PictureRecorder();
  painter.paint(
    Canvas(recorder)
      ..translate(origin.dx, origin.dy)
      ..scale(scale),
    page,
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(view.width.toInt(), view.height.toInt());
  picture.dispose();
  return image;
}

Future<void> equalPixels(ui.Image a, ui.Image b, String reason) async {
  final aa = (await a.toByteData())!.buffer.asUint8List(),
      bb = (await b.toByteData())!.buffer.asUint8List();
  var alpha = 0, maxRgb = 0;
  final worst = <List<int>>[];
  for (var i = 0; i < aa.length; i++) {
    final d = (aa[i] - bb[i]).abs();
    if (i % 4 == 3) {
      if (d > 0) alpha++;
    } else {
      if (d > maxRgb) {
        maxRgb = d;
        worst.clear();
      }
      if (d == maxRgb && d > 0 && worst.length < 12) {
        worst.add([
          (i ~/ 4) % a.width,
          (i ~/ 4) ~/ a.width,
          i % 4,
          aa[i],
          bb[i],
        ]);
      }
    }
  }
  if (alpha > 0 || maxRgb > 1) {
    print('PIXEL FAILURE $reason alpha=$alpha maxRgb=$maxRgb worst=$worst');
  }
  expect(alpha, 0, reason: reason);
  expect(maxRgb, lessThanOrEqualTo(1), reason: reason);
  a.dispose();
  b.dispose();
}

void main() {
  test('full page retained; oversized full width uses original View pixels within unchanged budget', () {
    const limit = 32 * 1024 * 1024;
    final full = PaperRasterRegion.plan(
      const PaperDeviceKey(1, Offset.zero),
      const Size(595, 842),
      const Size(1373, 806),
      limit,
    )!;
    expect(full.partial, false);
    expect(full.bounds, const Rect.fromLTWH(-2, -2, 599, 846));
    const scale = 2746 / 595;
    final key = PaperDeviceKey(
      scale,
      const Offset(.35, .65),
      const Offset(.35, .65),
    );
    final partial = PaperRasterRegion.plan(
      key,
      const Size(595, 842),
      const Size(2746, 1612),
      limit,
    )!;
    expect(partial.partial, true);
    expect(partial.bytes, 2746 * 1612 * 4);
    expect(partial.bytes, lessThanOrEqualTo(limit));
    expect(
      PaperRasterRegion.contains(
        partial.bounds,
        PaperRasterRegion.visiblePage(
          key,
          const Size(595, 842),
          const Size(2746, 1612),
        ),
      ),
      true,
    );
    expect(partial.usableAt(key, key, const Size(2746, 1612)), true);
    expect(
      partial.usableAt(
        key,
        PaperDeviceKey(scale, key.phase, key.origin + const Offset(0, -1)),
        const Size(2746, 1612),
      ),
      false,
    );
    expect(partial.usableAt(key, key, const Size(2746, 1600)), false);
    expect(
      full.usableAt(
        const PaperDeviceKey(1, Offset.zero),
        const PaperDeviceKey(1, Offset.zero, Offset(10, 20)),
        const Size(20, 20),
      ),
      true,
    );
    expect(
      PaperRasterRegion.plan(
        key,
        const Size(595, 842),
        const Size(2746, 1612),
        100,
      ),
      null,
    );
    expect(
      PaperRasterRegion.plan(
        key,
        const Size(595, 842),
        const Size(5000, 4000),
        limit,
      ),
      null,
    );
    expect(
      PaperRasterRegion.plan(
        key,
        const Size(595, 842),
        const Size(2, 10),
        100,
      )!.bytes,
      80,
    );
    expect(
      PaperRasterRegion.plan(key, const Size(595, 842), Size.zero, 100),
      null,
    );
    final budget = PaperRasterBudget();
    expect(budget.reserve(partial.bytes), true);
    expect(budget.reserve(limit - partial.bytes + 1), false);
    expect(budget.bytes, partial.bytes);
    budget.release(partial.bytes);
    expect(budget.bytes, 0);
  });
  testWidgets(
    '1373x806 DPR2 full-width 5000 ink hits; pan, ink, undo, zoom and narrow resize remain complete',
    (tester) async {
      tester.view.physicalSize = const Size(2746, 1612);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final media = MediaService(_Repo()),
          cache = InkRenderCache(),
          budget = PaperRasterBudget(),
          initial = _dense();
      var page = initial, origin = const Offset(.175, .325), zoom = 1.0;
      final key = GlobalKey<StaticPaperPaintState>();
      Future<void> mount() => tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: ClipRect(
            child: Transform.translate(
              offset: origin,
              child: Transform.scale(
                scale: 1373 / 595 * zoom,
                alignment: Alignment.topLeft,
                child: OverflowBox(
                  alignment: Alignment.topLeft,
                  minWidth: 595,
                  maxWidth: 595,
                  minHeight: 842,
                  maxHeight: 842,
                  child: RepaintBoundary(
                    child: StaticPaperPaint(
                      key: key,
                      painter: NotePainter(
                        page: page,
                        media: media,
                        inkCache: cache,
                      ),
                      pixelScale: 2746 / 595 * zoom,
                      rotation: 0,
                      budget: budget,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      Future<void> settle() async {
        await tester.pump(const Duration(milliseconds: 200));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 250)),
        );
        await tester.pump();
      }

      await mount();
      await settle();
      expect(key.currentState!.builds, 1);
      expect(key.currentState!.imageRegion!.partial, true);
      expect(budget.bytes, 2746 * 1612 * 4);
      expect(budget.bytes, lessThanOrEqualTo(budget.maxBytes));
      final hits = key.currentState!.imagePaints;
      tester
          .renderObject<RenderCustomPaint>(find.byType(CustomPaint))
          .markNeedsPaint();
      await tester.pump();
      expect(key.currentState!.imagePaints, hits + 1);
      final panHits = key.currentState!.imagePaints;
      origin += const Offset(0, -300);
      await mount();
      expect(key.currentState!.imagePaints, panHits);
      expect(budget.bytes, 0);
      await settle();
      expect(key.currentState!.builds, 2);
      expect(key.currentState!.imageRegion!.bounds.top, greaterThan(0));
      page = page.copyWith(
        objects: [
          ...page.objects,
          page.objects.first.copyWith(
            id: 'region-new-ink',
            position: const Offset(240, 400),
          ),
        ],
      );
      await mount();
      expect(budget.bytes, 0);
      await settle();
      expect(key.currentState!.builds, 3);
      expect(page.objects.length, 5001);
      page = initial;
      await mount();
      expect(budget.bytes, 0);
      await settle();
      expect(key.currentState!.builds, 4);
      expect(page.objects.length, 5000);
      origin += const Offset(.2, .15);
      await mount();
      expect(budget.bytes, 0);
      await settle();
      expect(key.currentState!.builds, 5);
      zoom = 1.1;
      await mount();
      expect(budget.bytes, 0);
      await settle();
      expect(key.currentState!.builds, 6);
      tester.view.physicalSize = const Size(40, 64);
      await mount();
      expect(budget.bytes, 0);
      await settle();
      expect(key.currentState!.builds, 7);
      expect(budget.bytes, 40 * 64 * 4);
      await tester.pumpWidget(const SizedBox());
      expect(budget.bytes, 0);
      cache.dispose();
      media.dispose();
    },
  );
  test('View-sized cache edges, narrow View and page-edge strips satisfy unchanged alpha/RGB gate', () async {
    final media = MediaService(_Repo()),
        cache = InkRenderCache(),
        page = _dense();
    final vector = NotePainter(page: page, media: media, inkCache: cache);
    var comparisons = 0;
    for (final view in [
      const Size(320, 250),
      const Size(14, 17),
      const Size(2, 10),
    ]) {
      for (final scale in [.9, 1.25, 2.0]) {
        final origins = [
          const Offset(-100.35, -120.65),
          const Offset(-100.65, -120.35),
          const Offset(.35, .65),
          const Offset(7.35, 9.65),
          Offset(view.width - 1.65, -100.35),
          Offset(-page.width * scale + 1.65, -100.35),
          Offset(
            view.width - page.width * scale + .35,
            view.height - page.height * scale + .65,
          ),
          Offset(-100.35, -page.height * scale + 1.65),
        ];
        for (final origin in origins) {
          final phase = Offset(
            origin.dx - origin.dx.floor(),
            origin.dy - origin.dy.floor(),
          );
          final key = PaperDeviceKey(scale, phase, origin);
          final region = PaperRasterRegion.plan(
            key,
            page.size,
            view,
            (view.width * view.height * 4).toInt(),
          );
          if (region == null) {
            expect(
              PaperRasterRegion.visiblePage(key, page.size, view).isEmpty,
              true,
            );
            continue;
          }
          expect(region.partial, true);
          final recorder = ui.PictureRecorder();
          vector.paint(
            Canvas(recorder)
              ..translate(
                phase.dx - region.bounds.left,
                phase.dy - region.bounds.top,
              )
              ..scale(scale),
            page.size,
          );
          final picture = recorder.endRecording();
          final image = await picture.toImage(region.width, region.height);
          picture.dispose();
          final composite = PaperImagePainter(
            image: image,
            pixelScale: scale,
            shift: phase - region.bounds.topLeft,
            vectorOutside: vector,
            imageBounds: region.bounds,
            phase: phase,
          );
          await equalPixels(
            await render(vector, page.size, view, scale, origin),
            await render(composite, page.size, view, scale, origin),
            'view=$view scale=$scale origin=$origin',
          );
          comparisons++;
          const pan = Offset(-210, -140);
          final moved = PaperDeviceKey(scale, phase, origin + pan);
          expect(region.usableAt(key, moved, view), false);
          if (view == const Size(320, 250) &&
              scale == .9 &&
              origin == const Offset(-100.35, -120.65)) {
            final actual = await render(
              composite,
              page.size,
              view,
              scale,
              origin + pan,
            );
            final reference = await render(
              vector,
              page.size,
              view,
              scale,
              origin + pan,
            );
            final a = (await actual.toByteData())!.buffer.asUint8List(),
                b = (await reference.toByteData())!.buffer.asUint8List();
            var missing = 0;
            for (var i = 3; i < a.length; i += 4) {
              if (a[i] != b[i]) missing++;
            }
            expect(
              missing,
              0,
              reason:
                  'retained old display list must not expose empty page areas',
            );
            actual.dispose();
            reference.dispose();
          }
          // This is the same production validity predicate: a moved partial image
          // is not reused; the original vector page is painted until replacement.
          final CustomPainter afterPan = region.usableAt(key, moved, view)
              ? composite
              : vector;
          await equalPixels(
            await render(vector, page.size, view, scale, origin + pan),
            await render(afterPan, page.size, view, scale, origin + pan),
            'moved view=$view scale=$scale origin=$origin',
          );
          comparisons++;
          image.dispose();
        }
      }
    }
    print(
      'Completed $comparisons stationary/moved edge comparisons: alpha identical, RGB <= 1/255.',
    );
    cache.dispose();
    media.dispose();
  });
}
