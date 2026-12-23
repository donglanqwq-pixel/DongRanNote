import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/interaction.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';
import 'package:lightweight_notes/ui/note_menu.dart';

void main() {
  Future<LibraryRepository> openEditor(
    WidgetTester tester,
    Size size, {
    MemoryKeyValueStore? store,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final repo = await LibraryRepository.open(
      store: store ?? MemoryKeyValueStore(),
    );
    await repo.createNotebook('沉浸书写');
    await tester.pumpWidget(NotesApp(repository: repo));
    await tester.pumpAndSettle();
    await tester.tap(find.text('沉浸书写'));
    await tester.pumpAndSettle();
    return repo;
  }

  Future<void> closeEditor(WidgetTester tester, LibraryRepository repo) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    await repo.close();
  }

  for (final tool in ['圈选', '移动']) {
    testWidgets(
      '$tool inline properties preserve selection and save assignments immediately',
      (tester) async {
        final store = MemoryKeyValueStore();
        final repo = await openEditor(
          tester,
          const Size(1100, 850),
          store: store,
        );
        final canvas = tester.widget<NoteCanvas>(find.byType(NoteCanvas));
        final before = canvas.coordinator.pencilTool;
        Future<void> open() async {
          await tester.ensureVisible(find.byTooltip('更多工具'));
          await tester.tap(find.byTooltip('更多工具'));
          await tester.pumpAndSettle();
          await tester.ensureVisible(find.byTooltip(tool));
          await tester.longPress(find.byTooltip(tool));
          await tester.pumpAndSettle();
        }

        await open();
        expect(find.byType(AlertDialog), findsNothing);
        expect(canvas.coordinator.pencilTool, before);
        await tester.tap(find.byTooltip('收起工具属性'));
        await tester.pumpAndSettle();
        expect(repo.settings['fingerTool'], isNull);
        await open();
        tester
            .widget<NoteMenuButton<InputTool>>(
              find.byType(NoteMenuButton<InputTool>).last,
            )
            .onSelected!(InputTool.disabled);
        await tester.pump();
        expect(canvas.coordinator.fingerTool, InputTool.disabled);
        expect(canvas.coordinator.pencilTool, before);
        await tester.pump(const Duration(milliseconds: 200));
        await tester.pumpAndSettle();
        expect(repo.settings['fingerTool'], 'disabled');
        await closeEditor(tester, repo);
        final reopened = await LibraryRepository.open(store: store);
        expect(reopened.settings['fingerTool'], 'disabled');
        await reopened.close();
      },
    );
  }
  testWidgets(
    'input save failure retains pending choice and retries on closing properties',
    (tester) async {
      final store = MemoryKeyValueStore();
      final repo = await openEditor(
        tester,
        const Size(1100, 850),
        store: store,
      );
      await repo.saveSettings({'fingerTool': 'move'});
      await tester.pumpAndSettle();
      final canvas = tester.widget<NoteCanvas>(find.byType(NoteCanvas));
      final before = canvas.coordinator.pencilTool;
      await tester.ensureVisible(find.byTooltip('更多工具'));
      await tester.tap(find.byTooltip('更多工具'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byTooltip('圈选'));
      await tester.longPress(find.byTooltip('圈选'));
      await tester.pumpAndSettle();
      store.failNextCommit = true;
      tester
          .widget<NoteMenuButton<InputTool>>(
            find.byType(NoteMenuButton<InputTool>).last,
          )
          .onSelected!(InputTool.disabled);
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();
      expect(canvas.coordinator.pencilTool, before);
      expect(canvas.coordinator.fingerTool, InputTool.disabled);
      expect(repo.settings['fingerTool'], 'move');
      expect(find.text('工具属性未保存，请重试'), findsOneWidget);
      await tester.tap(find.byTooltip('收起工具属性'));
      await tester.pumpAndSettle();
      expect(repo.settings['fingerTool'], 'disabled');
      await closeEditor(tester, repo);
    },
  );
}
