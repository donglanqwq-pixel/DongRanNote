import 'support/font_fixtures.dart';

import 'dart:convert';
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
  for (final width in [390.0, 1100.0]) {
    testWidgets('real editor panel enter exit envelopes width=$width', (
      tester,
    ) async {
      tester.view.physicalSize = Size(width, 844);
      tester.view.devicePixelRatio = 1;
      tester.view.padding = const FakeViewPadding(top: 44, bottom: 34);
      tester.view.viewPadding = const FakeViewPadding(top: 44, bottom: 34);
      tester.platformDispatcher.textScaleFactorTestValue = width < 720
          ? 1.6
          : 1;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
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
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      await repo.saveSettings({'theme': width < 720 ? 'dark' : 'light'});
      await repo.createNotebook('面板动效');
      final boundary = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: NotesApp(repository: repo),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('面板动效'));
      await tester.pumpAndSettle();
      final records = <Map<String, Object?>>[];
      final workspaceScroll = find.byKey(
        const ValueKey('page-workspace-scroll'),
      );
      final navigationSection = find.byKey(
        const ValueKey('page-navigation-section'),
      );
      Rect navigationVisibleBounds(Rect layoutBounds) {
        expect(
          tester.widget<SingleChildScrollView>(workspaceScroll).clipBehavior,
          isNot(Clip.none),
        );
        // The retained section clips its own height during the crossfade;
        // the outer viewport can still scroll the full-size child upward.
        expect(
          find.descendant(
            of: navigationSection,
            matching: find.byType(ClipRect),
          ),
          findsWidgets,
        );
        return layoutBounds
            .intersect(tester.getRect(navigationSection))
            .intersect(tester.getRect(workspaceScroll));
      }

      Future<void> sample(
        String stage,
        String key, {
        bool slide = false,
      }) async {
        Tooltip.dismissAllToolTips();
        for (var frame = 0; frame <= 17; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
          final target = find.byKey(ValueKey(key));
          Rect? rect;
          if (target.evaluate().isNotEmpty) {
            rect = tester.getRect(target);
            if (key == 'page-navigation-rail') {
              rect = navigationVisibleBounds(rect);
              if (rect.isEmpty) rect = null;
            }
            if (rect != null) {
              expect(rect.right, lessThanOrEqualTo(width + .01));
              expect(rect.top, greaterThanOrEqualTo(slide ? -.01 : 43.99));
              expect(rect.bottom, lessThanOrEqualTo(slide ? 844.01 : 810.01));
              expect(rect.left, greaterThanOrEqualTo(slide ? -width : -.01));
            }
          }
          records.add({
            'phase': stage,
            'ms': (frame + 1) * 16,
            'rect': rect == null
                ? null
                : [rect.left, rect.top, rect.right, rect.bottom],
            'opacity': target.evaluate().isEmpty
                ? null
                : [
                    for (final f in tester.widgetList<FadeTransition>(
                      find.ancestor(
                        of: target,
                        matching: find.byType(FadeTransition),
                      ),
                    ))
                      f.opacity.value,
                  ],
          });
          if ([0, 4, 9, 17].contains(frame)) {
            await tester.runAsync(() async {
              final image =
                  await (boundary.currentContext!.findRenderObject()!
                          as RenderRepaintBoundary)
                      .toImage();
              try {
                final bytes = await image.toByteData(
                  format: ui.ImageByteFormat.png,
                );
                final file = File(
                  'artifacts/reports/verification/ui-current-revision/motion/${width.toInt()}-$stage-${(frame + 1) * 16}.jpg',
                );
                await file.parent.create(recursive: true);
                await file.writeAsBytes(
                  img.encodeJpg(
                    img.decodePng(bytes!.buffer.asUint8List())!,
                    quality: 86,
                  ),
                );
              } finally {
                image.dispose();
              }
            });
          }
        }
        expect(tester.takeException(), isNull);
      }

      Future<void> more() async {
        await tester.ensureVisible(find.byTooltip('更多工具'));
        await tester.tap(find.byTooltip('更多工具'));
        await tester.pumpAndSettle();
      }

      await tester.ensureVisible(find.byTooltip('书写笔'));
      final pointer = await tester.startGesture(
        tester.getCenter(find.byTooltip('书写笔')),
      );
      await tester.pump(const Duration(milliseconds: 250));
      await pointer.up();
      await sample('pen-in', 'toolbar-property-bar');
      await tester.tapAt(Offset(width - 12, 790));
      await sample('pen-out', 'toolbar-property-bar');
      expect(find.byKey(const ValueKey('toolbar-property-bar')), findsNothing);
      await more();
      await tester.ensureVisible(find.byTooltip('笔记与页面'));
      await tester.tap(find.byTooltip('笔记与页面'));
      await sample('utility-in', 'editor-utility-panel');
      await tester.ensureVisible(find.byTooltip('页面导航'));
      await tester.tap(find.byTooltip('页面导航'));
      await sample('pages-in', 'page-navigation-rail');
      final rail = find.byKey(const ValueKey('page-navigation-rail'));
      final rawRail = tester.getRect(rail);
      final railBounds = navigationVisibleBounds(rawRail);
      expect(railBounds.top, greaterThanOrEqualTo(44));
      expect(railBounds.bottom, lessThanOrEqualTo(810));
      expect(
        rawRail.height,
        closeTo(
          tester.getSize(workspaceScroll).height - (width < 600 ? 16 : 24),
          .01,
        ),
      );
      expect(railBounds.height, greaterThan(0));
      expect(railBounds.height, lessThan(rawRail.height));
      final pages = find.descendant(
        of: rail,
        matching: find.byType(ReorderableListView),
      );
      expect(
        tester.widget<ReorderableListView>(pages).shrinkWrap,
        isFalse,
        reason: 'embedded navigation has its own bounded viewport',
      );
      final editor = tester.widget<NoteCanvas>(find.byType(NoteCanvas)).editor;
      final thumbnail = find.byKey(
        ValueKey('page-thumbnail-${editor.notebook.pages.first.id}'),
      );
      expect(thumbnail.hitTestable(), findsOneWidget);
      await tester.longPress(thumbnail);
      await tester.pumpAndSettle();
      expect(find.text('新增页面').hitTestable(), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byTooltip('页面导航'));
      await tester.tap(find.byTooltip('页面导航'));
      await sample('pages-out', 'page-navigation-rail');
      expect(
        find.byKey(const ValueKey('page-navigation-rail')).hitTestable(),
        findsNothing,
      );
      final settings = find.descendant(
        of: find.byKey(const ValueKey('editor-utility-panel')),
        matching: find.byTooltip('设置'),
      );
      await tester.ensureVisible(settings);
      await tester.tap(settings);
      await sample('settings-in', 'editor-settings-panel', slide: true);
      await tester.tap(find.byTooltip('关闭设置'));
      await sample('settings-out', 'editor-settings-panel', slide: true);
      expect(find.byKey(const ValueKey('editor-settings-panel')), findsNothing);
      await tester.runAsync(() async {
        final f = File(
          'artifacts/reports/verification/ui-current-revision/motion/${width.toInt()}-frames.json',
        );
        await f.writeAsString(
          const JsonEncoder.withIndent('  ').convert(records),
        );
      });
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      await repo.close();
    });
  }
}
