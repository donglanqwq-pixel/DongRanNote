import 'support/test_view.dart';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/ui/editor_screen.dart';
import 'package:lightweight_notes/ui/note_menu.dart';

void main() {
  testWidgets(
    'document utilities use a compact sidebar without dropping actions',
    (tester) async {
      tester.useView(const Size(1100, 850));
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final note = await repo.createNotebook('侧栏测试');
      await tester.pumpWidget(
        MaterialApp(
          home: EditorScreen(repository: repo, notebook: note),
        ),
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byTooltip('更多工具'));
      await tester.tap(find.byTooltip('更多工具'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byTooltip('笔记与页面'));
      await tester.tap(find.byTooltip('笔记与页面'));
      final panel = find.byKey(const ValueKey('editor-utility-panel'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 64));
      final glass = find.descendant(
        of: panel,
        matching: find.byType(NoteGlassSurface),
      );
      expect(
        tester.widget<NoteGlassSurface>(glass).reveal,
        inExclusiveRange(0, 1),
      );
      expect(
        tester
            .widget<BackdropFilter>(
              find.descendant(of: glass, matching: find.byType(BackdropFilter)),
            )
            .enabled,
        isTrue,
      );
      await tester.pumpAndSettle();
      expect(tester.getSize(panel).width, equals(340));
      expect(tester.getRect(panel).bottom, lessThanOrEqualTo(838));
      // The title itself and the explicit rename action are both interactive.
      expect(
        find.descendant(of: panel, matching: find.byTooltip('重命名笔记')),
        findsNWidgets(2),
      );
      for (final label in ['搜索文字 / PDF', '导出可编辑笔记', '页面导航', '设置']) {
        expect(
          find.descendant(of: panel, matching: find.byTooltip(label)),
          findsOneWidget,
        );
      }
      expect(find.text('侧栏测试'), findsOneWidget);
      await tester.tap(find.byTooltip('关闭笔记与页面'));
      await tester.pumpAndSettle();
      expect(panel, findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await repo.close();
    },
  );
}
