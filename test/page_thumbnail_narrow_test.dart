import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/editor_screen.dart';

import 'support/font_fixtures.dart';

void main() {
  for (final width in [320.0, 390.0]) {
    for (final dark in [false, true]) {
      testWidgets(
        'narrow paper title stays within 100x1000 and 100x20000 previews $width dark=$dark',
        (tester) async {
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
          final created = await repo.createNotebook('细长纸张标题');
          final note = created.copyWith(
            pages: [
              NotePage(id: 'normal', width: 595, height: 842, label: 'A4 基准页'),
              NotePage(
                id: 'tall-1000',
                width: 100,
                height: 1000,
                label: '100 × 1000 窄长纸完整页名',
                bookmarked: true,
              ),
              NotePage(
                id: 'tall-20000',
                width: 100,
                height: 20000,
                label: '100 × 20000 极窄纸完整页名',
                bookmarked: true,
              ),
              NotePage(id: 'last', width: 600, height: 600),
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
                    buildNoteTheme(
                      dark ? Brightness.dark : Brightness.light,
                      seed: const Color(0xff7d56ad).toARGB32(),
                    ).copyWith(
                      textTheme: buildNoteTheme(
                        dark ? Brightness.dark : Brightness.light,
                      ).textTheme.apply(fontFamily: 'NotoSansSC'),
                    ),
                home: MediaQuery(
                  data: MediaQueryData(
                    size: Size(width, 844),
                    padding: const EdgeInsets.only(top: 44, bottom: 34),
                    textScaler: TextScaler.linear(1.6),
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
          await tester.tap(find.byTooltip('页面导航'));
          await tester.pumpAndSettle();
          final list = tester.widget<ReorderableListView>(
            find.byType(ReorderableListView),
          );
          final inner = list.scrollController!;
          final extent = tester
              .getSize(find.byKey(const ValueKey('normal')))
              .height;
          Future<void> shot(
            String page,
            String phase,
          ) => tester.runAsync(() async {
            final frame =
                await (capture.currentContext!.findRenderObject()
                        as RenderRepaintBoundary)
                    .toImage();
            final png = (await frame.toByteData(
              format: ui.ImageByteFormat.png,
            ))!.buffer.asUint8List();
            final file = File(
              'artifacts/reports/verification/narrow-page-thumbnail-20261117/$width-$dark-$page-$phase.jpg',
            );
            file.parent.createSync(recursive: true);
            file.writeAsBytesSync(
              img.encodeJpg(img.decodePng(png)!, quality: 85),
            );
            frame.dispose();
          });
          for (var index = 0; index < 3; index++) {
            final page = note.pages[index];
            inner.jumpTo(index * extent);
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);
            final paper = tester.getRect(
              find.byKey(ValueKey('page-paper-preview-${page.id}')),
            );
            final rim = tester.widget<AnimatedContainer>(
              find.byKey(ValueKey('page-rim-${page.id}')),
            );
            final outline = rim.foregroundDecoration! as BoxDecoration;
            final primary = Theme.of(
              tester.element(find.byKey(ValueKey('page-rim-${page.id}'))),
            ).colorScheme.primary;
            final border = outline.border! as Border;
            expect(
              border.top.color,
              index == 0 ? primary : primary.withValues(alpha: .44),
            );
            final clip = tester.widget<ClipRRect>(
              find
                  .ancestor(
                    of: find.byKey(ValueKey('page-rim-${page.id}')),
                    matching: find.byType(ClipRRect),
                  )
                  .first,
            );
            expect(clip.borderRadius, outline.borderRadius);
            expect(border.top.width, greaterThan(0));
            expect(border.top.width, lessThanOrEqualTo(paper.width / 3 + 1e-9));
            final title = find.byKey(ValueKey('page-title-drag-${page.id}'));
            final titleRect = tester.getRect(title);
            final grip = find.byKey(ValueKey('page-grip-${page.id}'));
            final gripRect = tester.getRect(grip);
            expect(titleRect.left, closeTo(paper.left, .001));
            expect(titleRect.right, closeTo(paper.right, .001));
            expect(titleRect.height, 44);
            expect(
              paper.width / paper.height,
              closeTo(page.width / page.height, 1e-8),
            );
            expect(
              gripRect.width,
              closeTo((paper.width / 2 - 2).clamp(0, 44), .001),
            );
            expect(
              gripRect.height,
              closeTo((paper.height - 2).clamp(0, 44), .001),
            );
            expect(gripRect.right, closeTo(paper.right - 2, .001));
            expect(gripRect.top, closeTo(paper.top + 2, .001));
            final icon = tester.widget<Icon>(
              find.descendant(
                of: grip,
                matching: find.byIcon(LucideIcons.gripVertical),
              ),
            );
            expect(icon.size, 14);
            final fullTitle = '${index + 1} · ${page.label}';
            final semantics = tester.widget<Semantics>(
              find.byKey(ValueKey('page-title-label-${page.id}')),
            );
            expect(semantics.properties.label, fullTitle);
            final tooltip = find.descendant(
              of: title,
              matching: find.byType(Tooltip),
            );
            expect(tester.widget<Tooltip>(tooltip).message, fullTitle);
            final text = tester.widget<Text>(
              find.descendant(of: title, matching: find.text(fullTitle)),
            );
            expect(text.style!.fontSize, 14);
            if (index == 0) await shot(page.id, 'theme-rim');
            if (index > 0) {
              expect(paper.width, lessThan(44));
              await shot(page.id, 'row');
              final labelsBefore = find
                  .text(fullTitle, findRichText: true)
                  .evaluate()
                  .length;
              final mouse = await tester.createGesture(
                kind: PointerDeviceKind.mouse,
              );
              await mouse.addPointer(location: const Offset(0, 0));
              await mouse.moveTo(tester.getCenter(title));
              await tester.pump(const Duration(milliseconds: 700));
              await tester.pumpAndSettle();
              expect(
                find.text(fullTitle, findRichText: true).evaluate().length,
                greaterThan(labelsBefore),
              );
              await shot(page.id, 'tooltip');
              await mouse.removePointer();
              Tooltip.dismissAllToolTips();
              await tester.pumpAndSettle();
              final hold = await tester.startGesture(
                tester.getCenter(
                  find.byKey(ValueKey('page-thumbnail-${page.id}')),
                ),
              );
              await tester.pump(const Duration(milliseconds: 520));
              await hold.moveBy(const Offset(0, 30));
              await tester.pump();
              expect(
                find.byKey(const ValueKey('page-drag-preview')),
                findsOneWidget,
              );
              expect(find.text('新增页面'), findsNothing);
              await hold.cancel();
              await tester.pumpAndSettle();
              expect(tester.takeException(), isNull);
            }
          }
          await tester.pumpWidget(const SizedBox());
          await repo.close();
        },
      );
    }
  }
}
