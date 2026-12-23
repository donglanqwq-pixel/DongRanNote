import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:image/image.dart' as img;
import 'package:lightweight_notes/ui/note_selection_checkbox.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/library_screen.dart';
import 'package:lightweight_notes/ui/note_menu.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'support/font_fixtures.dart';

void main() {
  Future<void> capture(
    WidgetTester tester,
    GlobalKey boundary,
    String name,
  ) => tester.runAsync(() async {
    final image =
        await (boundary.currentContext!.findRenderObject()!
                as RenderRepaintBoundary)
            .toImage();
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    final file = File(
      'artifacts/reports/verification/library-card-no-overflow-20261125/selection-style-$name.jpg',
    );
    await file.parent.create(recursive: true);
    await file.writeAsBytes(
      img.encodeJpg(img.decodePng(bytes!.buffer.asUint8List())!, quality: 88),
    );
    image.dispose();
  });

  for (final brightness in Brightness.values) {
    for (final width in [390.0, 1400.0]) {
      testWidgets('card spacing and bare checkbox ${brightness.name} $width', (
        tester,
      ) async {
        tester.view.physicalSize = Size(width, 1100);
        tester.view.devicePixelRatio = 1;
        final focusStrategy = FocusManager.instance.highlightStrategy;
        addTearDown(() {
          FocusManager.instance.highlightStrategy = focusStrategy;
        });
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.runAsync(() async {
          await (FontLoader('NotoSansSC')..addFont(
                loadFontFixture('assets/fonts/NotoSansSC-Regular.ttf'),
              ))
              .load();
          await (FontLoader('packages/lucide_icons_flutter/Lucide')..addFont(
                rootBundle.load(
                  'packages/lucide_icons_flutter/assets/lucide.ttf',
                ),
              ))
              .load();
        });
        final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
        final folder = await repo.createFolder('课堂资料');
        final note = await repo.createNotebook('11.5 线代作业（标注）');
        final boundary = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildNoteTheme(brightness).copyWith(
                platform: width >= 880
                    ? TargetPlatform.windows
                    : TargetPlatform.android,
              ),
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  textScaler: TextScaler.linear(width < 400 ? 1.8 : 1),
                  padding: const EdgeInsets.only(top: 24, bottom: 16),
                ),
                child: child!,
              ),
              home: LibraryScreen(repository: repo),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('library-select')));
        await tester.pumpAndSettle();

        for (final (id, title, kind) in [
          (folder.id, folder.name, 'folder'),
          (note.id, note.title, 'note'),
        ]) {
          final card = find.byKey(ValueKey('$kind-card-$id'));
          await tester.ensureVisible(card);
          await tester.pumpAndSettle();
          final checkbox = find.byKey(ValueKey('$kind-select-$id'));
          final titleFinder = find.descendant(
            of: card,
            matching: find.text(title),
          );
          final cardRect = tester.getRect(card);
          expect(
            tester.getRect(titleFinder).left - cardRect.left,
            greaterThanOrEqualTo(16),
          );
          final menu = find.descendant(
            of: card,
            matching: find.byTooltip(kind == 'note' ? '笔记操作' : '文件夹操作'),
          );
          final glyph = find.descendant(
            of: card,
            matching: find.byIcon(LucideIcons.ellipsis),
          );
          expect(menu, findsNothing);
          expect(glyph, findsNothing);
          final hitArea = tester.getRect(
            find
                .ancestor(
                  of: checkbox,
                  matching: find.byType(NoteSelectionCheckboxFace),
                )
                .first,
          );
          expect(hitArea.left - cardRect.left, closeTo(2, .01));
          expect(hitArea.top - cardRect.top, closeTo(2, .01));
          expect(hitArea.size, const Size.square(44));
          expect(tester.getRect(checkbox).top - cardRect.top, closeTo(0, .01));
          if (width >= 880) {
            expect(hitArea.bottom, lessThan(tester.getRect(titleFinder).top));
            expect(
              tester
                  .renderObject<RenderParagraph>(titleFinder)
                  .constraints
                  .maxWidth,
              greaterThan(90),
            );
          }
          expect(
            find.ancestor(
              of: checkbox,
              matching: find.descendant(
                of: card,
                matching: find.byType(NoteGlassSurface),
              ),
            ),
            findsNothing,
          );
          expect(
            tester.getSize(checkbox).shortestSide,
            greaterThanOrEqualTo(44),
          );
          final theme = CheckboxTheme.of(tester.element(checkbox));
          for (final state in [
            WidgetState.hovered,
            WidgetState.pressed,
            WidgetState.focused,
          ]) {
            expect(theme.overlayColor?.resolve({state}), Colors.transparent);
          }
          final side = theme.side! as WidgetStateBorderSide;
          final colors = Theme.of(tester.element(checkbox)).colorScheme;
          expect(
            side.resolve({WidgetState.focused})!.color,
            const Color(0xff3b82f6),
          );
          expect(side.resolve({WidgetState.focused})!.width, 3);
          expect(
            side.resolve({})!.color,
            brightness == Brightness.dark
                ? const Color(0xddffffff)
                : const Color(0x99171b23),
          );
          expect(
            side.resolve({WidgetState.focused, WidgetState.selected})!.color,
            colors.onPrimary,
          );
          await tester.tap(checkbox);
          await tester.pumpAndSettle();
          expect(tester.widget<Checkbox>(checkbox).value, isTrue);
          final pointer = await tester.createGesture(
            kind: PointerDeviceKind.mouse,
          );
          await pointer.addPointer(location: tester.getCenter(checkbox));
          await pointer.moveTo(tester.getCenter(checkbox));
          await tester.pumpAndSettle();
          await pointer.removePointer();
          expect(tester.takeException(), isNull);
        }
        // Capture the note card at the current scroll position, selected and
        // hovered, rather than a detached copy of the checkbox.
        final checkbox = find.byKey(ValueKey('note-select-${note.id}'));
        FocusManager.instance.highlightStrategy =
            FocusHighlightStrategy.alwaysTraditional;
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: Offset.zero);
        await mouse.moveTo(tester.getCenter(checkbox));
        await tester.pumpAndSettle();
        final name = '${brightness.name}-${width.toInt()}';
        await capture(tester, boundary, name);
        await mouse.removePointer();
        FocusManager.instance.highlightStrategy =
            FocusHighlightStrategy.automatic;
        await tester.pumpAndSettle();
        await capture(tester, boundary, '$name-selected-idle');
        final checkboxPaint = find.descendant(
          of: checkbox,
          matching: find.byType(CustomPaint),
        );
        final focus = Focus.of(tester.element(checkboxPaint.last));
        // Render the platform's keyboard-focus presentation explicitly; a
        // preceding touch switches the automatic strategy to touch mode.
        FocusManager.instance.highlightStrategy =
            FocusHighlightStrategy.alwaysTraditional;
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        focus.requestFocus();
        await tester.pumpAndSettle();
        expect(focus.hasFocus, isTrue);
        await capture(tester, boundary, '$name-selected-focus');
        focus.unfocus();
        FocusManager.instance.highlightStrategy =
            FocusHighlightStrategy.automatic;
        await tester.pumpAndSettle();
        final press = await tester.startGesture(tester.getCenter(checkbox));
        await tester.pump(const Duration(milliseconds: 60));
        await capture(tester, boundary, '$name-selected-pressed');
        await press.up();
        await tester.pump(const Duration(milliseconds: 50));
        await capture(tester, boundary, '$name-unchecking-50ms');
        await tester.pumpAndSettle();
        expect(tester.widget<Checkbox>(checkbox).value, isFalse);
        await capture(tester, boundary, '$name-unselected-idle');
        FocusManager.instance.highlightStrategy =
            FocusHighlightStrategy.alwaysTraditional;
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        focus.requestFocus();
        await tester.pumpAndSettle();
        await capture(tester, boundary, '$name-unselected-focus');
        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        await tester.pumpAndSettle();
        expect(tester.widget<Checkbox>(checkbox).value, isTrue);
        focus.unfocus();
        FocusManager.instance.highlightStrategy =
            FocusHighlightStrategy.automatic;
        await tester.tap(checkbox);
        await tester.pumpAndSettle();
        expect(tester.widget<Checkbox>(checkbox).value, isFalse);
        FocusManager.instance.highlightStrategy =
            FocusHighlightStrategy.alwaysTraditional;
        final hover = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await hover.addPointer(location: Offset.zero);
        await hover.moveTo(tester.getCenter(checkbox));
        await tester.pumpAndSettle();
        expect(
          (tester.state(checkbox) as dynamic).states,
          contains(WidgetState.hovered),
        );
        await capture(tester, boundary, '$name-unselected-hover');
        await hover.removePointer();
        expect(find.text('完成'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await repo.close();
      });
    }
  }
}
