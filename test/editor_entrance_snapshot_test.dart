import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:image/image.dart' as img;
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/ui/library_screen.dart';
import 'package:lightweight_notes/ui/library_background.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';

void main() {
  for (final finish in [
    'complete',
    'input',
    'quick-return',
    'wallpaper-input',
    'ios',
  ]) {
    testWidgets('Android entrance snapshot returns live: $finish', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = finish == 'ios'
          ? TargetPlatform.iOS
          : TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final note = Notebook(
        id: 'snapshot-entry',
        title: 'Snapshot entry',
        pages: [NotePage(id: 'initial-paper')],
      );
      await repo.saveNotebook(note);
      if (finish == 'wallpaper-input') {
        await repo.setEditorWindowBackground(
          Uint8List.fromList(
            img.encodePng(
              img.Image(width: 24, height: 24)
                ..clear(img.ColorRgb8(20, 80, 140)),
            ),
          ),
        );
      }
      await repo.saveSettings({'smartErase': false, 'shapeAssist': false});
      await tester.pumpWidget(NotesApp(repository: repo));
      await tester.pumpAndSettle();
      final dynamic library = tester.state(find.byType(LibraryScreen));
      unawaited(library.open(note) as Future<void>);
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      final snapshots = tester.widgetList<SnapshotWidget>(
        find.byType(SnapshotWidget),
      );
      if (finish == 'ios') {
        expect(snapshots, isEmpty);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        await repo.close();
        expect(tester.takeException(), isNull);
        return;
      }
      expect(snapshots, hasLength(1));
      final snapshot = snapshots.single;
      // The wallpaper owns its own live transition outside the captured Stack.
      expect(
        find.ancestor(
          of: find.byType(SnapshotWidget),
          matching: find.byType(EditorWindowBackground),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byType(SnapshotWidget),
          matching: find.byType(LibraryBackground),
        ),
        findsNothing,
      );
      expect(snapshot.mode, SnapshotMode.permissive);
      expect(snapshot.controller.allowSnapshotting, isTrue);
      final canvas = tester.widget<NoteCanvas>(find.byType(NoteCanvas));
      expect(canvas.editor.page.id, 'initial-paper');
      if (finish == 'input' || finish == 'wallpaper-input') {
        final start = tester.getCenter(find.byType(NoteCanvas));
        final gesture = await tester.startGesture(
          start,
          kind: PointerDeviceKind.stylus,
        );
        expect(snapshot.controller.allowSnapshotting, isFalse);
        await gesture.moveBy(const Offset(35, 20));
        await gesture.up();
        await tester.pump();
        expect(
          canvas.editor.page.objects.any((o) => o.type == ObjectType.ink),
          isTrue,
        );
      } else if (finish == 'quick-return') {
        Navigator.of(tester.element(find.byType(NoteCanvas))).pop();
        await tester.pump();
        expect(snapshot.controller.allowSnapshotting, isFalse);
      }
      await tester.pump(const Duration(milliseconds: 350));
      expect(snapshot.controller.allowSnapshotting, isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await repo.close();
      expect(tester.takeException(), isNull);
    });
  }
}
