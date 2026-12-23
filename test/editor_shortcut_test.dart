import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/ui/editor_screen.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';

void main() {
  testWidgets(
    'editing shortcuts cancel live pen drafts before copy, cut, paste, redo, select and delete',
    (tester) async {
      const channel = MethodChannel('lightweight_notes/files');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        (call) async =>
            call.method == 'clipboardRevision' ? 'system:initial' : null,
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        ),
      );
      await tester.binding.setSurfaceSize(const Size(1400, 1000));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final cases = <({LogicalKeyboardKey key, bool control, int expected})>[
        (key: LogicalKeyboardKey.keyC, control: true, expected: 1),
        (key: LogicalKeyboardKey.keyX, control: true, expected: 0),
        (key: LogicalKeyboardKey.keyV, control: true, expected: 2),
        (key: LogicalKeyboardKey.keyA, control: true, expected: 1),
        (key: LogicalKeyboardKey.keyY, control: true, expected: 2),
        (key: LogicalKeyboardKey.delete, control: false, expected: 0),
        (key: LogicalKeyboardKey.backspace, control: false, expected: 0),
        (key: LogicalKeyboardKey.escape, control: false, expected: 1),
      ];
      for (var i = 0; i < cases.length; i++) {
        final shortcut = cases[i];
        final repository = await LibraryRepository.open(
          store: MemoryKeyValueStore(),
        );
        final object = NoteObject(
          id: 'existing',
          type: ObjectType.shape,
          position: const Offset(30, 30),
          width: 80,
          height: 80,
          shape: ShapeKind.rectangle,
          fillColor: 0xffaabbcc,
        );
        final note = Notebook(
          id: 'shortcut$i',
          title: '快捷键 $i',
          pages: [
            NotePage(id: 'page$i', objects: [object]),
          ],
        );
        await repository.saveNotebook(note);
        await tester.pumpWidget(
          MaterialApp(
            home: EditorScreen(repository: repository, notebook: note),
          ),
        );
        await tester.pumpAndSettle();
        final canvas = tester.widget<NoteCanvas>(find.byType(NoteCanvas));
        final editor = canvas.editor;
        if (shortcut.key == LogicalKeyboardKey.keyY) {
          editor.addObject(
            object.copyWith(id: 'redo-object', position: const Offset(150, 30)),
          );
          editor.undo();
        }
        editor.selectIds(['existing']);
        editor.copySelection();
        await tester.pump();
        final center = tester.getCenter(
          find.byKey(const ValueKey('note-canvas')),
        );
        final pencil = await tester.startGesture(
          center,
          pointer: 10 + i,
          kind: PointerDeviceKind.stylus,
        );
        await pencil.moveTo(
          center + const Offset(90, 40),
          timeStamp: const Duration(milliseconds: 40),
        );
        await tester.pump();
        expect(canvas.coordinator.isPencilDown, isTrue);
        if (shortcut.control) {
          await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        }
        await tester.sendKeyEvent(shortcut.key);
        if (shortcut.control) {
          await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        }
        await tester.pumpAndSettle();
        expect(
          canvas.coordinator.isPencilDown,
          isFalse,
          reason: shortcut.key.keyLabel,
        );
        await pencil.up(timeStamp: const Duration(milliseconds: 80));
        await tester.pump();
        await repository.flush();
        expect(
          editor.page.objects.length,
          shortcut.expected,
          reason: shortcut.key.keyLabel,
        );
        expect(
          editor.page.objects.every((o) => o.type != ObjectType.ink),
          isTrue,
          reason:
              'No late pointer-up ghost stroke for ${shortcut.key.keyLabel}',
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await tester.pump();
        await repository.close();
      }
    },
  );
}
