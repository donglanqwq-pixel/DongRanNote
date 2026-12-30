import 'support/test_frame.dart';
import 'support/test_view.dart';
import 'support/font_fixtures.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';

void main() {
  for (final width in [320.0, 390.0, 1180.0]) {
    for (final theme in ['light', 'dark']) {
      testWidgets(
        'reference utilities keep actions open and hide whole toolbar $width $theme',
        (tester) async {
          tester.useView(
            Size(width, 844),
            safeArea: const FakeViewPadding(top: 44, bottom: 34),
            textScale: 1.6,
          );
          await tester.runAsync(loadTestFonts);
          final repo = await LibraryRepository.open(
            store: MemoryKeyValueStore(),
          );
          await repo.saveSettings({'theme': theme});
          await repo.createNotebook('页面操作验收');
          final boundary = GlobalKey();
          await tester.pumpWidget(
            RepaintBoundary(
              key: boundary,
              child: NotesApp(repository: repo),
            ),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.text('页面操作验收'));
          await tester.pumpAndSettle();
          final panel = find.byKey(const ValueKey('editor-utility-panel'));
          final rail = find.byKey(const ValueKey('page-navigation-rail'));
          final canvas = tester.widget<NoteCanvas>(find.byType(NoteCanvas));
          Future<void> more() async {
            await tester.ensureVisible(find.byTooltip('更多工具'));
            await tester.tap(find.byTooltip('更多工具'));
            await tester.pumpAndSettle();
          }

          Future<void> action(String name) async {
            final target = find
                .descendant(of: panel, matching: find.byTooltip(name))
                .first;
            await tester.ensureVisible(target);
            await tester.tap(target);
            await tester.pumpAndSettle();
          }

          Future<void> capture(String phase) => tester.runAsync(() async {
            await saveTestFrame(
              boundary,
              'artifacts/reports/verification/library-reference/utility/$width-$theme-$phase.jpg',
              jpegQuality: 83,
            );
          });
          await more();
          await tester.ensureVisible(find.byTooltip('笔记与页面'));
          await tester.tap(find.byTooltip('笔记与页面'));
          await tester.pumpAndSettle();
          expect(tester.getRect(panel).top, closeTo(56, .01));
          expect(
            find.descendant(of: panel, matching: find.byTooltip('适合页面')),
            findsOneWidget,
          );
          expect(tester.getSize(panel).width, width < 600 ? 280 : 340);
          final close = find.descendant(
            of: panel,
            matching: find.byTooltip('关闭笔记与页面'),
          );
          expect(tester.getSize(close), const Size(44, 44));
          await capture('open');
          await action('适合页面');
          expect(panel, findsOneWidget);
          await action('重命名笔记');
          await tester.enterText(find.byType(TextField).last, '改名后仍可操作');
          await tester.tap(find.text('确定'));
          await tester.pumpAndSettle();
          expect(panel, findsOneWidget);
          expect(canvas.editor.notebook.title, '改名后仍可操作');
          await action('视口 100%');
          await tester.pumpAndSettle();
          expect(panel, findsOneWidget);
          expect(canvas.viewport.scale, closeTo(1, .001));
          await action('页面导航');
          expect(panel, findsOneWidget);
          expect(rail, findsOneWidget);
          expect(
            tester.getRect(rail).left,
            greaterThan(tester.getRect(panel).left),
          );
          expect(tester.getRect(rail).right, lessThanOrEqualTo(width - 12));
          // A blank notebook has automatic spare pages, but the rail only
          // shows the current page until one of those pages contains ink.
          expect(canvas.editor.notebook.pages.length, greaterThan(1));
          expect(tester.getSize(rail).height, closeTo(246, .01));
          await capture('pages');
          await tester.tap(find.byKey(const ValueKey('page-jump-next')));
          await tester.pumpAndSettle();
          expect(panel, findsOneWidget);
          expect(canvas.editor.pageIndex, 1);
          await action('页面导航');
          await tester.pumpAndSettle();
          expect(panel, findsOneWidget);
          expect(rail.hitTestable(), findsNothing);
          await tester.ensureVisible(find.byTooltip('收起工具栏'));
          await tester.tap(find.byTooltip('收起工具栏'));
          await tester.pumpAndSettle();
          expect(panel, findsNothing);
          expect(
            find.byKey(const ValueKey('collapsed-toolbar-ball')),
            findsOneWidget,
          );
          await tester.tap(find.byTooltip('展开工具栏'));
          await tester.pumpAndSettle();
          await more();
          await tester.ensureVisible(find.byTooltip('收起工具栏'));
          await tester.tap(find.byTooltip('收起工具栏'));
          await tester.pumpAndSettle();
          expect(
            find.byKey(const ValueKey('collapsed-toolbar-ball')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey('toolbar-secondary-actions')),
            findsNothing,
          );
          await capture('collapsed');
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox());
          await repo.close();
        },
      );
    }
  }
}
