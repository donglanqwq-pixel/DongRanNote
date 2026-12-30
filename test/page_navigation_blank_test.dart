import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';
import 'package:lightweight_notes/ui/page_jump_control.dart';

import 'support/test_view.dart';
import 'support/font_fixtures.dart';

NotePage _written(String id) => NotePage(
  id: id,
  objects: [
    NoteObject(
      id: 'ink-$id',
      type: ObjectType.ink,
      points: const [InkPoint(40, 50), InkPoint(180, 160)],
    ),
  ],
);

Future<EditorController> _open(
  WidgetTester tester,
  List<NotePage> pages,
) async {
  tester.useView(const Size(1180, 1000));
  final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
  final note = await repo.createNotebook('导航空白页');
  await repo.saveNotebook(note.copyWith(pages: pages));
  await tester.pumpWidget(NotesApp(repository: repo));
  await tester.pumpAndSettle();
  await tester.tap(find.text('导航空白页'));
  await tester.pumpAndSettle();
  await tester.ensureVisible(find.byTooltip('更多工具'));
  await tester.tap(find.byTooltip('更多工具'));
  await tester.pumpAndSettle();
  await tester.ensureVisible(find.byTooltip('笔记与页面'));
  await tester.tap(find.byTooltip('笔记与页面'));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const ValueKey('page-navigation-toggle')));
  await tester.pumpAndSettle();
  return tester.widget<NoteCanvas>(find.byType(NoteCanvas)).editor;
}

void main() {
  setUpAll(() async {
    await loadTestFonts();
  });

  testWidgets('navigation hides blank sheets without renumbering or deleting', (
    tester,
  ) async {
    final editor = await _open(tester, [
      _written('one'),
      NotePage(id: 'middle'),
      _written('three'),
      NotePage(id: 'tail-one', automaticBlank: true),
      NotePage(id: 'tail-two', automaticBlank: true),
    ]);
    final control = tester.widget<PageJumpControl>(
      find.byType(PageJumpControl),
    );
    expect(control.count, 3);
    expect(control.pageNumbers, [1, 3]);
    expect(find.byKey(const ValueKey('page-thumbnail-middle')), findsNothing);
    expect(find.byKey(const ValueKey('page-thumbnail-tail-one')), findsNothing);
    final ids = editor.notebook.pages.map((page) => page.id).toList();
    control.onJump(3);
    await tester.pumpAndSettle();
    expect(editor.page.id, 'three');
    expect(editor.pageIndex, 2);
    expect(editor.notebook.pages.map((page) => page.id), ids);

    final next = tester.widget<PageJumpControl>(find.byType(PageJumpControl));
    next.onNextAtEnd!();
    await tester.pumpAndSettle();
    expect(editor.page.id, 'tail-one');
    expect(editor.notebook.pages.map((page) => page.id), ids);
    expect(
      tester.widget<PageJumpControl>(find.byType(PageJumpControl)).count,
      3,
    );
    final input = find.byKey(const ValueKey('page-jump-input'));
    expect(tester.widget<TextField>(input).controller!.text, isEmpty);
    expect(find.text('/ 3'), findsOneWidget);

    final list = tester.widget<ReorderableListView>(
      find.byKey(const ValueKey('page-navigation-list')),
    );
    list.onReorderItem!(1, 0);
    await tester.pumpAndSettle();
    expect(editor.notebook.pages.map((page) => page.id), [
      'three',
      'one',
      'middle',
      'tail-one',
      'tail-two',
    ]);
    expect(editor.page.id, 'tail-one');
  });

  testWidgets('source backgrounds remain in navigation without ink', (
    tester,
  ) async {
    await _open(tester, [
      for (final kind in [
        BackgroundKind.image,
        BackgroundKind.pdf,
        BackgroundKind.markdown,
      ])
        NotePage(
          id: kind.name,
          background: PageBackground(kind: kind),
        ),
      NotePage(id: 'blank'),
    ]);
    final control = tester.widget<PageJumpControl>(
      find.byType(PageJumpControl),
    );
    expect(control.count, 3);
    expect(control.pageNumbers, [1, 2, 3]);
    expect(find.byKey(const ValueKey('page-thumbnail-blank')), findsNothing);
  });

  testWidgets('empty notebook retains one usable current-page entry', (
    tester,
  ) async {
    final editor = await _open(tester, [NotePage(id: 'empty')]);
    final control = tester.widget<PageJumpControl>(
      find.byType(PageJumpControl),
    );
    expect(control.count, 1);
    expect(control.pageNumbers, [1]);
    expect(find.byKey(const ValueKey('page-thumbnail-empty')), findsOneWidget);
    expect(
      editor.notebook.pages.where((page) => page.automaticBlank),
      hasLength(2),
    );
  });
}
