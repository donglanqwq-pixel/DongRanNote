import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/continuous_layout.dart';
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/core/interaction.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/viewport.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';

class _Harness {
  _Harness(this.repository)
    : editor = EditorController(
        Notebook(
          id: 'translation',
          title: 'translation',
          pages: [
            NotePage(id: 'one', width: 600, height: 900),
            NotePage(id: 'two', width: 400, height: 600),
            NotePage(id: 'three', width: 700, height: 800),
          ],
        ),
      ),
      media = MediaService(repository) {
    coordinator = InteractionCoordinator(
      viewport: viewport,
      fingerTool: InputTool.move,
      onAction: (action) => key.currentState?.handleAction(action),
      isSelectedHit: (point) => key.currentState?.selectedHit(point) ?? false,
    );
  }

  final LibraryRepository repository;
  final EditorController editor;
  final MediaService media;
  final viewport = ViewportController();
  final key = GlobalKey<NoteCanvasState>();
  late final InteractionCoordinator coordinator;
  ContinuousPageLayout get layout =>
      ContinuousPageLayout(editor.notebook.pages);

  Future<void> pump(WidgetTester tester, {bool settle = true}) async {
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(),
          child: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 600,
              height: 500,
              child: NoteCanvas(
                key: key,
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
    if (settle) await tester.pumpAndSettle();
  }

  void manualView() {
    viewport.setTransform(
      scale: 1.7,
      rotation: .23,
      translation: const Offset(32, -45),
    );
  }

  Offset target(ViewportSnapshot start, int from, int to) =>
      start.translation +
      rotateOffset(
        (layout.offsetOf(from) - layout.offsetOf(to)) * start.scale,
        start.rotation,
      );

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    coordinator.dispose();
    viewport.dispose();
    editor.dispose();
    media.dispose();
    await repository.close();
  }
}

void _offsetClose(Offset actual, Offset expected) {
  expect(actual.dx, closeTo(expected.dx, 1e-7));
  expect(actual.dy, closeTo(expected.dy, 1e-7));
}

Future<_Harness> _open(WidgetTester tester) async {
  final h = _Harness(
    await LibraryRepository.open(store: MemoryKeyValueStore()),
  );
  await h.pump(tester);

  return h;
}

