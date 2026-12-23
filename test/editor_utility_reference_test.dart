import 'dart:math' as math;

import 'support/font_fixtures.dart';

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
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
          tester.view.physicalSize = Size(width, 844);
          tester.view.devicePixelRatio = 1;
          tester.view.padding = const FakeViewPadding(top: 44, bottom: 34);
          tester.view.viewPadding = const FakeViewPadding(top: 44, bottom: 34);
          tester.platformDispatcher.textScaleFactorTestValue = 1.6;
          addTearDown(tester.view.reset);
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          await tester.runAsync(() async {
            for (final font in {
              'NotoSansSC': 'assets/fonts/NotoSansSC-Regular.ttf',
              'packages/lucide_icons_flutter/Lucide':
                  'packages/lucide_icons_flutter/assets/lucide.ttf',
            }.entries) {
              await (FontLoader(
                font.key,
              )..addFont(loadFontFixture(font.value))).load();
            }
          });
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
            final image =
                await (boundary.currentContext!.findRenderObject()
                        as RenderRepaintBoundary)
                    .toImage();
            final bytes = (await image.toByteData(
              format: ui.ImageByteFormat.png,
            ))!.buffer.asUint8List();
            final file = File(
              'artifacts/reports/verification/library-reference/utility/$width-$theme-$phase.jpg',
            );
            await file.parent.create(recursive: true);
            await file.writeAsBytes(
              img.encodeJpg(img.decodePng(bytes)!, quality: 83),
            );
            image.dispose();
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
          expect(
            tester.getSize(rail).height,
            closeTo(
              math.min(
                canvas.editor.notebook.pages.length * 246.0,
                tester
                        .getSize(
                          find.byKey(const ValueKey('page-workspace-viewport')),
                        )
                        .height -
                    (width < 600 ? 16 : 24),
              ),
              .01,
            ),
          );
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
