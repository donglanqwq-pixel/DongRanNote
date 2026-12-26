import 'support/font_fixtures.dart';

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/ui/floating_toolbar.dart';
import 'package:lightweight_notes/ui/input_tool_button.dart';

void main() {
  for (final dock in ['top', 'bottom', 'left', 'right']) {
    for (final width in [390.0, 1100.0]) {
      for (final dark in [false, true]) {
        testWidgets(
          'editor toolbar icons and aligned secondary $dock $width dark=$dark',
          (tester) async {
            tester.view.physicalSize = Size(width, 844);
            tester.view.devicePixelRatio = 1;
            tester.view.padding = const FakeViewPadding(top: 44, bottom: 34);
            tester.view.viewPadding = const FakeViewPadding(
              top: 44,
              bottom: 34,
            );
            tester.platformDispatcher.textScaleFactorTestValue = 1.6;
            addTearDown(tester.view.reset);
            addTearDown(
              tester.platformDispatcher.clearTextScaleFactorTestValue,
            );
            await tester.runAsync(() async {
              for (final font in {
                'NotoSansSC': 'assets/fonts/NotoSansSC-Regular.ttf',
                'packages/lucide_icons_flutter/Lucide':
                    'packages/lucide_icons_flutter/assets/lucide.ttf',
                'MaterialIcons': 'fonts/MaterialIcons-Regular.otf',
              }.entries) {
                await (FontLoader(
                  font.key,
                )..addFont(loadFontFixture(font.value))).load();
              }
            });
            final repo = await LibraryRepository.open(
              store: MemoryKeyValueStore(),
            );
            await repo.saveSettings({
              'toolbarDock': dock,
              'theme': dark ? 'dark' : 'light',
            });
            await repo.createNotebook('工具栏对齐');
            final boundary = GlobalKey();
            await tester.pumpWidget(
              RepaintBoundary(
                key: boundary,
                child: NotesApp(repository: repo),
              ),
            );
            await tester.pumpAndSettle();
            await tester.tap(find.text('工具栏对齐'));
            await tester.pumpAndSettle();
            final toolbar = find.byKey(const ValueKey('floating-toolbar'));
            final folded = tester.getRect(toolbar);
            for (final entry in {
              '书写笔': LucideIcons.penLine,
              '圈选': LucideIcons.lassoSelect,
              '移动': LucideIcons.move,
            }.entries) {
              expect(
                tester
                    .widget<InputToolButton>(
                      find.ancestor(
                        of: find.byTooltip(entry.key),
                        matching: find.byType(InputToolButton),
                      ),
                    )
                    .icon,
                entry.value,
              );
            }
            await tester.ensureVisible(find.byTooltip('更多工具'));
            await tester.tap(find.byTooltip('更多工具'));
            await tester.pumpAndSettle();
            final expanded = tester.getRect(toolbar);
            final vertical = dock == 'left' || dock == 'right';
            final density = width < 600 ? 2 / 3 : 1.0;
            final extent = 44.0 * density;
            // The screenshot command adds a tenth cell when expanded.
            expect(
              vertical ? expanded.height : expanded.width,
              closeTo((vertical ? folded.height : folded.width) + extent, .01),
            );
            final row = tester.getRect(
              find.byKey(const ValueKey('toolbar-secondary-actions')),
            );
            final labels = [
              '返回笔记库',
              '插入几何图形',
              '粘贴',
              '插入文字',
              '插入媒体',
              '文件',
              '框选截图',
              '笔记与页面',
              '收起工具栏',
              '设置',
            ];
            final centers = [
              for (final label in labels)
                vertical
                    ? tester.getCenter(find.byTooltip(label)).dy
                    : tester.getCenter(find.byTooltip(label)).dx,
            ];
            for (var i = 1; i < centers.length; i++) {
              expect(
                centers[i] - centers[i - 1],
                closeTo(extent, .01),
                reason: 'fixed pitch between ${labels[i - 1]} and ${labels[i]}',
              );
            }
            final room = vertical ? row.height : row.width;
            final content = labels.length * extent;
            final rowStart = vertical ? row.top : row.left;
            final rowEnd = vertical ? row.bottom : row.right;
            if (room >= content - .01) {
              expect(
                centers.last,
                closeTo(rowEnd - extent / 2, .01),
                reason: 'settings sits flush with the end of the row',
              );
              expect(
                centers.first - rowStart,
                closeTo(room - content + extent / 2, .01),
                reason: 'all spare room stays on the leading side',
              );
            } else {
              expect(
                centers.first,
                closeTo(rowStart + extent / 2, .01),
                reason: 'overflowing row starts at the leading edge',
              );
              await tester.drag(
                find.byKey(const ValueKey('toolbar-secondary-actions')),
                vertical ? const Offset(0, -1200) : const Offset(-1200, 0),
              );
              await tester.pumpAndSettle();
              final ended = [
                for (final label in labels)
                  vertical
                      ? tester.getCenter(find.byTooltip(label)).dy
                      : tester.getCenter(find.byTooltip(label)).dx,
              ];
              expect(
                ended.last,
                closeTo(rowEnd - extent / 2, .01),
                reason: 'settings is reachable at the end of the scroll',
              );
              expect(find.byTooltip('设置').hitTestable(), findsOneWidget);
              await tester.drag(
                find.byKey(const ValueKey('toolbar-secondary-actions')),
                vertical ? const Offset(0, 1200) : const Offset(1200, 0),
              );
              await tester.pumpAndSettle();
              expect(find.byTooltip('插入几何图形').hitTestable(), findsOneWidget);
            }
            expect(find.byType(Badge), findsNothing);
            expect(
              find.descendant(
                of: find.byTooltip('插入媒体'),
                matching: find.byIcon(LucideIcons.imagePlus),
              ),
              findsOneWidget,
            );
            expect(
              find.descendant(
                of: find.byTooltip('笔记与页面'),
                matching: find.byIcon(LucideIcons.squareMenu),
              ),
              findsOneWidget,
            );
            expect(expanded.left, greaterThanOrEqualTo(0));
            expect(expanded.right, lessThanOrEqualTo(width));
            expect(expanded.top, greaterThanOrEqualTo(0));
            expect(expanded.bottom, lessThanOrEqualTo(844));
            await tester.runAsync(() async {
              final image =
                  await (boundary.currentContext!.findRenderObject()!
                          as RenderRepaintBoundary)
                      .toImage();
              try {
                final rgba = (await image.toByteData(
                  format: ui.ImageByteFormat.rawRgba,
                ))!;
                final pixels = img.Image.fromBytes(
                  width: image.width,
                  height: image.height,
                  bytes: rgba.buffer,
                  bytesOffset: rgba.offsetInBytes,
                  numChannels: 4,
                  order: img.ChannelOrder.rgba,
                );
                final f = File(
                  'artifacts/reports/verification/external-toolbar-right-20261116/shots/app-$dock-${width.toInt()}-${dark ? 'dark' : 'light'}.jpg',
                );
                await f.parent.create(recursive: true);
                await f.writeAsBytes(img.encodeJpg(pixels, quality: 85));
              } finally {
                image.dispose();
              }
            });
            expect(tester.takeException(), isNull);
            await tester.pumpWidget(const SizedBox());
            await tester.pumpAndSettle();
            await repo.close();
          },
        );
      }
    }
  }
  testWidgets(
    'secondary grows up to twelve cells and scrolls independently',
    (tester) async {
      var count = 0;
      late StateSetter update;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                update = setState;
                return FloatingToolbar(
                  onPlacementChanged: (_) {},
                  secondaryChildren: [
                    for (var i = 0; i < count; i++)
                      IconButton(
                        tooltip: 'extra-$i',
                        onPressed: () {},
                        icon: const Icon(LucideIcons.bookmark),
                      ),
                  ],
                  children: [
                    for (var i = 0; i < 9; i++)
                      IconButton(
                        tooltip: 'main-$i',
                        onPressed: () {},
                        icon: const Icon(LucideIcons.penLine),
                      ),
                  ],
                );
              },
            ),
          ),
        ),
      );
      final toolbar = find.byKey(const ValueKey('floating-toolbar'));
      final width = tester.getSize(toolbar).width;
      update(() => count = 30);
      await tester.pumpAndSettle();
      expect(tester.getSize(toolbar).width, width + 2 * 44);
      final main = tester.getRect(find.byTooltip('main-0'));
      await tester.drag(
        find.byKey(const ValueKey('toolbar-secondary-actions')),
        const Offset(-1200, 0),
      );
      await tester.pumpAndSettle();
      expect(tester.getRect(find.byTooltip('main-0')), main);
      expect(find.byTooltip('extra-29').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
