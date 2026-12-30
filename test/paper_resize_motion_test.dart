import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/core/interaction.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/viewport.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';

import 'support/font_fixtures.dart';
import 'support/test_frame.dart';

class _Harness {
  _Harness(this.repository, {bool scratchpad = false, Notebook? notebook})
    : editor = EditorController(
        notebook ??
            Notebook(
              id: 'resize',
              title: 'resize',
              scratchpadMode: scratchpad,
              pages: [
                for (var i = 0; i < 80; i++)
                  NotePage(
                    id: 'paper-$i',
                    width: 400,
                    height: 300,
                    background: const PageBackground(color: 0xffff0000),
                  ),
              ],
            ),
      ),
      media = MediaService(repository) {
    coordinator = InteractionCoordinator(
      viewport: viewport,
      fingerTool: InputTool.move,
      onAction: (action) => canvas.currentState?.handleAction(action),
    );
  }

  final LibraryRepository repository;
  final EditorController editor;
  final MediaService media;
  final viewport = ViewportController();
  final canvas = GlobalKey<NoteCanvasState>();
  final boundary = GlobalKey();
  late final InteractionCoordinator coordinator;

  Future<void> open(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 600,
            height: 600,
            child: RepaintBoundary(
              key: boundary,
              child: NoteCanvas(
                key: canvas,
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
      ),
    );
    await tester.pumpAndSettle();
    viewport.setTransform(scale: 1, translation: const Offset(20, 20));
    await tester.pumpAndSettle();
  }

  Future<Color> pixel(WidgetTester tester, int x, int y) async =>
      (await tester.runAsync(() async {
        final image =
            await (boundary.currentContext!.findRenderObject()!
                    as RenderRepaintBoundary)
                .toImage(pixelRatio: 1);
        final bytes = (await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        ))!;
        final offset = (y * image.width + x) * 4;
        final color = Color.fromARGB(
          bytes.getUint8(offset + 3),
          bytes.getUint8(offset),
          bytes.getUint8(offset + 1),
          bytes.getUint8(offset + 2),
        );
        image.dispose();
        return color;
      }))!;

  Future<void> capture(WidgetTester tester, String name) async {
    if (!const bool.fromEnvironment('PAPER_READING_EVIDENCE')) return;
    await tester.runAsync(
      () => saveTestFrame(
        boundary,
        'artifacts/reports/verification/paper-reading/$name.jpg',
        jpegQuality: 88,
        rawRgba: true,
      ),
    );
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    coordinator.dispose();
    viewport.dispose();
    editor.dispose();
    media.dispose();
    await repository.close();
  }
}

Finder resize(String id) => find.byKey(ValueKey('paper-resize-$id'));
Finder paper(String id) => find.byKey(ValueKey('page-visibility-$id'));

Future<_Harness> _open(WidgetTester tester, {bool scratchpad = false}) async {
  final h = _Harness(
    await LibraryRepository.open(store: MemoryKeyValueStore()),
    scratchpad: scratchpad,
  );
  await h.open(tester);
  return h;
}

