import 'package:flutter/widgets.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/ui/note_painter.dart';
import 'package:lightweight_notes/ui/static_paper_paint.dart';

import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';

class _Repo extends Fake implements LibraryRepository {}

NotePage _dense() => NotePage(
  id: 'page',
  width: 400,
  height: 300,
  objects: [
    for (var i = 0; i < 140; i++)
      createInkStroke(
        [InkPoint(i.toDouble(), 20, time: 0), InkPoint(i + 2.0, 30, time: 8)],
        const BrushPreset(),
        id: 's$i',
      ),
  ],
);

void main() {
  testWidgets(
    'actual matrix DPR phase changes use vectors then renew; unchanged paint reuses image',
    (tester) async {
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.resetDevicePixelRatio);
      final media = MediaService(_Repo()),
          budget = PaperRasterBudget(),
          page = _dense();
      final key = GlobalKey<StaticPaperPaintState>();
      var origin = const Offset(.35, .65), active = false, nonUniform = false;
      Future<void> mount() => tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Transform.translate(
            offset: origin,
            child: Transform.scale(
              scaleX: .9,
              scaleY: nonUniform ? 1.0 : .9,
              alignment: Alignment.topLeft,
              child: Align(
                alignment: Alignment.topLeft,
                child: StaticPaperPaint(
                  key: key,
                  painter: NotePainter(page: page, media: media),
                  pixelScale: 1.8,
                  rotation: 0,
                  budget: budget,
                  canBuild: () => !active,
                ),
              ),
            ),
          ),
        ),
      );
      Future<void> settle() async {
        await tester.pump(const Duration(milliseconds: 200));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
        await tester.pump();
      }

      await mount();
      await settle();
      expect(key.currentState!.builds, 1);
      final before = key.currentState!.imagePaints;
      tester
          .renderObject<RenderCustomPaint>(find.byType(CustomPaint))
          .markNeedsPaint();
      await tester.pump();
      expect(key.currentState!.imagePaints, before + 1);
      expect(key.currentState!.builds, 1);
      final hits = key.currentState!.imagePaints;
      origin = const Offset(.65, .35);
      active = true;
      await mount();
      expect(key.currentState!.imagePaints, hits);
      expect(budget.bytes, 0);
      await settle();
      expect(key.currentState!.builds, 1);
      expect(budget.bytes, 0);
      active = false;
      await settle();
      expect(key.currentState!.builds, 2);
      expect(budget.bytes, greaterThan(0));
      nonUniform = true;
      await mount();
      await settle();
      expect(key.currentState!.builds, 2);
      expect(budget.bytes, 0);
      await tester.pumpWidget(const SizedBox());
      expect(budget.bytes, 0);
      media.dispose();
    },
  );
}
