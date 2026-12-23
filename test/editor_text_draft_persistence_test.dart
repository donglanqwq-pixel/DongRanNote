import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/platform/close_guard.dart';
import 'package:lightweight_notes/ui/editor_screen.dart';
import 'package:lightweight_notes/ui/editor_dialogs.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';

final _field = find.byKey(const ValueKey('text-content'));

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Future<void> _insert(WidgetTester tester) async {
  if (find.byTooltip('插入文字').evaluate().isEmpty) {
    await _tap(tester, find.byTooltip('更多工具'));
  }
  await _tap(tester, find.byTooltip('插入文字'));
}

Future<void> _mount(
  WidgetTester tester,
  LibraryRepository repo,
  Notebook note,
) async {
  await tester.pumpWidget(
    MaterialApp(
      home: EditorScreen(repository: repo, notebook: note),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _unmount(WidgetTester tester) async {
  await appCloseGuards.prepareToClose();
  await tester.pumpWidget(const SizedBox());
  await tester.pumpAndSettle();
}

void main() {
  test(
    'draft round trip preserves an existing large font and reverse selection',
    () {
      final draft = TextDialogDraft(null)
        ..value = const TextEditingValue(
          text: '已有格式',
          selection: TextSelection(baseOffset: 4, extentOffset: 1),
        )
        ..fontSize = 150
        ..family = 'serif'
        ..align = 'right'
        ..color = 0xff123456
        ..bold = true;
      final restored = TextDialogDraft.fromJson(draft.toJson());
      expect(restored.value, draft.value);
      expect(restored.toJson(), draft.toJson());
    },
  );

  testWidgets('draft writes debounce and failed close retains pending input', (
    tester,
  ) async {
    final store = MemoryKeyValueStore();
    final repo = await LibraryRepository.open(store: store);
    final note = await repo.createNotebook('草稿保存失败');
    await _mount(tester, repo, note);
    await _insert(tester);
    await tester.enterText(_field, '第一段');
    await tester.enterText(_field, '第一段第二段');
    expect(await repo.readNotebookTextDrafts(note.id), isNull);
    await tester.pump(const Duration(milliseconds: 300));
    await repo.flush();
    expect(await repo.readNotebookTextDrafts(note.id), isNotNull);
    expect(repo.notebook(note.id)!.pages.first.objects, isEmpty);
    await tester.enterText(_field, '尚未保存的最后一段');
    store.failNextCommit = true;
    await expectLater(appCloseGuards.prepareToClose(), throwsStateError);
    expect(appCloseGuards.hasPendingChanges, isTrue);
    expect(tester.widget<TextField>(_field).controller!.text, '尚未保存的最后一段');
    await _unmount(tester);
    await _mount(tester, repo, repo.notebook(note.id)!);
    await _insert(tester);
    expect(tester.widget<TextField>(_field).controller!.text, '尚未保存的最后一段');
    await _tap(tester, find.text('取消'));
    await _unmount(tester);
    await repo.close();
  });

  testWidgets(
    'dismissed text survives leaving the note and reopening storage',
    (tester) async {
      final store = MemoryKeyValueStore();
      var repo = await LibraryRepository.open(store: store);
      final note = await repo.createNotebook('文字草稿');
      await tester.pumpWidget(NotesApp(repository: repo));
      await tester.pumpAndSettle();
      await _tap(tester, find.text('文字草稿'));
      await _insert(tester);
      await tester.enterText(_field, '尚未提交的草稿');
      final controller = tester.widget<TextField>(_field).controller!;
      controller.selection = const TextSelection(
        baseOffset: 1,
        extentOffset: 5,
      );
      await _tap(tester, find.byTooltip('粗体'));
      await _tap(tester, find.byTooltip('插入文字'));
      expect(_field, findsNothing);
      await _tap(tester, find.byTooltip('返回笔记库'));
      expect(repo.notebook(note.id)!.pages.first.objects, isEmpty);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      await repo.close();
      repo = await LibraryRepository.open(store: store);
      await _mount(tester, repo, repo.notebook(note.id)!);
      await _insert(tester);
      final recovered = tester.widget<TextField>(_field).controller!;
      expect(recovered.text, '尚未提交的草稿');
      expect(
        recovered.selection,
        const TextSelection(baseOffset: 1, extentOffset: 5),
      );
      expect(
        tester
            .widget<IconButton>(
              find.ancestor(
                of: find.byTooltip('粗体'),
                matching: find.byType(IconButton),
              ),
            )
            .isSelected,
        isTrue,
      );
      expect(repo.notebook(note.id)!.pages.first.objects, isEmpty);
      await _tap(tester, find.text('取消'));
      await _unmount(tester);
      await repo.close();
    },
  );

  for (final complete in [false, true]) {
    testWidgets(
      'explicit ${complete ? 'complete' : 'cancel'} never revives a draft',
      (tester) async {
        final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
        final note = await repo.createNotebook('明确操作');
        await _mount(tester, repo, note);
        await _insert(tester);
        await tester.enterText(_field, '已经处理');
        await _tap(tester, find.text(complete ? '完成' : '取消'));
        await _unmount(tester);
        final saved = repo.notebook(note.id)!;
        expect(
          saved.pages.first.objects.map((o) => o.text),
          complete ? ['已经处理'] : isEmpty,
        );
        expect(await repo.readNotebookTextDrafts(note.id), isNull);
        await _mount(tester, repo, saved);
        tester
            .widget<NoteCanvas>(find.byType(NoteCanvas))
            .editor
            .clearSelection();
        await tester.pumpAndSettle();
        await _insert(tester);
        expect(tester.widget<TextField>(_field).controller!.text, isEmpty);
        await _tap(tester, find.text('取消'));
        await _unmount(tester);
        await repo.close();
      },
    );
  }

  testWidgets(
    'existing-object edits remain drafts and never enter another note',
    (tester) async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final first = await repo.createNotebook('甲');
      final second = await repo.createNotebook('乙');
      final object = NoteObject(
        id: 'same-text-id',
        type: ObjectType.text,
        text: '正文',
      );
      final note = first.copyWith(
        pages: [
          first.pages.first.copyWith(objects: [object]),
        ],
      );
      await repo.saveNotebook(note);
      await repo.saveNotebook(
        second.copyWith(
          pages: [
            second.pages.first.copyWith(objects: [object]),
          ],
        ),
      );
      await _mount(tester, repo, note);
      tester.widget<NoteCanvas>(find.byType(NoteCanvas)).editor.selectIds([
        object.id,
      ]);
      await tester.pumpAndSettle();
      await _tap(tester, find.byTooltip('编辑文字'));
      await tester.enterText(_field, '未提交修改');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      await _unmount(tester);
      expect(repo.notebook(first.id)!.pages.first.objects.single.text, '正文');
      await _mount(tester, repo, repo.notebook(second.id)!);
      tester.widget<NoteCanvas>(find.byType(NoteCanvas)).editor.selectIds([
        object.id,
      ]);
      await tester.pumpAndSettle();
      await _tap(tester, find.byTooltip('编辑文字'));
      expect(tester.widget<TextField>(_field).controller!.text, '正文');
      await _tap(tester, find.text('取消'));
      await _unmount(tester);
      await _mount(tester, repo, repo.notebook(first.id)!);
      tester.widget<NoteCanvas>(find.byType(NoteCanvas)).editor.selectIds([
        object.id,
      ]);
      await tester.pumpAndSettle();
      await _tap(tester, find.byTooltip('编辑文字'));
      expect(tester.widget<TextField>(_field).controller!.text, '未提交修改');
      await _tap(tester, find.text('完成'));
      await _unmount(tester);
      expect(repo.notebook(first.id)!.pages.first.objects.single.text, '未提交修改');
      expect(await repo.readNotebookTextDrafts(first.id), isNull);
      await repo.close();
    },
  );

  testWidgets('tool switch and window close drain an active text draft', (
    tester,
  ) async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    final note = await repo.createNotebook('关闭窗口');
    await _mount(tester, repo, note);
    await _insert(tester);
    await tester.enterText(_field, '切换后继续');
    await _tap(tester, find.byTooltip('调笔'));
    expect(_field, findsNothing);
    await _unmount(tester);
    await _mount(tester, repo, repo.notebook(note.id)!);
    await _insert(tester);
    expect(tester.widget<TextField>(_field).controller!.text, '切换后继续');
    await tester.enterText(_field, '窗口仍打开时的最后输入');
    await _unmount(tester);
    await _mount(tester, repo, repo.notebook(note.id)!);
    await _insert(tester);
    expect(tester.widget<TextField>(_field).controller!.text, '窗口仍打开时的最后输入');
    await _tap(tester, find.text('取消'));
    await _unmount(tester);
    await repo.close();
  });
}