void main() {
  testWidgets('page commands translate smoothly with constant zoom and angle', (
    tester,
  ) async {
    final h = await _open(tester);
    h.manualView();
    final start = h.viewport.snapshot;
    final target = h.target(start, 0, 1);
    final frames = <Map<String, Object>>[];
    h.editor.setPage(1);
    _offsetClose(h.viewport.translation, start.translation);
    await tester.pump();
    var previousDistance = (start.translation - target).distance;
    for (var frame = 1; frame <= 14; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
      final view = h.viewport.snapshot;
      expect(view.scale, start.scale);
      expect(view.rotation, start.rotation);
      expect(h.editor.pageIndex, 1);
      final distance = (view.translation - target).distance;
      expect(distance, lessThanOrEqualTo(previousDistance + 1e-7));
      if (frame == 1) {
        expect(distance, greaterThan(0));
        expect(distance, lessThan(previousDistance));
      }
      previousDistance = distance;
      frames.add({
        'milliseconds': frame * 16,
        'scale': view.scale,
        'rotation': view.rotation,
        'x': view.translation.dx,
        'y': view.translation.dy,
        'pageIndex': h.editor.pageIndex,
      });
    }
    _offsetClose(h.viewport.translation, target);
    _offsetClose(
      h.viewport.documentToScreen(h.layout.offsetOf(1)),
      start.documentToScreen(h.layout.offsetOf(0)),
    );
    h.editor.setPage(0);
    await tester.pumpAndSettle();
    _offsetClose(h.viewport.translation, start.translation);
    expect(h.viewport.scale, start.scale);
    expect(h.viewport.rotation, start.rotation);
    await tester.runAsync(() async {
      final file = File(
        'artifacts/reports/verification/frontend-toolbar-round/page-translation-frames.json',
      );
      await file.parent.create(recursive: true);
      await file.writeAsString(
        const JsonEncoder.withIndent('  ').convert(frames),
      );
    });
    await h.close(tester);
  });

  testWidgets(
    'rapid forward and reverse commands retain the full destination',
    (tester) async {
      final h = await _open(tester);
      h.manualView();
      final start = h.viewport.snapshot;
      h.editor.setPage(1);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 64));
      final midway = h.viewport.translation;
      h.editor.setPage(2);
      _offsetClose(h.viewport.translation, midway);
      await tester.pumpAndSettle();
      _offsetClose(h.viewport.translation, h.target(start, 0, 2));
      expect(h.editor.pageIndex, 2);
      h.editor.setPage(1);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 48));
      final reverseMidway = h.viewport.translation;
      h.editor.setPage(2);
      _offsetClose(h.viewport.translation, reverseMidway);
      await tester.pumpAndSettle();
      _offsetClose(h.viewport.translation, h.target(start, 0, 2));
      h.editor.setPage(0);
      h.editor.setPage(1);
      h.editor.setPage(0);
      await tester.pumpAndSettle();
      _offsetClose(h.viewport.translation, start.translation);
      expect(h.viewport.scale, start.scale);
      expect(h.viewport.rotation, start.rotation);
    },
  );

  testWidgets('page translation preserves the requested zoom and angle', (
    tester,
  ) async {
    final h = await _open(tester);
    h.manualView();
    final start = h.viewport.snapshot;
    h.editor.setPage(1);
    _offsetClose(h.viewport.translation, start.translation);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 64));
    expect(h.viewport.translation, isNot(start.translation));
    expect(h.viewport.translation, isNot(h.target(start, 0, 1)));
    expect(h.viewport.scale, start.scale);
    expect(h.viewport.rotation, start.rotation);
    await tester.pumpAndSettle();
    _offsetClose(h.viewport.translation, h.target(start, 0, 1));
    await h.close(tester);
  });

  testWidgets('initial width fit and explicit fit retain their behavior', (
    tester,
  ) async {
    final h = await _open(tester);
    expect(h.viewport.scale, 1);
    expect(h.viewport.rotation, 0);
    _offsetClose(
      h.viewport.documentToScreen(h.layout.offsetOf(0)),
      Offset.zero,
    );
    h.manualView();
    h.editor.setPage(1);
    await tester.pumpAndSettle();
    h.key.currentState!.fit();
    await tester.pumpAndSettle();
    expect(h.viewport.scale, 1.5);
    expect(h.viewport.rotation, 0);
    _offsetClose(
      h.viewport.documentToScreen(h.layout.offsetOf(1)),
      Offset.zero,
    );
    await h.close(tester);
  });

  testWidgets('wheel input interrupts at the displayed position', (
    tester,
  ) async {
    final h = await _open(tester);
    h.manualView();
    h.editor.setPage(1);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 64));
    final midway = h.viewport.snapshot;
    await tester.sendEventToBinding(
      const PointerScrollEvent(
        position: Offset(250, 200),
        scrollDelta: Offset(0, 40),
      ),
    );
    final stopped = h.viewport.snapshot;
    _offsetClose(stopped.translation, midway.translation - const Offset(0, 40));
    await tester.pump(const Duration(milliseconds: 300));
    _offsetClose(h.viewport.translation, stopped.translation);
    final from = h.editor.pageIndex;
    final to = from == 1 ? 2 : 1;
    h.editor.setPage(to);
    await tester.pumpAndSettle();
    _offsetClose(h.viewport.translation, h.target(stopped, from, to));
    await h.close(tester);
  });

  testWidgets(
    'ink during page translation commits only to the requested page',
    (tester) async {
      final h = await _open(tester);
      h.manualView();
      final target = h.target(h.viewport.snapshot, 0, 1);
      h.editor.setPage(1);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 64));
      final pointer = await tester.startGesture(
        const Offset(250, 200),
        kind: PointerDeviceKind.stylus,
      );
      await tester.pump(const Duration(milliseconds: 300));
      _offsetClose(h.viewport.translation, target);
      await pointer.up();
      await tester.pumpAndSettle();
      _offsetClose(h.viewport.translation, target);
      expect(h.editor.pageIndex, 1);
      expect(h.editor.notebook.pages[0].objects, isEmpty);
      expect(h.editor.page.objects, hasLength(1));
      await h.close(tester);
    },
  );

  testWidgets('viewport auto-selection never launches a page translation', (
    tester,
  ) async {
    final h = await _open(tester);
    final offset = h.layout.offsetOf(1);
    final translation = -offset;
    h.viewport.setTransform(translation: translation);
    expect(h.editor.pageIndex, 1);
    await tester.pumpAndSettle();
    _offsetClose(h.viewport.translation, translation);
    await h.close(tester);
  });

  testWidgets('rotated navigation reveals the target page and accepts ink', (
    tester,
  ) async {
    final h = await _open(tester);
    h.manualView();
    await tester.pumpAndSettle();
    h.editor.setPage(1);
    await tester.pumpAndSettle();
    final visibility = tester.widget<Opacity>(
      find.byKey(const ValueKey('page-visibility-two')),
    );
    expect(visibility.opacity, 1);
    final before = h.editor.page.objects.length;
    final pointer = await tester.startGesture(
      h.key.currentState!.pageToScreen(const Offset(100, 100)),
      kind: PointerDeviceKind.stylus,
    );
    await pointer.up();
    await tester.pumpAndSettle();
    expect(h.editor.pageIndex, 1);
    expect(h.editor.page.objects.length, before + 1);
    expect(h.viewport.scale, 1.7);
    expect(h.viewport.rotation, .23);
    await h.close(tester);
  });

  testWidgets('rebuilding preserves in-flight translation', (tester) async {
    final h = await _open(tester);
    h.manualView();
    final start = h.viewport.snapshot;
    h.editor.setPage(1);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 64));
    final middle = h.viewport.translation;
    await h.pump(tester, settle: false);
    _offsetClose(h.viewport.translation, middle);
    await tester.pumpAndSettle();
    _offsetClose(h.viewport.translation, h.target(start, 0, 1));
    expect(h.viewport.scale, start.scale);
    expect(h.viewport.rotation, start.rotation);
    await h.close(tester);
  });
}
