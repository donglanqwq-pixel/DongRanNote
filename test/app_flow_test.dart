import 'support/editor_navigation.dart';
import 'support/library_actions.dart';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/ui/note_dialog.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const clipboardChannel = MethodChannel('lightweight_notes/files');
  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          clipboardChannel,
          (call) async =>
              call.method == 'clipboardRevision' ? 'system:initial' : null,
        );
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(clipboardChannel, null);
  });
  testWidgets(
    'library create -> stylus ink -> editable text -> cross-page copy -> restart',
    (tester) async {
      tester.view.physicalSize = const Size(1500, 1100);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final store = MemoryKeyValueStore();
      final repo = await LibraryRepository.open(store: store);
      await tester.pumpWidget(NotesApp(repository: repo));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('新建笔记'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.descendant(
          of: find.byType(NoteDialog),
          matching: find.byType(TextField),
        ),
        '课堂笔记',
      );
      await tester.tap(
        find.descendant(
          of: find.byType(NoteDialog),
          matching: find.text('开始写'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('note-canvas')), findsOneWidget);
      final editor = tester.widget<NoteCanvas>(find.byType(NoteCanvas)).editor;
      final rect = tester.getRect(find.byKey(const ValueKey('note-canvas')));
      final gesture = await tester.createGesture(
        kind: PointerDeviceKind.stylus,
        pointer: 7,
      );
      await gesture.down(rect.center - const Offset(80, 0));
      await gesture.moveBy(const Offset(30, 10));
      await gesture.moveBy(const Offset(40, -10));
      await gesture.up();
      await tester.pumpAndSettle();
      expect(
        editor.notebook.pages.first.objects.where(
          (o) => o.type == ObjectType.ink,
        ),
        hasLength(1),
      );
      await tester.tap(find.byTooltip('更多工具'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('插入文字'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('text-content')),
        '可编辑的中文文字',
      );
      await tester.tap(find.text('完成'));
      await tester.pumpAndSettle();
      final original = editor.notebook.pages.first.objects.singleWhere(
        (o) => o.type == ObjectType.text,
      );
      await tester.tap(find.byTooltip('复制到笔记内剪贴板'));
      await tester.pumpAndSettle();
      final workspace = find.byTooltip('笔记与页面');
      if (workspace.evaluate().isEmpty) {
        await tester.tap(find.byTooltip('更多工具'));
        await tester.pumpAndSettle();
      }
      await tester.ensureVisible(workspace);
      await tester.pumpAndSettle();
      await tester.tap(workspace);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('页面导航'));
      await tester.pumpAndSettle();
      final thumb = find.byKey(
        ValueKey('page-thumbnail-${editor.notebook.pages.first.id}'),
      );
      await tester.ensureVisible(thumb);
      await tester.longPress(thumb);
      await tester.pumpAndSettle();
      await tester.tap(find.text('新增页面').last);
      await tester.pumpAndSettle();
      expect(editor.pageIndex, 1);
      final closeWorkspace = find.byTooltip('关闭笔记与页面');
      await tester.ensureVisible(closeWorkspace);
      await tester.pumpAndSettle();
      expect(closeWorkspace.hitTestable(), findsOneWidget);
      await tester.tap(closeWorkspace);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('editor-utility-panel')), findsNothing);
      await tester.tap(
        find.descendant(
          of: find.byKey(const ValueKey('toolbar-secondary-actions')),
          matching: find.byTooltip('粘贴'),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        editor.notebook.pages.where((p) => !p.automaticBlank),
        hasLength(2),
      );
      expect(
        editor.notebook.pages.where((p) => p.automaticBlank && p.isBlank),
        hasLength(2),
      );
      final pasted = editor.notebook.pages[1].objects.single;
      expect(pasted.text, original.text);
      expect(pasted.id, isNot(original.id));
      await tester.tap(find.byTooltip('撤销'));
      await tester.pumpAndSettle();
      expect(editor.notebook.pages[1].objects, isEmpty);
      await tester.tap(find.byTooltip('重做'));
      await tester.pumpAndSettle();
      await tapReturnToLibrary(tester);
      await tester.pumpAndSettle();
      expect(find.text('课堂笔记'), findsOneWidget);
      expect(repo.notebooks.single.pages[0].objects, hasLength(2));
      expect(repo.notebooks.single.pages[1].objects.single.text, '可编辑的中文文字');
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      final reopened = await LibraryRepository.open(store: store);
      expect(reopened.notebooks.single.pages[0].objects, hasLength(2));
      expect(
        reopened.notebooks.single.pages[1].objects.single.text,
        '可编辑的中文文字',
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'library search, rename, recycle and restore keep editable content',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final mechanics = await repo.createNotebook('力学课堂');
      await repo.createNotebook('旅行草稿');
      await tester.pumpWidget(NotesApp(repository: repo));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('搜索'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '力学');
      // Search reads pages asynchronously after its debounce; a settling pump
      // alone cannot complete the underlying I/O in the widget test clock.
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 25)),
        );
        if (find.byType(LinearProgressIndicator).evaluate().isEmpty) break;
      }
      await tester.pumpAndSettle();
      expect(find.byType(LinearProgressIndicator), findsNothing);
      final result = find.byKey(const ValueKey('search-hit-0'));
      expect(result, findsOneWidget);
      expect(tester.widget<ListTile>(result).title, isA<Text>());
      expect((tester.widget<ListTile>(result).title! as Text).data, '力学课堂');
      expect(find.text('旅行草稿'), findsNothing);
      // Results open the matching page; card actions belong to the library grid.
      await tester.tap(find.byTooltip('清除搜索'));
      await tester.pumpAndSettle();
      expect(find.byKey(ValueKey('note-card-${mechanics.id}')), findsOneWidget);
      await openLibraryCardMenu(
        tester,
        find.byKey(ValueKey('note-card-${mechanics.id}')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('重命名'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.descendant(
          of: find.byType(NoteDialog),
          matching: find.byType(TextField),
        ),
        '力学复习',
      );
      await tester.tap(find.text('确定'));
      await tester.pumpAndSettle();
      expect(find.text('力学复习'), findsOneWidget);
      await openLibraryCardMenu(
        tester,
        find.byKey(ValueKey('note-card-${mechanics.id}')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('删除'));
      await tester.pumpAndSettle();
      expect(find.text('力学复习'), findsNothing);
      await tester.tap(find.text('回收站'));
      await tester.pumpAndSettle();
      expect(find.text('力学复习'), findsOneWidget);
      await openLibraryCardMenu(
        tester,
        find.byKey(ValueKey('note-card-${mechanics.id}')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('恢复'));
      await tester.pumpAndSettle();
      expect(repo.notebooks.where((n) => n.deletedAt != null), isEmpty);
      await tester.tap(find.text('主文件夹'));
      await tester.pumpAndSettle();
      expect(find.byKey(ValueKey('note-card-${mechanics.id}')), findsOneWidget);
      expect(find.text('力学复习'), findsOneWidget);
      expect(find.text('旅行草稿'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('narrow library and editor do not overflow', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    await repo.createNotebook('窄屏笔记');
    await tester.pumpWidget(NotesApp(repository: repo));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('窄屏笔记'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.ensureVisible(find.byTooltip('更多工具'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('更多工具'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byTooltip('笔记与页面'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('笔记与页面'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byTooltip('纸张样式'));
    await tester.tap(find.byTooltip('纸张样式'));
    await tester.pumpAndSettle();
    expect(find.text('应用到'), findsOneWidget);
    expect(tester.takeException(), isNull);
    final closePanel = find.byTooltip('关闭笔记与页面');
    await tester.ensureVisible(closePanel);
    await tester.pumpAndSettle();
    await tester.tap(closePanel);
    await tester.pumpAndSettle();
    expect(closePanel, findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });
}
