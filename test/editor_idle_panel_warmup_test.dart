import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/ui/editor_screen.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';
import 'package:lightweight_notes/ui/settings_screen.dart' as settings;

void main() {
  testWidgets('idle panel mounts retain the unchanged canvas widget', (
    tester,
  ) async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    final note = await repo.createNotebook('Idle panels');
    try {
      await tester.pumpWidget(
        MaterialApp(
          home: EditorScreen(repository: repo, notebook: note),
        ),
      );
      // Start input before the first 500 ms warmup, independent of animations.
      await tester.pump(const Duration(milliseconds: 100));
      final state = tester.state(find.byType(EditorScreen)) as dynamic;
      final pen = await tester.startGesture(
        const Offset(400, 300),
        kind: ui.PointerDeviceKind.stylus,
      );
      // Finish startup-only model loading while input prevents panel warmup.
      for (var i = 0; i < 100 && state.recognizer == null; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      expect(state.recognizer, isNotNull);
      await tester.pump(const Duration(seconds: 1));
      final panel = find.byKey(
        const ValueKey('editor-settings-panel'),
        skipOffstage: false,
      );
      final workspace = find.byKey(
        const ValueKey('page-workspace-viewport'),
        skipOffstage: false,
      );
      expect(panel, findsNothing);
      expect(workspace, findsNothing);
      await pen.up();
      await tester.pumpAndSettle();
      final canvas = tester.widget<NoteCanvas>(find.byType(NoteCanvas));
      final editor = canvas.editor;
      final before = editor.page.objects.length;
      final layout = editor.pageLayout;
      for (var n = 0; n < 3; n++) {
        final next = await tester.startGesture(
          Offset(410, 310.0 + n * 12),
          kind: ui.PointerDeviceKind.stylus,
        );
        await next.moveBy(
          const Offset(20, 2),
          timeStamp: const Duration(milliseconds: 10),
        );
        await next.up(timeStamp: const Duration(milliseconds: 20));
        await tester.pump();
        expect(editor.page.objects.length, before + n + 1);
        expect(editor.pageLayout.pages[editor.pageIndex], same(editor.page));
        expect(editor.pageLayout.bounds, same(layout.bounds));
        expect(
          tester.widget<NoteCanvas>(find.byType(NoteCanvas)),
          same(canvas),
          reason: 'Additional ink changes the paper, not the window controls',
        );
      }
      for (var i = 0; i < 20 && workspace.evaluate().isEmpty; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        expect(
          tester.widget<NoteCanvas>(find.byType(NoteCanvas)),
          same(canvas),
          reason: 'An idle panel mount must not rebuild the editor canvas',
        );
      }
      expect(panel, findsOneWidget);
      expect(workspace, findsOneWidget);
      expect(panel.hitTestable(), findsNothing);
      expect(workspace.hitTestable(), findsNothing);
      await state.openSettings();
      await tester.pumpAndSettle();
      expect(panel.hitTestable(), findsOneWidget);
      expect(tester.widget<NoteCanvas>(find.byType(NoteCanvas)), same(canvas));
      await tester.tap(find.byTooltip('关闭设置'));
      await tester.pumpAndSettle();
      expect(panel.hitTestable(), findsNothing);
      expect(tester.widget<NoteCanvas>(find.byType(NoteCanvas)), same(canvas));
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox());
      await repo.close();
    }
  });

  testWidgets('hidden settings skip repository rebuilds and reopen current', (
    tester,
  ) async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    final visible = ValueNotifier(false);
    try {
      await tester.pumpWidget(
        MaterialApp(
          home: ValueListenableBuilder<bool>(
            valueListenable: visible,
            child: settings.SettingsScreen(
              repository: repo,
              editorVisibility: visible,
              onClose: () => visible.value = false,
            ),
            builder: (_, active, child) =>
                Offstage(offstage: !active, child: child),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final screen = find.byType(settings.SettingsScreen, skipOffstage: false);
      final scaffold = find.descendant(
        of: screen,
        matching: find.byType(Scaffold, skipOffstage: false),
        skipOffstage: false,
      );
      final retainedState = tester.state(screen);
      final hiddenContent = tester.widget<Scaffold>(scaffold);
      await repo.createNotebook('Unrelated save');
      await tester.pumpAndSettle();
      expect(tester.widget<Scaffold>(scaffold), same(hiddenContent));
      await repo.saveSettings({'twoFingerUndo': false});
      await tester.pumpAndSettle();
      expect(tester.widget<Scaffold>(scaffold), same(hiddenContent));

      visible.value = true;
      await tester.pumpAndSettle();
      final undo = find.widgetWithText(SwitchListTile, '双指轻点撤销');
      expect(tester.state(screen), same(retainedState));
      expect(tester.widget<SwitchListTile>(undo).value, isFalse);
      await tester.tap(undo);
      await tester.pumpAndSettle();
      expect(repo.settings['twoFingerUndo'], isTrue);
      expect(tester.widget<SwitchListTile>(undo).value, isTrue);
      await tester.tap(find.byTooltip('关闭设置'));
      await tester.pumpAndSettle();
      expect(visible.value, isFalse);
      final closedContent = tester.widget<Scaffold>(scaffold);
      await repo.createNotebook('After closing');
      await tester.pumpAndSettle();
      expect(tester.widget<Scaffold>(scaffold), same(closedContent));
      visible.value = true;
      await tester.pumpAndSettle();
      expect(
        tester.widget<Scaffold>(scaffold),
        same(closedContent),
        reason: 'Reopening unchanged settings must reuse the retained content',
      );
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox());
      visible.dispose();
      await repo.close();
    }
  });
}
