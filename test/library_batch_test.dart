import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/ui/note_dialog.dart';
import 'package:lightweight_notes/ui/library_screen.dart';

import 'support/library_actions.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> mount(WidgetTester tester, LibraryRepository repo) async {
    tester.view.physicalSize = const Size(1400, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(NotesApp(repository: repo));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('library-select')));
    await tester.pumpAndSettle();
  }

  testWidgets(
    'mixed folder and notebook selection moves atomically and excludes descendants',
    (tester) async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final source = await repo.createFolder('课堂');
      final child = await repo.createFolder('数学', parentId: source.id);
      final target = await repo.createFolder('学期归档');
      final nested = await repo.createNotebook('微积分', folderId: child.id);
      final loose = await repo.createNotebook('复习计划');
      await mount(tester, repo);

      await tester.tap(find.byKey(ValueKey('folder-select-${source.id}')));
      await tester.tap(find.byKey(ValueKey('note-select-${loose.id}')));
      await tester.pumpAndSettle();
      expect(librarySelectionCounts(1, 1), findsOneWidget);
      await tester.tap(find.text('移动'));
      await tester.pumpAndSettle();
      final picker = find.byType(LibraryScreen);
      expect(picker, findsOneWidget);
      expect(
        find.descendant(
          of: picker,
          matching: find.byKey(ValueKey('folder-card-${source.id}')),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: picker,
          matching: find.byKey(ValueKey('folder-card-${child.id}')),
        ),
        findsNothing,
      );
      await tester.tap(find.byKey(ValueKey('folder-card-${target.id}')));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, '移到这里'));
      await tester.pumpAndSettle();

      expect(
        repo.folders.singleWhere((f) => f.id == source.id).parentId,
        target.id,
      );
      expect(
        repo.folders.singleWhere((f) => f.id == child.id).parentId,
        source.id,
      );
      expect(repo.notebook(nested.id)!.folderId, child.id);
      expect(repo.notebook(loose.id)!.folderId, target.id);
      expect(find.byKey(ValueKey('note-card-${loose.id}')), findsNothing);
      expect(find.byKey(ValueKey('folder-card-${source.id}')), findsNothing);
      expect(find.byKey(ValueKey('folder-card-${target.id}')), findsOneWidget);
      expect(find.text('选择'), findsOneWidget);
      expect(find.byType(Checkbox), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'batch folder trash and restore preserve independently deleted descendants',
    (tester) async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final first = await repo.createFolder('课程');
      final priorTrash = await repo.createFolder('旧草稿', parentId: first.id);
      final second = await repo.createFolder('旅行');
      final priorNote = await repo.createNotebook(
        '旧内容',
        folderId: priorTrash.id,
      );
      final firstNote = await repo.createNotebook('课堂记录', folderId: first.id);
      final secondNote = await repo.createNotebook('路线', folderId: second.id);
      final loose = await repo.createNotebook('临时清单');
      await repo.trashFolder(priorTrash.id);
      await mount(tester, repo);

      await tester.tap(find.byKey(ValueKey('folder-select-${first.id}')));
      await tester.tap(find.byKey(ValueKey('folder-select-${second.id}')));
      await tester.tap(find.byKey(ValueKey('note-select-${loose.id}')));
      await tester.pumpAndSettle();
      expect(librarySelectionCounts(1, 2), findsOneWidget);
      await tester.tap(find.text('删除'));
      await tester.pumpAndSettle();
      expect(repo.notebooks.where((n) => n.deletedAt == null), isEmpty);
      await tester.tap(find.text('回收站'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('library-select')));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(ValueKey('folder-select-${first.id}')));
      await tester.tap(find.byKey(ValueKey('folder-select-${second.id}')));
      await tester.tap(find.byKey(ValueKey('note-select-${loose.id}')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('恢复'));
      await tester.pumpAndSettle();
      expect(repo.notebook(firstNote.id)!.deletedAt, isNull);
      expect(repo.notebook(secondNote.id)!.deletedAt, isNull);
      expect(repo.notebook(loose.id)!.deletedAt, isNull);
      expect(repo.notebook(priorNote.id)!.deletedAt, isNotNull);
      expect(
        repo.folders.singleWhere((f) => f.id == priorTrash.id).deletedAt,
        isNotNull,
      );
      expect(
        repo.folders.singleWhere((f) => f.id == first.id).deletedAt,
        isNull,
      );
      expect(find.text('选择'), findsOneWidget);
      expect(find.byType(Checkbox), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'trash selection purges only selected notes and clear trash needs confirmation',
    (tester) async {
      final store = MemoryKeyValueStore();
      final repo = await LibraryRepository.open(store: store);
      final live = await repo.createNotebook('保留笔记');
      final directory = await repo.createFolder('已删除目录');
      final nested = await repo.createNotebook('目录内笔记', folderId: directory.id);
      final first = await repo.createNotebook('删除甲');
      final second = await repo.createNotebook('删除乙');
      await repo.trashLibraryItems(
        noteIds: [first.id, second.id],
        folderIds: [directory.id],
      );
      await mount(tester, repo);
      expect(find.byTooltip('清空回收站'), findsNothing);
      await tester.tap(find.text('回收站'));
      await tester.pumpAndSettle();
      final clear = find.byTooltip('清空回收站');
      await tester.tap(find.byKey(const ValueKey('library-select')));
      await tester.pumpAndSettle();
      final purge = find.widgetWithText(TextButton, '删除');
      expect(tester.widget<TextButton>(purge).onPressed, isNull);
      await tester.tap(find.text('全选'));
      await tester.pumpAndSettle();
      expect(librarySelectionCounts(3, 1), findsOneWidget);
      await tester.tap(find.byKey(ValueKey('note-select-${second.id}')));
      await tester.tap(find.byKey(ValueKey('note-select-${nested.id}')));
      await tester.tap(find.byKey(ValueKey('folder-select-${directory.id}')));
      await tester.pumpAndSettle();
      final dialog = find.byType(NoteDialog);
      await tester.tap(purge);
      await tester.pumpAndSettle();
      expect(find.text('将永久删除 1 本笔记。此操作无法撤销。'), findsOneWidget);
      await tester.tap(find.descendant(of: dialog, matching: find.text('取消')));
      await tester.pumpAndSettle();
      expect(repo.notebook(first.id), isNotNull);
      await tester.tap(purge);
      await tester.pumpAndSettle();
      await tester.tap(find.descendant(of: dialog, matching: find.text('删除')));
      await tester.pumpAndSettle();
      expect(repo.notebook(first.id), isNull);
      expect(repo.notebook(second.id)!.deletedAt, isNotNull);
      expect(repo.notebook(nested.id)!.deletedAt, isNotNull);
      expect(find.text('选择'), findsOneWidget);
      await tester.tap(clear);
      await tester.pumpAndSettle();
      expect(find.text('永久清空回收站？'), findsOneWidget);
      await tester.tap(find.descendant(of: dialog, matching: find.text('删除')));
      await tester.pumpAndSettle();
      expect(repo.hasTrash, isFalse);
      expect(repo.notebooks.single.id, live.id);
      expect(repo.folders, isEmpty);
      expect(
        tester
            .widget<IconButton>(
              find.byWidgetPredicate(
                (widget) => widget is IconButton && widget.tooltip == '清空回收站',
              ),
            )
            .onPressed,
        isNull,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'folder-only selection can be cancelled and fits a narrow screen',
    (tester) async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final folder = await repo.createFolder('资料');
      await mount(tester, repo);
      tester.view.physicalSize = const Size(390, 844);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ValueKey('folder-select-${folder.id}')));
      await tester.pumpAndSettle();
      expect(librarySelectionCounts(0, 1), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.byKey(const ValueKey('library-select')));
      await tester.pumpAndSettle();
      expect(find.text('移动'), findsNothing);
      expect(repo.folders.single.deletedAt, isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
    },
  );
}
