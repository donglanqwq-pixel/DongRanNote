import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/library_screen.dart';
import 'package:lightweight_notes/ui/note_dialog.dart';

import 'support/library_actions.dart';

void main() {
  // Committed-page decoding and thumbnail workers use the real event loop.
  // Keep pumping the fake animation clock while giving those jobs real time.
  Future<void> settle(WidgetTester tester) async {
    var idleFrames = 0;
    for (var i = 0; i < 250; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      if (!tester.binding.hasScheduledFrame &&
          find.byType(LinearProgressIndicator).evaluate().isEmpty &&
          find.byType(CircularProgressIndicator).evaluate().isEmpty) {
        if (++idleFrames >= 3) return;
      } else {
        idleFrames = 0;
      }
    }
    fail('The library did not settle after worker and animation frames.');
  }

  Future<void> mount(
    WidgetTester tester,
    LibraryRepository repo, {
    bool phone = false,
  }) async {
    tester.view.physicalSize = phone
        ? const Size(390, 844)
        : const Size(1400, 1100);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildNoteTheme(Brightness.light),
        home: LibraryScreen(repository: repo),
      ),
    );
    await settle(tester);
  }

  Future<void> finishSearch(WidgetTester tester) async {
    await tester.pump(const Duration(milliseconds: 250));
    for (
      var i = 0;
      i < 100 && find.byType(LinearProgressIndicator).evaluate().isNotEmpty;
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    await settle(tester);
    expect(find.byType(LinearProgressIndicator), findsNothing);
  }

  for (final mode in ['all', 'favorite', 'recent']) {
    testWidgets('search selection preserves body hits and scope: $mode', (
      tester,
    ) async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final source = await repo.createFolder('课程');
      final matchingFolder = await repo.createFolder('高等数学资料');
      final target = await repo.createFolder('归档');
      final title = await repo.createNotebook('高等数学', folderId: source.id);
      final body = Notebook(
        id: 'body-only',
        title: '课堂补充',
        folderId: source.id,
        pages: [
          NotePage(
            id: 'body-page',
            objects: [
              NoteObject(
                id: 'body-text',
                type: ObjectType.text,
                text: '高等数学与高等数学练习',
                width: 400,
                height: 100,
              ),
            ],
          ),
        ],
      );
      await repo.saveNotebook(body);
      final other = await repo.createNotebook('高等数学未收藏');
      await repo.setFavorites([title.id, body.id], true);
      for (final id in [title.id, body.id]) {
        await repo.markOpened(id);
      }
      await mount(tester, repo);
      if (mode != 'all') {
        await tester.tap(
          find.widgetWithText(ListTile, mode == 'favorite' ? '收藏' : '最近打开'),
        );
        await settle(tester);
      }
      await tester.tap(find.byTooltip('搜索'));
      await settle(tester);
      await tester.enterText(find.byType(TextField), '高等数学');
      await finishSearch(tester);
      await tester.tap(find.byKey(const ValueKey('library-select')));
      await settle(tester);
      expect(find.byKey(ValueKey('note-card-${body.id}')), findsOneWidget);
      expect(find.byKey(ValueKey('note-card-${title.id}')), findsOneWidget);
      expect(
        find.byKey(ValueKey('note-card-${other.id}')),
        mode == 'favorite' ? findsNothing : findsOneWidget,
      );
      await tester.tap(find.text('全选'));
      await settle(tester);
      expect(
        librarySelectionCounts(
          mode == 'favorite' ? 2 : 3,
          mode == 'all' ? 1 : 0,
        ),
        findsOneWidget,
      );
      await tester.tap(find.text('移动'));
      await settle(tester);
      await tester.tap(find.byKey(ValueKey('folder-card-${target.id}')));
      await settle(tester);
      await tester.tap(find.widgetWithText(FilledButton, '移到这里'));
      await settle(tester);
      expect(repo.catalogEntry(body.id)!.folderId, target.id);
      expect(repo.catalogEntry(title.id)!.folderId, target.id);
      expect(
        repo.folder(matchingFolder.id)!.parentId,
        mode == 'all' ? target.id : isNull,
      );
      expect(repo.catalogEntry(other.id)!.favorite, isFalse);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await repo.close();
    });
  }

  testWidgets(
    'favorite creation is visible on return and leaves old notes intact',
    (tester) async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final old = await repo.createNotebook('原笔记');
      await mount(tester, repo);
      await tester.tap(find.widgetWithText(ListTile, '收藏'));
      await settle(tester);
      await tester.tap(find.byTooltip('新建笔记'));
      await settle(tester);
      await tester.enterText(
        find.byKey(const ValueKey('new-note-name')),
        '收藏新笔记',
      );
      await tester.tap(find.widgetWithText(FilledButton, '开始写'));
      await settle(tester);
      final created = repo.catalogEntries.singleWhere(
        (n) => n.title == '收藏新笔记',
      );
      expect(created.favorite, isTrue);
      expect(created.folderId, isNull);
      if (find.byTooltip('返回笔记库').hitTestable().evaluate().isEmpty) {
        await tester.ensureVisible(find.byTooltip('更多工具'));
        await tester.tap(find.byTooltip('更多工具'));
        await settle(tester);
      }
      await tester.ensureVisible(find.byTooltip('返回笔记库'));
      await tester.tap(find.byTooltip('返回笔记库'));
      await settle(tester);
      expect(find.byKey(ValueKey('note-card-${created.id}')), findsOneWidget);
      expect(find.byKey(ValueKey('note-card-${old.id}')), findsNothing);
      expect(repo.catalogEntry(old.id)!.favorite, isFalse);
      expect(repo.catalogEntry(old.id)!.title, old.title);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await repo.close();
    },
  );

  for (final outcome in ['success', 'cancel', 'failure']) {
    testWidgets(
      'drawer creates nested folder without losing location: $outcome',
      (tester) async {
        final store = MemoryKeyValueStore();
        final repo = await LibraryRepository.open(store: store);
        final parent = await repo.createFolder('课程');
        await repo.createFolder('已有目录', parentId: parent.id);
        await mount(tester, repo, phone: true);
        await tester.tap(find.byKey(ValueKey('folder-card-${parent.id}')));
        await settle(tester);
        await tester.tap(find.byTooltip('打开导航'));
        await settle(tester);
        await tester.tap(find.byTooltip('新建文件夹'));
        await settle(tester);
        await tester.enterText(
          find.descendant(
            of: find.byType(NoteDialog),
            matching: find.byType(TextField),
          ),
          '新目录',
        );
        if (outcome == 'failure') store.failNextCommit = true;
        await tester.tap(find.text(outcome == 'cancel' ? '取消' : '确定'));
        await settle(tester);
        final scaffold = tester.state<ScaffoldState>(
          find.byType(Scaffold).first,
        );
        if (outcome == 'success') {
          final created = repo.folders.singleWhere((f) => f.name == '新目录');
          expect(created.parentId, parent.id);
          expect(scaffold.isDrawerOpen, isFalse);
          expect(find.text('课程 / 新目录'), findsWidgets);
          expect(find.text('这里还空着'), findsOneWidget);
        } else {
          expect(repo.folders.where((f) => f.name == '新目录'), isEmpty);
          expect(scaffold.isDrawerOpen, isTrue);
          scaffold.closeDrawer();
          await settle(tester);
          expect(find.text('课程'), findsWidgets);
          expect(
            find.byKey(const ValueKey('library-folder-up')),
            findsOneWidget,
          );
        }
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await repo.close();
      },
    );
  }
}
