import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/continuous_layout.dart';
import 'package:lightweight_notes/core/geometry.dart';
import 'package:lightweight_notes/core/image_placement.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/ui/editor_screen.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';

void main() {
  testWidgets('batch stays fully visible on rotated and clipped paper', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(600, 600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    final note = Notebook(
      id: 'rotated-insert',
      title: 'Image',
      pages: [NotePage(id: 'paper', width: 1000, height: 1000)],
    );
    await repo.saveNotebook(note);
    await tester.pumpWidget(
      MaterialApp(
        home: EditorScreen(repository: repo, notebook: note),
      ),
    );
    await tester.pumpAndSettle();
    final state = tester.state<NoteCanvasState>(find.byType(NoteCanvas));
    final image = NoteObject(
      id: 'image',
      type: ObjectType.image,
      width: 480,
      height: 240,
    );
    final screen = Offset.zero & state.viewportSize;
    const paper = Rect.fromLTWH(0, 0, 1000, 1000);
    final origin = ContinuousPageLayout(state.editor.notebook.pages)
        .offsetOf(0);
    for (final center in [paper.center, const Offset(-100, 100)]) {
      state.viewport.setTransform(
        translation: screen.center - rotateOffset(center + origin, math.pi / 4),
        scale: 1,
        rotation: math.pi / 4,
      );
      final placed = state.placeInsertedImages([
        image,
        image.copyWith(id: 'two'),
      ]);
      final bounds = placed.map(objectBounds).toList();
      expect(bounds.first.overlaps(bounds.last), isFalse);
      for (final r in bounds) {
        expect(r.isEmpty, isFalse);
        expect(r.width / r.height, closeTo(2, 1e-8));
        for (final p in [r.topLeft, r.topRight, r.bottomLeft, r.bottomRight]) {
          expect(paper.contains(p), isTrue);
          expect(
            screen.contains(state.pageToScreen(p)),
            isTrue,
            reason: '$p at $center',
          );
        }
      }
    }
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await repo.close();
  });

  testWidgets('targeted image placement uses target paper without navigation', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(900, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    final note = Notebook(
      id: 'target-image',
      title: 'Image',
      pages: [
        NotePage(id: 'focus', width: 600, height: 800),
        NotePage(id: 'target', width: 240, height: 300),
      ],
    );
    await repo.saveNotebook(note);
    await tester.pumpWidget(
      MaterialApp(
        home: EditorScreen(repository: repo, notebook: note),
      ),
    );
    await tester.pumpAndSettle();
    final state = tester.state<NoteCanvasState>(find.byType(NoteCanvas));
    final beforeView = state.viewport.snapshot;
    final beforePage = state.editor.page.id;
    final object = NoteObject(
      id: 'inserted',
      type: ObjectType.image,
      assetId: 'synthetic-asset',
      width: 420,
      height: 600,
      crop: const Rect.fromLTWH(.1, .2, .5, .5),
    );
    final placed = state.placeInsertedImage(object, pageId: 'target');
    final layout = ContinuousPageLayout(state.editor.notebook.pages);
    final center =
        state.viewport.screenToDocument(
          state.viewportSize.center(Offset.zero),
        ) -
        layout.offsetOf(1);
    expect(
      placed.position,
      initialImagePosition(
        center - Offset(placed.width / 2, placed.height / 2),
        Size(placed.width, placed.height),
        const Size(240, 300),
      ),
    );
    expect(placed.width, lessThanOrEqualTo(240));
    expect(placed.height, lessThanOrEqualTo(300));
    final anchored = state.placeInsertedImage(
      object,
      pageId: 'target',
      anchor: const Offset(239, 299),
    );
    expect(anchored.position.dx + anchored.width, closeTo(240, 1e-8));
    expect(anchored.position.dy + anchored.height, closeTo(300, 1e-8));
    expect(placed.assetId, object.assetId);
    expect(placed.crop, object.crop);
    expect(
      () => state.placeInsertedImage(object, pageId: 'missing'),
      throwsArgumentError,
    );
    state.editor.beginTransaction('批量插图');
    state.editor.addObjectsToPage('target', [placed], select: true);
    state.editor.addObjectsToPage('target', [anchored.copyWith(id: 'second')]);
    state.editor.commitTransaction();
    await tester.pumpAndSettle();
    expect(state.editor.page.id, beforePage);
    expect(state.viewport.translation, beforeView.translation);
    expect(state.viewport.scale, beforeView.scale);
    expect(state.viewport.rotation, beforeView.rotation);
    expect(state.editor.notebook.pages[1].objects, hasLength(2));
    expect(state.editor.undoCount, 1);
    state.editor.undo();
    expect(state.editor.notebook.pages[1].objects, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await repo.close();
  });

  testWidgets(
    'canvas clamps batch image anchors without changing asset or crop',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final note = Notebook(
        id: 'image-fit',
        title: 'Image',
        pages: [NotePage(id: 'page', width: 600, height: 800)],
      );
      await repo.saveNotebook(note);
      await tester.pumpWidget(
        MaterialApp(
          home: EditorScreen(repository: repo, notebook: note),
        ),
      );
      await tester.pumpAndSettle();
      final state = tester.state<NoteCanvasState>(find.byType(NoteCanvas));
      final object = NoteObject(
        id: 'image',
        type: ObjectType.image,
        assetId: 'synthetic-asset',
        width: 420,
        height: 600,
        crop: const Rect.fromLTWH(.1, .2, .5, .5),
      );
      for (final anchor in [const Offset(599, 799), const Offset(-10, -10)]) {
        for (var index = 0; index < 8; index++) {
          final placed = state.placeInsertedImage(
            object,
            anchor: anchor + Offset(16.0 * index, 16.0 * index),
          );
          expect(placed.position.dx, greaterThanOrEqualTo(0));
          expect(placed.position.dy, greaterThanOrEqualTo(0));
          expect(placed.position.dx + placed.width, lessThanOrEqualTo(600));
          expect(placed.position.dy + placed.height, lessThanOrEqualTo(800));
          expect(placed.assetId, object.assetId);
          expect(placed.crop, object.crop);
          expect(placed.width / placed.height, closeTo(.7, 1e-8));
        }
      }
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );
}
