import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';
import 'package:lightweight_notes/ui/note_dialog.dart';

import 'support/font_fixtures.dart';

void main() {
  setUpAll(() async {
    await (FontLoader(
      'NotoSansSC',
    )..addFont(loadFontFixture('assets/fonts/NotoSansSC-Regular.ttf'))).load();
  });

  for (final theme in ['light', 'dark']) {
    testWidgets('split titles retain distinctive tails at large scale $theme', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.8;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      await repo.saveSettings({'theme': theme, 'toolbarDock': 'bottom'});
      const names = {'a': '01_函数、数列极限与连续性_题目', 'b': '01_函数、数列极限与连续性_解析'};
      for (final entry in names.entries) {
        await repo.saveNotebook(
          Notebook(
            id: entry.key,
            title: entry.value,
            pages: [NotePage(id: '${entry.key}-page')],
          ),
        );
      }
      await tester.pumpWidget(NotesApp(repository: repo));
      Future<void> tap(Finder finder) async {
        await tester.ensureVisible(finder);
        await tester.tap(finder);
        await tester.pumpAndSettle();
      }

      await tester.pumpAndSettle();
      await tap(find.text(names['a']!));
      await tap(find.byTooltip('更多工具'));
      await tap(find.byTooltip('笔记与页面'));
      await tap(find.text('分屏打开'));
      await tap(find.text(names['b']!).last);
      expect(find.byKey(const ValueKey('split-notes')), findsOneWidget);

      for (final entry in names.entries) {
        final target = find.byKey(ValueKey('select-pane-${entry.key}'));
        final textFinder = find.descendant(
          of: target,
          matching: find.byType(Text),
        );
        final text = tester.widget<Text>(textFinder);
        expect(text.data, startsWith('…'));
        expect(text.data, endsWith(entry.key == 'a' ? '_题目' : '_解析'));
        expect(text.semanticsLabel, entry.value);
        expect(
          tester
              .renderObject<RenderParagraph>(
                find.descendant(
                  of: textFinder,
                  matching: find.byType(RichText),
                ),
              )
              .didExceedMaxLines,
          isFalse,
        );
        expect(tester.getSize(target).shortestSide, greaterThanOrEqualTo(44));
        expect(
          tester
              .getSize(find.byKey(ValueKey('close-pane-${entry.key}')))
              .shortestSide,
          greaterThanOrEqualTo(44),
        );
      }
      final semantics = tester.ensureSemantics();
      await tester.pump();
      for (final entry in names.entries) {
        expect(
          tester
              .getSemantics(find.byKey(ValueKey('select-pane-${entry.key}')))
              .label,
          contains(entry.value),
        );
      }
      semantics.dispose();

      // Selection must still work, and a fitting short name stays unabridged.
      await tap(find.byKey(const ValueKey('select-pane-a')));
      final canvas = tester.widget<NoteCanvas>(
        find.byWidgetPredicate(
          (widget) => widget is NoteCanvas && widget.editor.notebook.id == 'a',
        ),
      );
      final heading = find.byKey(const ValueKey('page-workspace-rename'));
      final input = find.descendant(
        of: find.byType(NoteDialog),
        matching: find.byType(TextField),
      );
      await tap(heading);
      expect(tester.widget<TextField>(input).controller!.text, names['a']);
      await tester.enterText(input, '不保存');
      await tap(find.text('取消'));
      expect(canvas.editor.notebook.title, names['a']);
      await tap(heading);
      await tester.enterText(input, '题目');
      await tap(find.text('确定'));
      expect(canvas.editor.notebook.title, '题目');
      expect(
        find.descendant(of: heading, matching: find.text('题目')),
        findsOneWidget,
      );
      expect(
        tester
            .widget<NoteCanvas>(
              find.byWidgetPredicate(
                (widget) =>
                    widget is NoteCanvas && widget.editor.notebook.id == 'b',
              ),
            )
            .editor
            .notebook
            .title,
        names['b'],
      );
      final shortName = tester.widget<Text>(
        find.descendant(
          of: find.byKey(const ValueKey('select-pane-a')),
          matching: find.byType(Text),
        ),
      );
      expect(shortName.data, '题目');
      expect(shortName.semanticsLabel, '题目');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await repo.close();
    });
  }
}
