import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/ui/editor_screen.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';

class _BlockedReadStore extends MemoryKeyValueStore {
  final entered = Completer<void>();
  final release = Completer<void>();
  bool blockRead = false;

  @override
  Future<Uint8List?> read(String key) async {
    if (blockRead && key == LibraryRepository.eraseTestStoreKey) {
      if (!entered.isCompleted) entered.complete();
      await release.future;
    }
    return super.read(key);
  }
}

Future<LibraryRepository> _open(
  WidgetTester tester, {
  MemoryKeyValueStore? store,
}) async {
  debugDefaultTargetPlatformOverride = TargetPlatform.android;
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(390, 844);
  addTearDown(() {
    debugDefaultTargetPlatformOverride = null;
    tester.view.reset();
  });
  final repository = await LibraryRepository.open(
    store: store ?? MemoryKeyValueStore(),
  );
  await repository.createNotebook('系统返回回归');
  await tester.pumpWidget(NotesApp(repository: repository));
  await tester.pumpAndSettle();
  await tester.tap(find.text('系统返回回归'));
  await tester.pumpAndSettle();
  expect(find.byType(EditorWorkspace), findsOneWidget);
  // Mount the retained panels before testing: hidden settings must not consume
  // the editor's system return after an app switch.
  for (var i = 0; i < 3; i++) {
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
  }
  return repository;
}

Future<void> _backgroundAndResume(WidgetTester tester) async {
  for (final state in [
    AppLifecycleState.inactive,
    AppLifecycleState.hidden,
    AppLifecycleState.paused,
    AppLifecycleState.hidden,
    AppLifecycleState.inactive,
    AppLifecycleState.resumed,
  ]) {
    tester.binding.handleAppLifecycleStateChanged(state);
    await tester.pumpAndSettle();
  }
}

Future<void> _close(WidgetTester tester, LibraryRepository repository) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pumpAndSettle();
  await repository.close();
}

void main() {
  testWidgets('system return does not wait for an unrelated repository read', (
    tester,
  ) async {
    final store = _BlockedReadStore();
    final repository = await _open(tester, store: store);
    store.blockRead = true;
    final reading = repository.readEraseTestBook();
    await tester.pumpAndSettle();
    expect(store.entered.isCompleted, isTrue);
    try {
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(store.release.isCompleted, isFalse);
      expect(find.byType(EditorWorkspace), findsNothing);
      expect(find.text('系统返回回归'), findsOneWidget);
      expect(tester.takeException(), isNull);
    } finally {
      store.release.complete();
      await reading;
      await _close(tester, repository);
    }
  });

  for (final resume in [false, true]) {
    testWidgets('system return exits a warmed workspace resume=$resume', (
      tester,
    ) async {
      final repository = await _open(tester);
      final editor = tester.widget<NoteCanvas>(find.byType(NoteCanvas)).editor;
      final noteId = editor.notebook.id;
      editor.addObject(
        NoteObject(id: 'before-switch', type: ObjectType.text, text: '保留这次修改'),
      );
      editor.addPage();
      await tester.pumpAndSettle();
      expect(editor.page.objects, isEmpty);
      if (resume) await _backgroundAndResume(tester);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(EditorWorkspace), findsNothing);
      expect(find.byType(EditorScreen), findsNothing);
      expect(find.text('系统返回回归'), findsOneWidget);
      expect(
        repository
            .notebook(noteId)!
            .pages
            .expand((page) => page.objects)
            .single
            .text,
        '保留这次修改',
      );
      expect(tester.takeException(), isNull);
      await _close(tester, repository);
    });
  }

  testWidgets(
    'system return closes the visible panel before leaving workspace',
    (tester) async {
      final repository = await _open(tester);
      await tester.tap(find.byTooltip('更多工具'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('返回笔记库').hitTestable(), findsOneWidget);
      await _backgroundAndResume(tester);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(EditorWorkspace), findsOneWidget);
      expect(find.byTooltip('返回笔记库').hitTestable(), findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(EditorWorkspace), findsNothing);
      expect(tester.takeException(), isNull);
      await _close(tester, repository);
    },
  );
}
