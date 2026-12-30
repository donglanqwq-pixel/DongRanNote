import 'dart:convert';

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/continuous_layout.dart';
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/core/interaction.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/viewport.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';
import 'package:lightweight_notes/ui/retained_paper_paint.dart';

void main() {
  testWidgets('continuous Markdown paper and quote cover fractional joins', (
    tester,
  ) async {
    final repo = (await tester.runAsync(
      () => LibraryRepository.open(store: MemoryKeyValueStore()),
    ))!;
    final media = MediaService(repo);
    final source =
        '> [!success] Joined quote\n> '
        '${List.generate(100, (i) => 'Line $i.').join('  \n> ')}';
    final imported = (await tester.runAsync(
      () => media.importDroppedPaper(utf8.encode(source), 'join.md'),
    ))!;
    expect(imported.pages.length, greaterThan(1));
    await tester.binding.setSurfaceSize(const Size(800, 600));
    try {
      for (final dark in [false, true]) {
        final book = Notebook(
          id: 'fractional-join-$dark',
          title: 'Join',
          pages: imported.pages
              .map(
                (page) => page.copyWith(
                  background: page.background.copyWith(
                    theme: dark ? PaperTheme.dark : PaperTheme.original,
                  ),
                ),
              )
              .toList(),
        );
        await tester.runAsync(() async {
          for (final page in book.pages) {
            await media.loadMarkdown(page);
          }
        });
        final layout = ContinuousPageLayout(book.pages);
        expect(layout.joinsNext(0), isTrue);
        final editor = EditorController(book, automaticBlankPages: 0);
        final viewport = ViewportController();
        final canvasKey = GlobalKey<NoteCanvasState>();
        final captureKey = GlobalKey();
        final coordinator = InteractionCoordinator(
          viewport: viewport,
          onAction: (action) => canvasKey.currentState?.handleAction(action),
          isSelectedHit: (point) =>
              canvasKey.currentState?.selectedHit(point) ?? false,
        );
        await tester.pumpWidget(
          MaterialApp(
            home: RepaintBoundary(
              key: captureKey,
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
        );
        await tester.pumpAndSettle();
        try {
          RetainedPaperPaint? firstPaper;
          for (final scale in [.631, 1.173]) {
            for (final dpr in [1.0, 1.5, 2.0]) {
              // Place the actual page boundary at a quarter physical pixel,
              // rather than the integer seam used by the previous capture.
              final seamY = 300 + .25 / dpr;
              viewport.setTransform(
                scale: scale,
                rotation: 0,
                translation: Offset(
                  40,
                  seamY - layout.bounds[0].bottom * scale,
                ),
              );
              await tester.pumpAndSettle();
              final paper = tester
                  .widgetList<RetainedPaperPaint>(
                    find.byType(RetainedPaperPaint),
                  )
                  .singleWhere((p) => p.painter.page.id == book.pages.first.id);
              firstPaper ??= paper;
              expect(
                paper,
                same(firstPaper),
                reason: 'Vector paper has no PDF zoom buckets',
              );
              final boundary =
                  captureKey.currentContext!.findRenderObject()!
                      as RenderRepaintBoundary;
              final image = (await tester.runAsync(
                () => boundary.toImage(pixelRatio: dpr),
              ))!;
              final data = (await tester.runAsync(() => image.toByteData()))!;
              try {
                final samples = <int>{};
                for (final localX in [10.0, book.pages.first.width - 65]) {
                  final x = ((40 + localX * scale) * dpr).floor();
                  final y = (seamY * dpr).floor();
                  final reference = (y - 5) * image.width * 4 + x * 4;
                  samples.add(data.getUint32(reference));
                  for (var row = y - 2; row <= y + 2; row++) {
                    final pixel = row * image.width * 4 + x * 4;
                    for (var channel = 0; channel < 4; channel++) {
                      expect(
                        data.getUint8(pixel + channel),
                        closeTo(data.getUint8(reference + channel), 1),
                        reason:
                            'dark=$dark scale=$scale DPR=$dpr '
                            'paperX=$localX row=$row channel=$channel',
                      );
                    }
                  }
                }
                expect(
                  samples,
                  hasLength(2),
                  reason: 'must sample paper and tinted quote',
                );
              } finally {
                image.dispose();
              }
            }
          }
        } finally {
          canvasKey.currentState?.cancel();
          await tester.pumpWidget(const SizedBox());
          coordinator.dispose();
          viewport.dispose();
          editor.dispose();
        }
      }
    } finally {
      await tester.binding.setSurfaceSize(null);
      media.dispose();
      await tester.runAsync(() => repo.close());
    }
  });
}
