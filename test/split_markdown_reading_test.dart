import 'dart:convert';
import 'dart:io';
import 'dart:ui' show Tristate;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/continuous_layout.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';
import 'package:lightweight_notes/ui/note_menu.dart';
import 'package:lightweight_notes/ui/setting_choice.dart';

import 'support/font_fixtures.dart';
import 'support/test_frame.dart';
import 'support/test_view.dart';

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 24; i++) {
    await tester.pump(const Duration(milliseconds: 25));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
  }
  await tester.pump();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    for (final family in ['NotoSansSC', 'sans-serif']) {
      await (FontLoader(family)
            ..addFont(loadFontFixture('assets/fonts/NotoSansSC-Regular.ttf')))
          .load();
    }
    await loadTestFonts([FixtureFont.lucide]);
  });

  for (final spec in [
    (size: const Size(1220, 860), theme: 'light', scale: 1.0),
    (size: const Size(390, 900), theme: 'dark', scale: 1.6),
  ]) {
    testWidgets('split Markdown reading and paper gap ${spec.theme}', (
      tester,
    ) async {
      tester.useView(
        spec.size,
        textScale: spec.scale,
        safeArea: const FakeViewPadding(top: 24, bottom: 20),
      );
      final repo = (await tester.runAsync(
        () => LibraryRepository.open(store: MemoryKeyValueStore()),
      ))!;
      final notes = (await tester.runAsync(() async {
        await repo.saveSettings({
          'theme': spec.theme,
          'toolbarDock': 'bottom',
          'pencilTool': 'pen',
        });
        final plain = await repo.createNotebook('课堂演算');
        await repo.saveNotebook(
          plain.copyWith(
            pages: [
              ...plain.pages,
              NotePage(id: 'plain-second'),
            ],
          ),
        );
        final created = await repo.createNotebook('极限与连续讲义');
        final media = MediaService(repo);
        final imported = await media.importDroppedPaper(
          utf8.encode(
            '# 数列与极限\n\n研究变化中的数量关系。\n\n${List.generate(60, (i) => '## 练习 ${i + 1}\n\n设数列的各项为正数，比较相邻两项的大小，证明其单调性，并说明极限存在的条件。\n\n请写出推导过程，解释有界性与收敛性的关系。').join('\n\n')}',
          ),
          '极限与连续.md',
        );
        media.dispose();
        final paper = created.copyWith(
          pages: [
            imported.pages.first.copyWith(
              objects: [
                NoteObject(
                  id: 'original-margin-ink',
                  type: ObjectType.ink,
                  points: const [InkPoint(420, 180), InkPoint(460, 205)],
                ),
              ],
            ),
            ...imported.pages.skip(1),
          ],
          chapters: imported.chapters,
        );
        await repo.saveNotebook(paper);
        return (plain: plain, paper: paper);
      }))!;
      final capture = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: capture,
          child: NotesApp(repository: repo),
        ),
      );
      await _settle(tester);
      Future<void> tap(Finder finder) async {
        await tester.ensureVisible(finder.first);
        await _settle(tester);
        await tester.tap(finder.first);
        await _settle(tester);
      }

      Finder pane(String id) => find.byWidgetPredicate(
        (widget) => widget is NoteCanvas && widget.editor.notebook.id == id,
      );
      Future<void> shot(String stage) async {
        final path =
            'artifacts/reports/verification/paper-reading/${spec.theme}-$stage.jpg';
        final region = find.byKey(const ValueKey('markdown-reading-view'));
        final rect = region.evaluate().isEmpty ? null : tester.getRect(region);
        await tester.runAsync(() async {
          await saveTestFrame(capture, path, jpegQuality: 88, rawRgba: true);
          final image = img.decodeJpg(await File(path).readAsBytes())!;
          final colors = <int>{};
          final left = (rect?.left ?? 0).round().clamp(0, image.width - 1);
          final top = (rect?.top ?? 0).round().clamp(0, image.height - 1);
          final right = (rect?.right ?? image.width).round().clamp(
            left + 1,
            image.width,
          );
          final bottom = (rect?.bottom ?? image.height).round().clamp(
            top + 1,
            image.height,
          );
          for (var y = top; y < bottom; y += 3) {
            for (var x = left; x < right; x += 3) {
              final p = image.getPixel(x, y);
              colors.add(
                (p.r.toInt() << 16) | (p.g.toInt() << 8) | p.b.toInt(),
              );
            }
          }
          expect(
            colors.length,
            greaterThan(24),
            reason: '$path must contain rendered content',
          );
        });
      }

      await tap(find.text(notes.plain.title));
      await tap(find.byTooltip('更多工具'));
      await tap(find.byTooltip('笔记与页面'));
      final plain = tester.widget<NoteCanvas>(pane(notes.plain.id)).editor;
      {
        double gap() {
          final layout = ContinuousPageLayout.forNotebook(plain.notebook);
          return layout.bounds[1].top - layout.bounds[0].bottom;
        }

        final initial = gap();
        final undo = plain.undoCount;
        final slider = find.byKey(const ValueKey('page-gap-slider'));
        await tester.ensureVisible(slider);
        await _settle(tester);
        await shot('page-gap-sidebar');
        final bounds = tester.getRect(slider);
        final gesture = await tester.startGesture(
          Offset(bounds.left + 20, bounds.center.dy),
        );
        await gesture.moveTo(Offset(bounds.right - 25, bounds.center.dy));
        await tester.pump();
        expect(plain.undoCount, undo, reason: 'slider previews until release');
        await gesture.up();
        await _settle(tester);
        expect(gap(), isNot(initial));
        expect(plain.undoCount, undo + 1);
        final changed = gap();
        final input = find.byKey(const ValueKey('page-gap-input'));
        await tester.ensureVisible(input);
        expect(find.bySemanticsLabel('页间距数值'), findsOneWidget);
        expect(find.bySemanticsLabel('页间距滑块'), findsOneWidget);
        if (spec.size.width < 600) {
          tester.view.viewInsets = const FakeViewPadding(bottom: 300);
          await tester.tap(input);
          await _settle(tester);
          await tester.ensureVisible(input);
          await _settle(tester);
          expect(
            tester.getRect(input).bottom,
            lessThanOrEqualTo(spec.size.height - 300),
          );
          await shot('gap-keyboard');
        }
        await tester.enterText(input, '48');
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await _settle(tester);
        expect(gap(), 48);
        tester.view.resetViewInsets();
        plain.undo();
        await _settle(tester);
        expect(gap(), changed);
        await tap(find.text('自动'));
        expect(
          tester
              .getSemantics(find.text('自动'))
              .getSemanticsData()
              .flagsCollection
              .isSelected,
          Tristate.isTrue,
        );
        expect(plain.notebook.pageGap, isNull);
        expect(gap(), initial);
        plain.undo();
        await _settle(tester);
        expect(gap(), changed);
      }
      await tap(find.text('分屏打开'));
      await tap(find.text(notes.paper.title));
      expect(find.byType(NoteCanvas), findsNWidgets(2));
      final paper = tester.widget<NoteCanvas>(pane(notes.paper.id)).editor;
      final original = jsonEncode(paper.notebook.toJson());
      final canvas = tester.widget<NoteCanvas>(pane(notes.paper.id));
      expect(
        canvas.media.markdown.cached(paper.page),
        isNotNull,
        reason: 'the imported lesson must render before entering reading',
      );
      final choice = find.byWidgetPredicate(
        (w) =>
            w is SettingChoice<int> &&
            w.menuKey == const ValueKey('markdown-reading-size'),
      );
      expect(tester.widget<SettingChoice<int>>(choice).label, '阅读字号');
      expect(tester.widget<SettingChoice<int>>(choice).valueLabel, '原排版');
      await tester.ensureVisible(choice);
      await _settle(tester);
      await shot('original-reading-size-sidebar');
      await tap(find.byKey(const ValueKey('markdown-reading-size')));
      final reading = find.byKey(const ValueKey('markdown-reading-view'));
      Future<void> enterReadingFrame(String stage) async {
        await tester.ensureVisible(find.text('12 pt').last);
        await tester.tap(find.text('12 pt').last);
        for (var i = 0; i < 60 && reading.evaluate().isEmpty; i++) {
          await tester.pump(const Duration(milliseconds: 16));
        }
        expect(reading, findsOneWidget);
        await tester.pump(const Duration(milliseconds: 70));
        await shot(stage);
      }

      await enterReadingFrame('reading-enter-mid');
      await _settle(tester);
      expect(reading, findsOneWidget);
      expect(find.byTooltip('关闭笔记与页面').hitTestable(), findsNothing);
      final font = find.byKey(const ValueKey('reading-font'));
      expect(tester.widget(font), isA<NoteMenuButton<int>>());
      expect(
        find.descendant(of: font, matching: find.text('12 pt')),
        findsOneWidget,
      );
      final scroll = find.byKey(const ValueKey('reading-scroll'));
      expect(tester.widget(scroll), isA<ListView>());
      double extent() => tester
          .state<ScrollableState>(
            find
                .descendant(of: scroll, matching: find.byType(Scrollable))
                .first,
          )
          .position
          .maxScrollExtent;
      await shot('reading-12');
      final before = extent();
      await tap(font);
      await tap(find.text('10 pt'));
      expect(
        find.descendant(of: font, matching: find.text('10 pt')),
        findsOneWidget,
      );
      expect(
        extent(),
        isNot(before),
        reason: 'font selection must change actual pagination',
      );
      final oldExtent = extent();
      final readingSize = tester.getSize(reading);
      await tester.drag(
        find.byKey(const ValueKey('split-divider-grip')),
        spec.size.width > spec.size.height
            // Force a wrap of the 37-character exercise text at 10 pt.
            ? const Offset(320, 0)
            : const Offset(0, 110),
      );
      await _settle(tester);
      final resizedReading = tester.getSize(reading);
      if (spec.size.width < spec.size.height) {
        expect(
          resizedReading.width,
          closeTo(readingSize.width, .01),
          reason: 'portrait splitting changes height, not text width',
        );
        expect(resizedReading.height, isNot(readingSize.height));
      } else {
        expect(resizedReading.width, isNot(readingSize.width));
      }
      expect(
        extent(),
        isNot(oldExtent),
        reason: 'divider resizing must update reading layout',
      );
      await shot('reading-10-resized');
      await tester.drag(scroll, const Offset(0, -145));
      await _settle(tester);
      expect(
        tester
            .state<ScrollableState>(
              find
                  .descendant(of: scroll, matching: find.byType(Scrollable))
                  .first,
            )
            .position
            .pixels,
        greaterThan(100),
      );
      expect(jsonEncode(paper.notebook.toJson()), original);
      expect(find.byTooltip('关闭笔记与页面').hitTestable(), findsNothing);
      final count = plain.page.objects.length;
      final stroke = await tester.startGesture(
        tester.getCenter(pane(notes.plain.id)),
        kind: PointerDeviceKind.stylus,
      );
      await stroke.moveBy(const Offset(24, 12));
      await stroke.moveBy(const Offset(12, -16));
      await stroke.up();
      await _settle(tester);
      expect(
        plain.page.objects.length,
        count + 1,
        reason: 'the other canvas remains editable',
      );
      expect(jsonEncode(paper.notebook.toJson()), original);
      // Open the high end of the same choice menu. The selected row must be
      // visible without turning the whole option list into a tall overlay.
      await tap(font);
      await tap(find.text('20 pt').last);
      await tap(font);
      final entries = find.byKey(const ValueKey('note-command-menu-entries'));
      final menuScroll = find.descendant(
        of: entries,
        matching: find.byType(SingleChildScrollView),
      );
      final visibleMenu = tester.getRect(menuScroll);
      final rows = find.descendant(
        of: entries,
        matching: find.byType(TextButton),
      );
      final visibleRows = rows.evaluate().where((element) {
        final rect = tester.getRect(find.byWidget(element.widget));
        return rect.top >= visibleMenu.top && rect.bottom <= visibleMenu.bottom;
      }).length;
      expect(visibleRows, lessThanOrEqualTo(5));
      expect(visibleRows, greaterThan(0));
      expect(
        find
            .descendant(of: entries, matching: find.text('20 pt'))
            .hitTestable(),
        findsOneWidget,
      );
      await shot('reading-high-font-menu');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _settle(tester);
      if (spec.theme == 'light') {
        await tester.tap(find.byTooltip('退出阅读'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 70));
        await shot('reading-exit-mid');
        await _settle(tester);
        expect(reading, findsNothing);
        expect(pane(notes.paper.id), findsOneWidget);
      } else {
        // The last stroke moved focus to the writing pane. Esc belongs to
        // the currently focused pane, not to an inactive reader.
        await tester.tapAt(
          tester.getRect(scroll).topCenter + const Offset(0, 30),
        );
        await _settle(tester);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await _settle(tester);
        expect(reading, findsNothing);
        expect(find.byType(NoteCanvas), findsNWidgets(2));
      }
      expect(jsonEncode(paper.notebook.toJson()), original);
      await shot('restored');
      await tap(find.byTooltip('笔记与页面'));
      await tap(find.byKey(ValueKey('select-pane-${notes.paper.id}')));
      await tap(find.byKey(const ValueKey('markdown-reading-size')));
      await enterReadingFrame('reading-reverse-before');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 70));
      await shot('reading-reverse-mid');
      await _settle(tester);
      expect(reading, findsNothing);
      expect(pane(notes.paper.id), findsOneWidget);
      expect(jsonEncode(paper.notebook.toJson()), original);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await _settle(tester);
      await tester.runAsync(repo.close);
    });
  }
}
