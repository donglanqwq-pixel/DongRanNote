import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/ui/editor_screen.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';
import 'package:material_ui/material_ui.dart';

import 'support/drop_channel.dart';

void main() {
  testWidgets(
    'iPad accepts consecutive image drops with the last image selected',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.view.physicalSize = const Size(1180, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final channel = DropTestChannel(tester.binding);
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final note = await repo.createNotebook('连续拖入');
      await tester.pumpWidget(
        MaterialApp(
          home: EditorScreen(repository: repo, notebook: note),
        ),
      );
      await tester.pumpAndSettle();
      final canvas = tester.state<NoteCanvasState>(find.byType(NoteCanvas));
      final editor = tester.widget<NoteCanvas>(find.byType(NoteCanvas)).editor;
      final png = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
      );
      for (var i = 0; i < 3; i++) {
        final point =
            tester.getTopLeft(find.byType(NoteCanvas)) +
            canvas.pageToScreen(const Offset(240, 320));
        final position = {'x': point.dx, 'y': point.dy};
        expect(
          await channel.call('dropBegin', position),
          true,
          reason: 'drop $i should be admitted after the previous selection',
        );
        Object? result;
        final operation = channel
            .call('dropBatch', [
              {...position, 'name': 'image.png', 'bytes': png},
            ])
            .then((value) => result = value);
        for (var n = 0; result == null && n < 100; n++) {
          await tester.pump(const Duration(milliseconds: 20));
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
        }
        await operation;
        expect(result, true);
        await tester.pumpAndSettle();
        expect(editor.page.objects.length, i + 1);
        expect(editor.selectedObjects.length, 1);
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      await repo.close();
    },
  );
}
