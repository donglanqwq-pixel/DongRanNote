import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/ui/browser_fullscreen_button.dart';
import 'package:lightweight_notes/ui/editor_screen.dart';

void main() {
  testWidgets('unavailable fullscreen leaves no empty grid slot', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1100, 850);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    final note = await repo.createNotebook('全屏空槽测试');
    await tester.pumpWidget(
      MaterialApp(
        home: EditorScreen(repository: repo, notebook: note),
      ),
    );
    await tester.pumpAndSettle();

    // The test host uses the unsupported native stub. The real EditorScreen
    // must not insert the shrinking button or reserve its cell.
    expect(find.byType(BrowserFullscreenButton), findsNothing);
    final brush = find.byTooltip('调笔');
    final more = find.byTooltip('更多工具');
    expect(brush, findsOneWidget);
    expect(more, findsOneWidget);
    final brushCenter = tester.getCenter(brush);
    final moreCenter = tester.getCenter(more);
    final pitch = repo.settings['compactToolbar'] == false ? 48.0 : 44.0;
    expect((moreCenter.dx - brushCenter.dx).abs(), closeTo(pitch, .01));
    expect((moreCenter.dy - brushCenter.dy).abs(), closeTo(0, .01));
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await repo.close();
  });

  for (final failSave in [false, true]) {
    testWidgets(
      'tablet entry return expires and secondary return preserves save guard failure=$failSave',
      (tester) async {
        tester.view.physicalSize = const Size(1100, 850);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final store = MemoryKeyValueStore();
        final repo = await LibraryRepository.open(store: store);
        final note = await repo.createNotebook('退出入口');
        await tester.pumpWidget(NotesApp(repository: repo));
        await tester.pumpAndSettle();
        await tester.tap(find.text('退出入口'));
        await tester.pumpAndSettle();
        expect(find.byTooltip('返回笔记库'), findsOneWidget);
        expect(find.byKey(const ValueKey('tablet-entry-back')), findsOneWidget);
        await tester.pump(const Duration(seconds: 15));
        await tester.pumpAndSettle();
        expect(find.byTooltip('返回笔记库'), findsNothing);
        expect(find.byKey(const ValueKey('tablet-entry-back')), findsNothing);
        final editor = tester.state(find.byType(EditorScreen)) as dynamic;
        store.failNextCommit = failSave;
        editor.editor.addObject(
          NoteObject(id: 'return-edit', type: ObjectType.text, text: '保存后退出'),
        );
        await tester.pump(const Duration(minutes: 2));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('更多工具'));
        await tester.pumpAndSettle();
        final back = find.byTooltip('返回笔记库');
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('toolbar-secondary-actions')),
            matching: back,
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('toolbar-actions')),
            matching: back,
          ),
          findsNothing,
        );
        expect(
          tester.getCenter(back).dy,
          closeTo(tester.getCenter(find.byTooltip('设置')).dy, .01),
        );
        await tester.tap(back);
        await tester.pumpAndSettle();
        if (failSave) {
          expect(find.byType(EditorScreen), findsOneWidget);
          expect(find.text('仍有未保存修改，请重试保存后再退出。'), findsOneWidget);
          expect(
            editor.editor.notebook.pages.first.objects.single.text,
            '保存后退出',
          );
          await tester.tap(find.text('重试保存'));
          await tester.pumpAndSettle();
          await tester.tap(find.byTooltip('更多工具'));
          await tester.pumpAndSettle();
          await tester.tap(find.byTooltip('返回笔记库'));
          await tester.pumpAndSettle();
        }
        expect(find.byType(EditorScreen), findsNothing);
        expect(
          repo.notebook(note.id)!.pages.first.objects.single.text,
          '保存后退出',
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
        await repo.close();
      },
    );
  }
}
