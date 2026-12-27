import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/editor_screen.dart';

void main() {
  for (final workspace in [false, true]) {
    for (final change in ['unchanged', 'doubleTap', 'reason']) {
      testWidgets('Pencil capability $change refresh, workspace=$workspace', (
        tester,
      ) async {
        tester.view.physicalSize = const Size(395, 858);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final response = Completer<Map<String, Object?>?>();
        var queries = 0;
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('lightweight_notes/pencil'),
          (call) async {
            if (call.method != 'capabilities') return null;
            queries++;
            return response.future;
          },
        );
        addTearDown(() {
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            const MethodChannel('lightweight_notes/pencil'),
            null,
          );
        });
        final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
        final note = Notebook(
          id: 'capability-refresh',
          title: 'Capability refresh',
          pages: [NotePage(id: 'paper')],
        );
        await repo.saveNotebook(note);
        await repo.saveSettings({'smartErase': false, 'shapeAssist': false});
        final editor = EditorScreen(repository: repo, notebook: note);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildNoteTheme(Brightness.light),
            home: workspace ? EditorWorkspace(initial: editor) : editor,
          ),
        );
        await tester.pumpAndSettle();
        expect(queries, 1);
        var editorBuilds = 0;
        final previousCallback = debugOnRebuildDirtyWidget;
        debugOnRebuildDirtyWidget = (element, builtOnce) {
          previousCallback?.call(element, builtOnce);
          if (element.widget is EditorScreen) editorBuilds++;
        };
        addTearDown(() => debugOnRebuildDirtyWidget = previousCallback);
        response.complete(switch (change) {
          'doubleTap' => {
            'platformSupported': true,
            'doubleTap': true,
            'preferredAction': 'switchEraser',
            'reason': '',
          },
          'reason' => {
            'platformSupported': false,
            'doubleTap': false,
            'preferredAction': 'unavailable',
            'reason': 'system_preference_is_not_eraser',
          },
          _ => null,
        });
        await tester.pump();
        await tester.pump();
        expect(editorBuilds, change == 'unchanged' ? 0 : greaterThan(0));
        debugOnRebuildDirtyWidget = previousCallback;
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
        await repo.close();
      });
    }
  }
}
