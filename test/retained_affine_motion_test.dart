import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/core/geometry.dart' show objectToPage;
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/ui/retained_paper_paint.dart';

import 'canvas_pencil_history_test.dart' as native;
import 'retained_paper_paint_test.dart' as paper;

void main() {
  for (final kind in [BrushKind.pencil, BrushKind.brush]) {
    for (final partial in [false, true]) {
      testWidgets('native 50 $kind strokes scale and rotate partial=$partial', (
        tester,
      ) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        tester.view.physicalSize = const Size(800, 700);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
        final objects = paper.strokes(kind, 50, width: 9);
        final h = native.Harness(
          repo,
          notebook: Notebook(
            id: 'n',
            title: 'scale',
            pages: [
              NotePage(id: 'p', width: 400, height: 600, objects: objects),
            ],
          ),
        );
        try {
          await h.pump(tester);
          await tester.pump(const Duration(milliseconds: 200));
          h.editor.selectIds([
            for (var i = 0; i < 50; i++)
              if (!partial || i.isEven) objects[i].id,
          ]);
          await tester.pumpAndSettle();
          final paint = tester.widget<RetainedPaperPaint>(
            find.byType(RetainedPaperPaint).first,
          );
          final rasters = paint.rasterCache!, cache = paint.painter.inkCache!;
          final recordings = cache.batches.recordings;
          final pivot = h.editor.selectionBounds!.center;
          h.editor.beginTransaction('缩放旋转');
          var previous = paper.runPictures(tester), stableBuilds = -1;
          var previousGenerations = paper.runRasterGenerations(tester);
          for (var frame = 1; frame <= 20; frame++) {
            h.editor.transformSelectionAcrossPages(
              scale: 1 + frame * .015,
              rotation: frame * .01,
              pivot: pivot,
            );
            await tester.pump(const Duration(milliseconds: 16));
            final next = paper.runPictures(tester);
            final generations = paper.runRasterGenerations(tester);
            if (frame == 1) {
              stableBuilds = rasters.builds;
            } else {
              expect(next.keys, previous.keys);
              for (final key in next.keys) {
                if (generations[key] != previousGenerations[key]) continue;
                expect(
                  next[key],
                  same(previous[key]),
                  reason:
                      'without a new image, only the outer transform changes',
                );
              }
              expect(
                rasters.builds - stableBuilds,
                lessThanOrEqualTo(objects.length),
              );
            }
            previous = next;
            previousGenerations = generations;
          }
          expect(cache.batches.recordings, recordings);
          h.editor.finishCrossPageMove();
          h.editor.commitTransaction();
          await tester.pump();
          expect(
            rasters.builds - stableBuilds,
            lessThanOrEqualTo(objects.length),
          );
          await tester.runAsync(() async {
            final image =
                await (h.boundary.currentContext!.findRenderObject()
                        as RenderRepaintBoundary)
                    .toImage();
            try {
              final data = await image.toByteData(
                format: ui.ImageByteFormat.rawRgba,
              );
              final output = img.Image.fromBytes(
                width: image.width,
                height: image.height,
                bytes: data!.buffer,
                numChannels: 4,
                order: img.ChannelOrder.rgba,
              );
              final dir = Directory(
                'artifacts/reports/verification/retained-affine-20261123',
              );
              await dir.create(recursive: true);
              await File('${dir.path}/${kind.name}-$partial.jpg')
                  .writeAsBytes(img.encodeJpg(output, quality: 84));
            } finally {
              image.dispose();
            }
          });
          h.editor.undo();
          await tester.pump();
          for (var i = 0; i < 50; i++) {
            final actual = h.editor.page.objects[i], expected = objects[i];
            expect(actual.position, expected.position);
            expect(actual.scaleX, expected.scaleX);
            expect(actual.scaleY, expected.scaleY);
            expect(actual.rotation, expected.rotation);
            expect(actual.points, same(expected.points));
          }
          expect(tester.takeException(), isNull);
        } finally {
          h.editor.cancelTransaction();
          await tester.pumpWidget(const SizedBox());
          h.coordinator.dispose();
          h.viewport.dispose();
          h.editor.dispose();
          h.media.dispose();
          await h.autosave.flush();
          await repo.close();
        }
      });
    }
  }

  testWidgets(
    'affine vector runs preserve mixed paint order and reflected axes',
    (tester) async {
      tester.view.physicalSize = const Size(320, 240);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final h = paper.PaperHarness(MediaService(repo));
      final pixels = img.Image(width: 12, height: 8);
      img.fill(pixels, color: img.ColorRgb8(45, 80, 140));
      final asset = await repo.putAsset(
        img.encodePng(pixels),
        filename: 'affine.png',
        mimeType: 'image/png',
      );
      final base = NotePage(
        id: 'p',
        width: 320,
        height: 240,
        objects: [
          ...paper.strokes(BrushKind.pencil, 4),
          NoteObject(
            id: 'shape',
            type: ObjectType.shape,
            shape: ShapeKind.ellipse,
            position: const Offset(60, 70),
            width: 80,
            height: 40,
            scaleX: -1.2,
            scaleY: .8,
            rotation: .3,
            color: 0xffe07040,
            fillColor: 0xffeebbaa,
            opacity: .5,
          ),
          NoteObject(
            id: 'text',
            type: ObjectType.text,
            text: 'NOTE',
            position: const Offset(80, 80),
            width: 90,
            height: 25,
            fontSize: 16,
            rotation: .2,
          ),
          NoteObject(
            id: 'image',
            type: ObjectType.image,
            assetId: asset.id,
            position: const Offset(120, 110),
            width: 50,
            height: 35,
            imageBorder: true,
            color: 0xffd07050,
            strokeWidth: 2,
            opacity: .6,
            crop: const Rect.fromLTWH(.1, .1, .8, .8),
          ),
          ...paper
              .strokes(BrushKind.brush, 4, width: 2)
              .map(
                (o) => o.copyWith(
                  id: 'b-${o.id}',
                  position: o.position + const Offset(20, 30),
                ),
              ),
        ],
      );
      final editor = EditorController(
        Notebook(id: 'n', title: 'mixed', pages: [base]),
      );
      try {
        editor.selectIds(base.objects.map((o) => o.id));
        editor.beginTransaction('变换');
        await h.show(tester, base, chunkSize: 1);
        await tester.runAsync(() => h.media.loadImage(asset.id));
        await tester.pump();
        Finder run(String id) =>
            find.byKey(ValueKey(('paper-run', (id, id, 1))));
        final origins = {
          for (final o in base.objects)
            o.id: Offset(
              tester.widget<Positioned>(run(o.id)).left!,
              tester.widget<Positioned>(run(o.id)).top!,
            ),
        };
        for (var frame = 1; frame <= 5; frame++) {
          editor.transformSelection(
            scaleX: 1 + frame * .04,
            scaleY: 1 - frame * .025,
            rotation: frame * .03,
            axisRotation: .2,
            pivot: const Offset(150, 120),
            fromTransactionStart: true,
          );
          await h.show(tester, editor.page, chunkSize: 1);
          for (var i = 0; i < base.objects.length; i++) {
            final source = base.objects[i], current = editor.page.objects[i];
            final box = tester.renderObject<RenderBox>(
              find
                  .descendant(
                    of: run(source.id),
                    matching: find.byType(CustomPaint),
                  )
                  .first,
            );
            for (final p in [
              Offset.zero,
              Offset(source.width, source.height),
              Offset(source.width * .3, source.height * .7),
            ]) {
              final painted = box.localToGlobal(
                objectToPage(source, p) - origins[source.id]!,
              );
              expect(
                (painted - objectToPage(current, p)).distance,
                lessThan(1e-9),
                reason: 'local source geometry maps to the exact edited frame',
              );
            }
          }
          // Composed rendering matrices can quantize antialiased edge coverage
          // differently; the document-space geometry above remains unchanged.
          await h.matches(tester, editor.page, tolerance: 4);
        }
        editor.cancelTransaction();
        await h.show(tester, editor.page);
        await h.matches(tester, base);
      } finally {
        await tester.pumpWidget(const SizedBox());
        editor.dispose();
        h.cache.dispose();
        h.media.dispose();
        await repo.close();
      }
    },
  );

  testWidgets('bounded packing retains common affine source groups', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 240);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    final h = paper.PaperHarness(MediaService(repo));
    final base = NotePage(
      id: 'p',
      width: 320,
      height: 240,
      objects: paper.strokes(BrushKind.pencil, 50),
    );
    final editor = EditorController(
      Notebook(id: 'n', title: 'packed', pages: [base]),
    );
    try {
      editor.selectIds(base.objects.map((o) => o.id));
      editor.beginTransaction('缩放');
      await h.show(tester, base, maxRuns: 4, chunkSize: 4);
      final original = paper.runPictures(tester);
      for (var frame = 1; frame <= 10; frame++) {
        editor.transformSelection(
          scale: 1 + frame * .01,
          rotation: frame * .01,
          pivot: const Offset(150, 120),
          fromTransactionStart: true,
        );
        await h.show(tester, editor.page, maxRuns: 4, chunkSize: 4);
        final current = paper.runPictures(tester);
        expect(current.length, lessThanOrEqualTo(4));
        expect(current.keys, original.keys);
        for (final key in current.keys) {
          expect(current[key], same(original[key]));
        }
      }
    } finally {
      await tester.pumpWidget(const SizedBox());
      editor.dispose();
      h.cache.dispose();
      h.media.dispose();
      await repo.close();
    }
  });
}