void main() {
  for (final scratchpad in [false, true]) {
    testWidgets(
      'paper resize blends both frames without a blank, scratchpad=$scratchpad',
      (tester) async {
        final h = await _open(tester, scratchpad: scratchpad);
        final page = h.editor.page;
        h.editor.updatePage(
          page.copyWith(
            width: 500,
            height: 400,
            background: const PageBackground(color: 0xff0000ff),
          ),
        );
        await tester.pump();
        expect(tester.getSize(resize(page.id)), const Size(400, 300));
        final first = await h.pixel(tester, 80, 80);
        expect(first.r, closeTo(1, .01));
        expect(first.b, closeTo(0, .01));
        await tester.pump(const Duration(milliseconds: 110));
        final progress = Curves.easeInOutCubic.transform(.5);
        expect(
          tester.getSize(resize(page.id)).width,
          closeTo(400 + 100 * progress, .1),
        );
        expect(
          tester
              .widget<Opacity>(
                find.byKey(ValueKey('paper-resize-target-${page.id}')),
              )
              .opacity,
          progress,
        );
        final middle = await h.pixel(tester, 80, 80);
        // The compositor and the pixel readback both use 8-bit channels.
        final alpha = (progress * 255).round();
        expect((middle.r * 255).round(), closeTo(255 - alpha, 1));
        expect(middle.g, 0);
        expect((middle.b * 255).round(), closeTo(alpha, 1));
        expect(middle.a, 1);
        await tester.pumpAndSettle();
        expect(resize(page.id), findsNothing);
        final last = await h.pixel(tester, 80, 80);
        expect(last.b, closeTo(1, .01));
        await h.close(tester);
      },
    );
  }

  testWidgets(
    'resize moves neighbours smoothly and undo retargets from this frame',
    (tester) async {
      final h = await _open(tester);
      final next = tester.getTopLeft(paper('paper-1'));
      h.editor.resizePage(500, 400);
      await tester.pump();
      expect(tester.getTopLeft(paper('paper-1')), next);
      await tester.pump(const Duration(milliseconds: 110));
      final midway = tester.getTopLeft(paper('paper-1'));
      final progress = Curves.easeInOutCubic.transform(.5);
      expect(midway.dx, closeTo(next.dx + 50 * progress, .1));
      expect(midway.dy, closeTo(next.dy + 100 * progress, .1));
      final size = tester.getSize(resize('paper-0'));
      h.editor.undo();
      await tester.pump();
      expect(tester.getTopLeft(paper('paper-1')), midway);
      expect(tester.getSize(resize('paper-0')), size);
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(paper('paper-1')), next);
      expect(resize('paper-0'), findsNothing);
      await h.close(tester);
    },
  );

  testWidgets(
    'whole notebook and consecutive resize retain only visible frames',
    (tester) async {
      final h = await _open(tester);
      h.editor.applyPaperStyle(
        PaperStyle(width: 500, height: 350),
        scope: PaperStyleScope.allPages,
        resizeOnly: true,
      );
      await tester.pump();
      expect(resize('paper-0'), findsOneWidget);
      expect(resize('paper-1'), findsOneWidget);
      expect(resize('paper-79'), findsNothing);
      await tester.pump(const Duration(milliseconds: 70));
      final shown = tester.getSize(resize('paper-0'));
      h.editor.resizePage(300, 500);
      await tester.pump();
      expect(tester.getSize(resize('paper-0')), shown);
      await tester.pumpAndSettle();
      expect(resize('paper-0'), findsNothing);
      expect(h.editor.page.size, const Size(300, 500));
      h.viewport.pan(const Offset(0, -100));
      await tester.pumpAndSettle();
      expect(resize('paper-0'), findsNothing);
      expect(tester.takeException(), isNull);
      await h.close(tester);
    },
  );

  testWidgets(
    'prepared Markdown crossfades continuous paper at the actual viewport',
    (tester) async {
      await tester.runAsync(() => loadTestFonts([FixtureFont.genericSans]));
      final repository = await LibraryRepository.open(
        store: MemoryKeyValueStore(),
      );
      final preparation = MediaService(repository);
      final imported = await tester.runAsync(
        () => preparation.importDroppedPaper(
          utf8.encode(
            '# Reading layout\n\n${List.generate(22, (i) => '## Section ${i + 1}\n\nA stable page keeps its notes while text wraps '
                'to the new paper width. The next sheet moves with the paper edge.\n\n'
                '> This paragraph provides a second, visibly different content layer.').join('\n\n')}',
          ),
          'resize-evidence.md',
        ),
      );
      final original = await tester.runAsync(
        () => preparation.markdown.reflow(
          Notebook(
            id: 'markdown-motion',
            title: 'Reading',
            pages: imported!.pages,
          ),
          const Size(400, 300),
          read: preparation.bytes,
        ),
      );
      final h = _Harness(repository, notebook: original!);
      for (final page in original.pages.take(4)) {
        await tester.runAsync(() => h.media.loadMarkdown(page));
      }
      await h.open(tester);
      final next = await tester.runAsync(
        () => h.media.markdown.reflow(
          h.editor.notebook,
          const Size(500, 400),
          read: h.media.bytes,
        ),
      );
      for (final page in next!.pages.take(4)) {
        await tester.runAsync(() => h.media.loadMarkdown(page));
      }
      await h.capture(tester, 'resize-markdown-before');
      h.editor.applyPaperStyle(
        PaperStyle(width: 500, height: 400),
        scope: PaperStyleScope.allPages,
        resizeOnly: true,
        reflowed: next,
      );
      await tester.pump();
      await h.capture(tester, 'resize-markdown-start');
      await tester.pump(const Duration(milliseconds: 110));
      expect(resize(h.editor.page.id), findsOneWidget);
      await h.capture(tester, 'resize-markdown-middle');
      await tester.pumpAndSettle();
      await h.capture(tester, 'resize-markdown-end');
      expect(resize(h.editor.page.id), findsNothing);
      expect(h.media.markdown.cached(h.editor.page), isNotNull);
      preparation.dispose();
      await h.close(tester);
    },
  );
}
