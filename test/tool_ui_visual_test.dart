import 'support/test_frame.dart';
import 'support/test_view.dart';
import 'support/font_fixtures.dart';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/ui/input_tool_button.dart';

void main() {
  for (final width in [390.0, 1100.0]) {
    for (final theme in ['light', 'dark']) {
      testWidgets('tool surfaces $width $theme', (tester) async {
        await tester.runAsync(loadTestFonts);
        tester.useView(Size(width, 850));
        final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
        await repo.saveSettings({'theme': theme});
        await repo.createNotebook('工具界面验收');
        final boundary = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: NotesApp(repository: repo),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('工具界面验收'));
        await tester.pumpAndSettle();
        Future<void> tap(String tip) async {
          await tester.ensureVisible(find.byTooltip(tip));
          await tester.pumpAndSettle();
          await tester.tap(find.byTooltip(tip));
          await tester.pumpAndSettle();
        }

        Future<void> shot(String name) async {
          expect(tester.takeException(), isNull);
          await tester.runAsync(() async {
            await saveTestFrame(
              boundary,
              'artifacts/reports/verification/donglan/ui351-$theme-${width.toInt()}-$name.png',
            );
          });
        }

        await tap('更多工具');
        await shot('rows');
        await tap('笔记与页面');
        await shot('sidebar');
        await tap('关闭笔记与页面');
        final pen = find.byWidgetPredicate(
          (widget) => widget is InputToolButton && widget.label == '书写笔',
        );
        await tester.ensureVisible(pen);
        final hold = await tester.startGesture(tester.getCenter(pen));
        await tester.pump(const Duration(milliseconds: 250));
        await hold.up();
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('toolbar-property-bar')),
          findsOneWidget,
        );
        await shot('brush');
        await tester.tapAt(Offset(width - 12, 838));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('toolbar-property-bar')),
          findsNothing,
        );
        if (find.byTooltip('收起工具栏').evaluate().isEmpty) {
          await tap('更多工具');
        }
        await tap('收起工具栏');
        await shot('ball');
        await tap('展开工具栏');
        await repo.saveSettings({
          'toolbarDock': 'left',
          'toolbarX': null,
          'toolbarY': null,
        });
        await tester.pumpAndSettle();
        await shot('vertical');
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        await repo.close();
      });
    }
  }
}
