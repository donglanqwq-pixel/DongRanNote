import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/ui/editor_screen.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/page_jump_control.dart';

import 'support/font_fixtures.dart';

void main() {
  for (final width in [320.0, 390.0]) {
    for (final dark in [false, true]) {
      for (final scale in [1.0, 1.6]) {
        {
          testWidgets('mobile workspace $width dark=$dark scale=$scale', (
            tester,
          ) async {
            tester.view.physicalSize = Size(width, 844);
            tester.view.devicePixelRatio = 1;
            addTearDown(tester.view.reset);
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
            final created = await repo.createNotebook('笔记与页面');
            final note = created.copyWith(
              pages: [
                for (var i = 0; i < 42; i++)
                  NotePage(
                    id: 'mobile-$i',
                    label: i < 4 ? ['A4', 'A5', '方形', '横向'][i] : '页面 ${i + 1}',
                    width: i == 0
                        ? 595
                        : i == 1
                        ? 420
                        : i == 2
                        ? 600
                        : i == 3
                        ? 842
                        : 600,
                    height: i == 0
                        ? 842
                        : i == 1
                        ? 595
                        : i == 2
                        ? 600
                        : i == 3
                        ? 595
                        : 840,
                  ),
              ],
            );
            await repo.saveNotebook(note);
            final capture = GlobalKey();
            await tester.pumpWidget(
              RepaintBoundary(
                key: capture,
                child: MaterialApp(
                  debugShowCheckedModeBanner: false,
                  theme:
                      buildNoteTheme(dark ? Brightness.dark : Brightness.light)
                          .copyWith(
                            textTheme: buildNoteTheme(
                              dark ? Brightness.dark : Brightness.light,
                            ).textTheme.apply(fontFamily: 'NotoSansSC'),
                          ),
                  home: MediaQuery(
                    data: MediaQueryData(
                      size: Size(width, 844),
                      padding: const EdgeInsets.only(top: 44, bottom: 34),
                      textScaler: TextScaler.linear(scale),
                    ),
                    child: EditorScreen(repository: repo, notebook: note),
                  ),
                ),
              ),
            );
            await tester.pumpAndSettle();
            await tester.ensureVisible(find.byTooltip('更多工具'));
            await tester.tap(find.byTooltip('更多工具'));
            await tester.pumpAndSettle();
            await tester.ensureVisible(find.byTooltip('笔记与页面'));
            await tester.tap(find.byTooltip('笔记与页面'));
            await tester.pumpAndSettle();
            final panel = find.byKey(const ValueKey('editor-utility-panel'));
            expect(tester.getSize(panel).width, 280);
            expect(
              tester.getSize(panel).height,
              closeTo(844 - 44 - 34 - 24, .01),
            );
            expect(find.byTooltip('页面操作'), findsNothing);
            final controls = tester.getRect(
              find.byKey(const ValueKey('page-navigation-controls')),
            );
            final jump = tester.getRect(find.byType(PageJumpControl));
            final nav = tester.getRect(
              find.byKey(const ValueKey('page-navigation-toggle')),
            );
            expect(jump.left, controls.left);
            expect(nav.right, controls.right);
            expect(nav.width, greaterThan(44));
            expect(nav.height, greaterThanOrEqualTo(44 - 1e-6));
            Future<void> shot(String phase) => tester.runAsync(() async {
              final frame =
                  await (capture.currentContext!.findRenderObject()
                          as RenderRepaintBoundary)
                      .toImage();
              final png = (await frame.toByteData(
                format: ui.ImageByteFormat.png,
              ))!.buffer.asUint8List();
              final file = File(
                'artifacts/reports/verification/full-page-navigation-20261117/$width-$dark-$scale-$phase.jpg',
              );
              file.parent.createSync(recursive: true);
              file.writeAsBytesSync(
                img.encodeJpg(img.decodePng(png)!, quality: 84),
              );
              frame.dispose();
            });
            await shot('open');
            expect(find.byTooltip('关闭笔记与页面').hitTestable(), findsOneWidget);
            final padding = tester
                .widget<Padding>(
                  find.byKey(const ValueKey('page-workspace-content-inset')),
                )
                .padding
                .resolve(TextDirection.ltr);
            expect(padding.top, greaterThan(0));
            for (final label in ['适合页面', '缩放 100%', '旋转归零', '页面导航']) {
              expect(
                find
                    .descendant(of: panel, matching: find.text(label))
                    .hitTestable(),
                findsOneWidget,
              );
            }
            expect(
              tester
                  .getCenter(find.byKey(const ValueKey('page-jump-input')))
                  .dx,
              lessThanOrEqualTo(jump.center.dx + 1),
            );
            for (final label in ['适合页面', '视口 100%', '画布归正 0°']) {
              expect(
                find
                    .descendant(of: panel, matching: find.byTooltip(label))
                    .hitTestable(),
                findsOneWidget,
              );
            }

            await tester.tap(find.byTooltip('页面导航'));
            await tester.pumpAndSettle();
            expect(
              tester
                  .getSize(find.byKey(const ValueKey('page-navigation-rail')))
                  .height,
              closeTo(
                tester
                        .getSize(
                          find.byKey(const ValueKey('page-workspace-viewport')),
                        )
                        .height -
                    16,
                .01,
              ),
            );
            await shot('navigation');
            final navigation = find.byKey(
              const ValueKey('page-navigation-rail'),
            );
            final inner = tester
                .widget<ReorderableListView>(find.byType(ReorderableListView))
                .scrollController!;
            final outer = tester
                .widget<SingleChildScrollView>(
                  find.byKey(const ValueKey('page-workspace-scroll')),
                )
                .controller!;
            final bookmarks = find.descendant(
              of: panel,
              matching: find.byTooltip('书签'),
            );
            final bookmarksBefore = tester.getTopLeft(bookmarks).dy;
            await tester.drag(navigation, const Offset(0, -140));
            await tester.pumpAndSettle();
            expect(inner.offset, greaterThan(0));
            expect(outer.offset, 0);
            final innerBeforeOuter = inner.offset;
            await tester.fling(
              find.byKey(const ValueKey('page-workspace-heading')),
              const Offset(0, -180),
              2400,
            );
            await tester.pumpAndSettle();
            expect(outer.offset, greaterThan(0));
            expect(inner.offset, closeTo(innerBeforeOuter, .01));
            expect(tester.getTopLeft(bookmarks).dy, lessThan(bookmarksBefore));
            final settings = find.descendant(
              of: panel,
              matching: find.byTooltip('设置'),
            );
            expect(settings.hitTestable(), findsOneWidget);
            expect(bookmarks.hitTestable(), findsOneWidget);
            await shot('outer-scrolled');
            outer.jumpTo(0);
            inner.jumpTo(0);
            await tester.pumpAndSettle();
            final itemExtent = tester
                .getSize(find.byKey(const ValueKey('mobile-0')))
                .height;
            for (var page = 0; page < 4; page++) {
              inner.jumpTo(itemExtent * page);
              await tester.pumpAndSettle();
              final paper = tester.getRect(
                find.byKey(ValueKey('page-paper-preview-mobile-$page')),
              );
              final title = tester.getRect(
                find.byKey(ValueKey('page-title-drag-mobile-$page')),
              );
              final grip = tester.getRect(
                find.byKey(ValueKey('page-grip-mobile-$page')),
              );
              expect(title.left, closeTo(paper.left, .01));
              expect(title.right, closeTo(paper.right, .01));
              expect(title.top, closeTo(paper.bottom, .01));
              expect(title.height, 44);
              expect(grip.size, const Size(44, 44));
              expect(grip.right, closeTo(paper.right - 2, .01));
              expect(grip.top, closeTo(paper.top + 2, .01));
              expect(
                paper.width / paper.height,
                closeTo(note.pages[page].width / note.pages[page].height, 1e-6),
              );
              if (width == 390 && scale == 1.6) {
                await shot(
                  'paper-${['a4', 'a5', 'square', 'landscape'][page]}',
                );
              }
            }
            inner.jumpTo(0);
            outer.jumpTo(0);
            await tester.pumpAndSettle();

            final thumb = find.byKey(const ValueKey('page-thumbnail-mobile-0'));
            final hold = await tester.startGesture(tester.getCenter(thumb));
            await tester.pump(const Duration(milliseconds: 520));
            expect(find.text('新增页面'), findsNothing);
            await hold.up();
            await tester.pumpAndSettle();
            expect(find.text('新增页面'), findsOneWidget);
            await shot('menu');
            await tester.tapAt(Offset(width - 4, 810));
            await tester.pumpAndSettle();
            final drag = await tester.startGesture(tester.getCenter(thumb));
            await tester.pump(const Duration(milliseconds: 520));
            await drag.moveBy(const Offset(0, 30));
            await tester.pump();
            expect(
              find.byKey(const ValueKey('page-drag-preview')),
              findsOneWidget,
            );
            expect(find.text('新增页面'), findsNothing);
            await shot('held-drag');
            await drag.cancel();
            await tester.pumpAndSettle();
            expect(find.text('新增页面'), findsNothing);
            expect(panel, findsOneWidget);
            expect(tester.takeException(), isNull);
            await tester.pumpWidget(const SizedBox());
            await repo.close();
          });
        }
      }
    }
  }
}
