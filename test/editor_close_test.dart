import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/platform/close_guard.dart';
import 'package:lightweight_notes/ui/editor_screen.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';

void main() {
  testWidgets('window close settles the image panel before cancelling input', (
    tester,
  ) async {
    final repository = await LibraryRepository.open(
      store: MemoryKeyValueStore(),
    );
    final empty = await repository.createNotebook('Close image attributes');
    const id = 'picture';
    final note = empty.copyWith(
      pages: [
        empty.pages.first.copyWith(
          objects: [
            NoteObject(
              id: id,
              type: ObjectType.image,
              position: const Offset(120, 280),
            ),
          ],
        ),
      ],
    );
    await repository.saveNotebook(note);
    await tester.pumpWidget(
      MaterialApp(
        home: EditorScreen(repository: repository, notebook: note),
      ),
    );
    await tester.pumpAndSettle();
    final editor = tester.widget<NoteCanvas>(find.byType(NoteCanvas)).editor;
    editor.selectIds([id]);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('对象属性'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('image-border-enabled')));
    await tester.pumpAndSettle();
    expect(editor.selectedObjects.single.imageBorder, isTrue);
    expect(editor.undoCount, 0);
    final closing = appCloseGuards.prepareToClose();
    await tester.pumpAndSettle();
    await closing;
    expect(find.byTooltip('关闭对象属性'), findsNothing);
    expect(editor.undoCount, 1);
    expect(
      repository.notebook(note.id)!.pages.first.objects.single.imageBorder,
      isTrue,
    );
    await tester.pumpWidget(const SizedBox());
    await repository.close();
  });

  testWidgets(
    'window close cancels a live gesture without a late ghost stroke',
    (tester) async {
      final repository = await LibraryRepository.open(
        store: MemoryKeyValueStore(),
      );
      final note = await repository.createNotebook('Close gesture');
      await tester.pumpWidget(
        MaterialApp(
          home: EditorScreen(repository: repository, notebook: note),
        ),
      );
      await tester.pumpAndSettle();
      final canvas = tester.widget<NoteCanvas>(find.byType(NoteCanvas));
      final center = tester.getCenter(
        find.byKey(const ValueKey('note-canvas')),
      );
      final gesture = await tester.startGesture(
        center,
        pointer: 25,
        kind: PointerDeviceKind.stylus,
      );
      await gesture.moveBy(const Offset(35, 20));
      expect(canvas.coordinator.isPencilDown, isTrue);
      expect(appCloseGuards.hasPendingChanges, isTrue);
      await appCloseGuards.prepareToClose();
      expect(canvas.coordinator.isPencilDown, isFalse);
      expect(appCloseGuards.hasPendingChanges, isFalse);
      await gesture.up();
      await tester.pumpAndSettle();
      await repository.flush();
      expect(canvas.editor.page.objects, isEmpty);
      expect(repository.notebook(note.id)!.pages.first.objects, isEmpty);
      await tester.pumpWidget(const SizedBox());
      await repository.close();
    },
  );

  testWidgets(
    'failed save blocks close and exposes recovery on a phone width',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final store = MemoryKeyValueStore();
      final repository = await LibraryRepository.open(store: store);
      final note = await repository.createNotebook('保存失败恢复');
      await tester.pumpWidget(
        MaterialApp(
          home: EditorScreen(repository: repository, notebook: note),
        ),
      );
      await tester.pumpAndSettle();
      final canvas = tester.widget<NoteCanvas>(find.byType(NoteCanvas));
      store.failNextCommit = true;
      canvas.editor.addObject(
        NoteObject(id: 'unsaved', type: ObjectType.text, text: '尚未保存的文字'),
      );
      await tester.pump(const Duration(minutes: 2));
      await tester.pumpAndSettle();
      await repository.saveSettings({'theme': 'dark'});
      await tester.pumpAndSettle();
      expect(find.text('导出当前编辑'), findsOneWidget);
      expect(find.textContaining('当前修改尚未保存'), findsOneWidget);
      expect(appCloseGuards.hasPendingChanges, isTrue);
      await expectLater(appCloseGuards.prepareToClose(), throwsStateError);
      expect(repository.notebook(note.id)!.pages.first.objects, isEmpty);
      expect(tester.takeException(), isNull);

      await tester.tap(find.text('重试保存'));
      await tester.pumpAndSettle();
      expect(find.text('导出当前编辑'), findsNothing);
      expect(
        repository.notebook(note.id)!.pages.first.objects.single.text,
        '尚未保存的文字',
      );
      await appCloseGuards.prepareToClose();
      expect(appCloseGuards.hasPendingChanges, isFalse);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await repository.close();
    },
  );
}
