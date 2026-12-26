import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/ui/editor_screen.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';
import 'package:lightweight_notes/ui/note_menu.dart';
import 'package:lightweight_notes/ui/retained_paper_paint.dart';

void main() {
  for (final failSave in [false, true]) {
    testWidgets('system back preserves the save barrier failure=$failSave', (
      tester,
    ) async {
      final store = MemoryKeyValueStore();
      final repository = await LibraryRepository.open(store: store);
      final note = await repository.createNotebook('退出保存');
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(navigatorKey: navigator, home: const SizedBox()),
      );
      navigator.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) => EditorScreen(repository: repository, notebook: note),
        ),
      );
      await tester.pumpAndSettle();
      final canvas = tester.widget<NoteCanvas>(find.byType(NoteCanvas));
      store.failNextCommit = failSave;
      canvas.editor.addObject(
        NoteObject(id: 'leave-text', type: ObjectType.text, text: '退出前修改'),
      );
      await tester.pump(const Duration(minutes: 2));
      await tester.pumpAndSettle();
      await navigator.currentState!.maybePop();
      await tester.pumpAndSettle();
      if (failSave) {
        expect(find.byType(EditorScreen), findsOneWidget);
        expect(find.text('仍有未保存修改，请重试保存后再退出。'), findsOneWidget);
        expect(repository.notebook(note.id)!.pages.first.objects, isEmpty);
        expect(
          tester
              .widget<PopScope>(
                find.byWidgetPredicate((widget) => widget is PopScope),
              )
              .canPop,
          isFalse,
        );
        await tester.tap(find.text('重试保存'));
        await tester.pumpAndSettle();
        await navigator.currentState!.maybePop();
        await tester.pumpAndSettle();
      }
      expect(find.byType(EditorScreen), findsNothing);
      expect(
        repository.notebook(note.id)!.pages.first.objects.single.text,
        '退出前修改',
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      await repository.close();
    });
  }

  testWidgets('pop guard changes retain the unchanged canvas and can reset', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final repository = await LibraryRepository.open(
      store: MemoryKeyValueStore(),
    );
    final note = await repository.createNotebook('退出不重建画布');
    await tester.pumpWidget(
      MaterialApp(
        home: EditorScreen(repository: repository, notebook: note),
      ),
    );
    await tester.pumpAndSettle();
    // Finish the three idle panel-warmup turns before measuring exit.
    for (var i = 0; i < 3; i++) {
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
    }
    final canvas = tester.widget<NoteCanvas>(find.byType(NoteCanvas));
    final papers = tester
        .widgetList<RetainedPaperPaint>(find.byType(RetainedPaperPaint))
        .toList();
    expect(papers, isNotEmpty);
    expect(
      tester
          .widget<PopScope>(
            find.byWidgetPredicate((widget) => widget is PopScope),
          )
          .canPop,
      isFalse,
    );

    final guard = tester.widget<ValueListenableBuilder<bool>>(
      find.byWidgetPredicate(
        (widget) =>
            widget is ValueListenableBuilder<bool> &&
            widget.child is NoteGlassBackdrop,
      ),
    );
    (guard.valueListenable as ValueNotifier<bool>).value = true;
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<PopScope>(
            find.byWidgetPredicate((widget) => widget is PopScope),
          )
          .canPop,
      isTrue,
    );
    expect(tester.widget<NoteCanvas>(find.byType(NoteCanvas)), same(canvas));
    final after = tester
        .widgetList<RetainedPaperPaint>(find.byType(RetainedPaperPaint))
        .toList();
    expect(after.length, papers.length);
    for (var i = 0; i < papers.length; i++) {
      expect(after[i], same(papers[i]));
    }

    (guard.valueListenable as ValueNotifier<bool>).value = false;
    await tester.pump();
    expect(
      tester
          .widget<PopScope>(
            find.byWidgetPredicate((widget) => widget is PopScope),
          )
          .canPop,
      isFalse,
    );
    expect(tester.widget<NoteCanvas>(find.byType(NoteCanvas)), same(canvas));
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    await repository.close();
  });
}
