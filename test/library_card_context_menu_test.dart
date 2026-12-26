import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/library_screen.dart';
import 'package:lightweight_notes/ui/note_dialog.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';
import 'package:lightweight_notes/ui/note_windows.dart';
import 'package:lightweight_notes/ui/note_menu.dart';
import 'package:lightweight_notes/ui/card_menu.dart';

import 'support/font_fixtures.dart';
import 'support/library_actions.dart';
import 'support/editor_navigation.dart';

const output =
    'artifacts/reports/verification/library-card-no-overflow-20261125';

Future<void> capture(
  WidgetTester tester,
  GlobalKey key,
  String name, {
  String directory = output,
}) async {
  await tester.runAsync(() async {
    final image =
        await (key.currentContext!.findRenderObject()! as RenderRepaintBoundary)
            .toImage();
    try {
      final bytes = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      final raster = img.Image.fromBytes(
        width: image.width,
        height: image.height,
        bytes: bytes.buffer,
        numChannels: 4,
        order: img.ChannelOrder.rgba,
      );
      await Directory(directory).create(recursive: true);
      await File('$directory/$name.jpg')
          .writeAsBytes(img.encodeJpg(raster, quality: 88));
    } finally {
      image.dispose();
    }
  });
}

void expectNoOverflow(Finder card) {
  expect(
    find.descendant(of: card, matching: find.byIcon(LucideIcons.ellipsis)),
    findsNothing,
  );
  expect(
    find.descendant(
      of: card,
      matching: find.byKey(const ValueKey('library-item-menu-button')),
    ),
    findsNothing,
  );
  expect(find.byTooltip('笔记操作'), findsNothing);
  expect(find.byTooltip('文件夹操作'), findsNothing);
}

void main() {
  for (final (size, brightness, scale) in [
    (const Size(1180, 860), Brightness.light, 1.0),
    (const Size(1180, 860), Brightness.dark, 1.0),
    (const Size(390, 844), Brightness.light, 1.6),
    (const Size(390, 844), Brightness.dark, 1.6),
  ]) {
    testWidgets(
      'list ellipsis opens below, not row context menu $size $brightness',
      (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        tester.view.padding = const FakeViewPadding(top: 24, bottom: 20);
        addTearDown(tester.view.reset);
        await tester.runAsync(() async {
          await (FontLoader('NotoSansSC')..addFont(
                loadFontFixture('assets/fonts/NotoSansSC-Regular.ttf'),
              ))
              .load();
          await (FontLoader('packages/lucide_icons_flutter/Lucide')..addFont(
                loadFontFixture(
                  'packages/lucide_icons_flutter/assets/lucide.ttf',
                ),
              ))
              .load();
        });
        final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
        final folder = await repo.createFolder('课堂资料');
        final note = await repo.createNotebook('课堂笔记');
        final root = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: root,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildNoteTheme(brightness),
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: TextScaler.linear(scale)),
                child: child!,
              ),
              home: LibraryScreen(repository: repo),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('列表视图'));
        await tester.pumpAndSettle();
        final source = find.byKey(const ValueKey('card-menu-live-source'));
        final menu = find.byKey(const ValueKey('card-menu-items'));
        Future<void> shot(String stage) => capture(
          tester,
          root,
          '${brightness.name}-${size.width.toInt()}-$stage',
          directory: 'artifacts/reports/verification/cleanup-menu3',
        );
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: const Offset(8, 40));
        for (final (key, label, name) in [
          ('folder-row-${folder.id}', '文件夹操作', 'folder'),
          ('note-row-${note.id}', '笔记操作', 'note'),
        ]) {
          final row = find.byKey(ValueKey(key));
          final button = find.descendant(
            of: row,
            matching: find.byTooltip(label),
          );
          await mouse.moveTo(tester.getCenter(row));
          await tester.pumpAndSettle();
          await shot('$name-normal');
          await mouse.moveTo(tester.getCenter(button));
          await tester.pumpAndSettle();
          final control = find.descendant(
            of: row,
            matching: find.byKey(const ValueKey('library-item-menu-button')),
          );
          final icon = find.descendant(
            of: control,
            matching: find.byIcon(LucideIcons.ellipsis),
          );
          expect(tester.getSize(control), const Size.square(44));
          final anchor = tester.widget<NoteCardMenuAnchor>(
            find
                .ancestor(
                  of: control,
                  matching: find.byType(NoteCardMenuAnchor),
                )
                .first,
          );
          expect(anchor.radius, 22);
          expect(tester.widget<Icon>(icon).size, 18);
          final style = tester.widget<IconButton>(control).style!;
          for (final states in <Set<WidgetState>>[
            {},
            {WidgetState.hovered},
            {WidgetState.pressed},
            {WidgetState.focused},
            {WidgetState.selected},
          ]) {
            expect(style.backgroundColor!.resolve(states), Colors.transparent);
            expect(style.overlayColor!.resolve(states), Colors.transparent);
            final decoration =
                (style.foregroundBuilder!(
                      tester.element(control),
                      states,
                      const SizedBox(),
                    ) as Container).decoration
                    as BoxDecoration;
            expect(decoration.color, isNull);
            expect(decoration.shape, BoxShape.rectangle);
            expect(
              decoration.border != null,
              states.contains(WidgetState.focused),
            );
          }
          final context = tester.element(control);
          expect(
            style.foregroundColor!.resolve({}),
            NoteGlassSurface.foregroundOf(context),
          );
          expect(
            style.foregroundColor!.resolve({WidgetState.hovered}),
            NoteGlassSurface.accentForegroundOf(context),
          );
          await shot('$name-hover');
          Focus.of(tester.element(icon)).requestFocus();
          await tester.pumpAndSettle();
          expect(Focus.of(tester.element(icon)).hasFocus, true);
          await shot('$name-focus');
          final origin = tester.getCenter(button);
          final press = await tester.startGesture(
            origin,
            kind: PointerDeviceKind.mouse,
          );
          await tester.pump();
          await shot('$name-pressed');
          await press.up();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 252));
          await shot('$name-enter');
          await tester.pumpAndSettle();
          final bounds = tester.getRect(menu);
          void expectSemicircle() {
            final clip = tester.widget<ClipPath>(
              find.byWidgetPredicate(
                (widget) =>
                    widget is ClipPath &&
                    widget.clipper.runtimeType.toString() == '_CardMenuClip',
              ),
            );
            final dynamic layout = (clip.clipper as dynamic).layout;
            expect(
              layout.corner as double,
              closeTo((layout.card as Rect).width / 2, .01),
            );
          }

          expectSemicircle();
          final liveButton = find.descendant(
            of: source,
            matching: find.byKey(const ValueKey('library-item-menu-button')),
          );
          final liveStyle = tester.widget<IconButton>(liveButton).style!;
          final liveFace = liveStyle.foregroundBuilder!(
            tester.element(liveButton),
            {WidgetState.focused},
            const SizedBox(),
          ) as Container;
          expect(
            (liveFace.decoration as BoxDecoration).border,
            isNull,
            reason: 'the open source uses only the shared connected outline',
          );
          expect((tester.getCenter(source) - origin).distance, lessThan(.01));
          expect(bounds.top, greaterThan(tester.getBottomLeft(source).dy));
          expect(bounds.right, lessThanOrEqualTo(size.width - 12 + .01));
          expect(bounds.bottom, lessThanOrEqualTo(size.height - 32 + .01));
          await shot(name);
          if (name == 'note' && brightness == Brightness.light) {
            tester.view.viewInsets = const FakeViewPadding(bottom: 410);
            await tester.pumpAndSettle();
            expect(
              tester.getRect(menu).bottom,
              lessThan(tester.getRect(source).top),
            );
            expect((tester.getCenter(source) - origin).distance, lessThan(.01));
            expectSemicircle();
            await shot('keyboard');
            tester.view.resetViewInsets();
            await tester.pumpAndSettle();
          }
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 140));
          await shot('$name-exit');
          await tester.pumpAndSettle();
          expect(menu, findsNothing);
          await openLibraryCardMenu(tester, row);
          expect(
            tester.getRect(menu).right,
            lessThan(tester.getRect(source).left),
          );
          await shot('$name-context');
          expectSemicircle();
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pumpAndSettle();
          Focus.of(tester.element(icon)).requestFocus();
          await tester.pumpAndSettle();
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pumpAndSettle();
          expect(
            tester.getRect(menu).top,
            greaterThan(tester.getBottomLeft(source).dy),
          );
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pumpAndSettle();
        }
        await mouse.removePointer();
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        await repo.close();
      },
    );
  }

  for (final (name, size, brightness, scale, platform) in [
    (
      'wide-light',
      const Size(1180, 900),
      Brightness.light,
      1.0,
      TargetPlatform.windows,
    ),
    (
      'wide-dark',
      const Size(1180, 900),
      Brightness.dark,
      1.0,
      TargetPlatform.windows,
    ),
    (
      'windows-narrow',
      const Size(400, 718),
      Brightness.light,
      1.5,
      TargetPlatform.windows,
    ),
    (
      'phone-large',
      const Size(390, 900),
      Brightness.dark,
      1.6,
      TargetPlatform.android,
    ),
    (
      'ipad-landscape',
      const Size(1194, 834),
      Brightness.light,
      1.0,
      TargetPlatform.iOS,
    ),
  ]) {
    testWidgets('whole grid card menus have no overflow button $name', (
      tester,
    ) async {
      tester.view.physicalSize = size;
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
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final folder = await repo.createFolder('课堂资料');
      final note = await repo.createNotebook('课堂笔记');
      final inside = await repo.createNotebook('目录正文', folderId: folder.id);
      final root = GlobalKey();
      final library = LibraryScreen(repository: repo);
      final windows = platform == TargetPlatform.windows;
      await tester.pumpWidget(
        RepaintBoundary(
          key: root,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: buildNoteTheme(brightness).copyWith(platform: platform),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: TextScaler.linear(scale),
                padding: const EdgeInsets.only(top: 24, bottom: 20),
              ),
              child: child!,
            ),
            home: windows
                ? NoteWindows(editorApp: (child) => child, child: library)
                : library,
          ),
        ),
      );
      await tester.pumpAndSettle();
      final backgroundImage = find.byWidgetPredicate(
        (widget) =>
            widget is Image &&
            widget.image.runtimeType.toString() == '_StillImage',
      );
      for (
        var frame = 0;
        frame < 100 && backgroundImage.evaluate().isEmpty;
        frame++
      ) {
        await tester.pump(const Duration(milliseconds: 20));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
      }
      await tester.pumpAndSettle();
      final cards = [
        (find.byKey(ValueKey('folder-card-${folder.id}')), folder.name, false),
        (find.byKey(ValueKey('note-card-${note.id}')), note.title, true),
      ];
      for (final (card, _, _) in cards) {
        expectNoOverflow(card);
      }
      await capture(tester, root, '$name-normal');
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(4, 4));
      for (final (card, label, isNote) in cards) {
        await tester.ensureVisible(card);
        await tester.pumpAndSettle();
        await mouse.moveTo(tester.getCenter(card));
        await tester.pumpAndSettle();
        expectNoOverflow(card);
        await capture(
          tester,
          root,
          '$name-${isNote ? 'note' : 'folder'}-hover',
        );
        final original = tester.getRect(card);
        await openLibraryCardMenu(tester, card);
        final live = find.byKey(const ValueKey('card-menu-live-source'));
        expect(
          find.descendant(of: live, matching: find.text(label)),
          findsOneWidget,
        );
        expectNoOverflow(live);
        final clip = tester.widget<ClipPath>(
          find.byWidgetPredicate(
            (widget) =>
                widget is ClipPath &&
                widget.clipper.runtimeType.toString() == '_CardMenuClip',
          ),
        );
        final dynamic layout = (clip.clipper as dynamic).layout;
        expect((layout.card as Rect).width, closeTo(original.width * 1.2, .01));
        expect(
          (layout.card as Rect).height,
          closeTo(original.height * 1.2, .01),
        );
        expect(find.text('复制'), isNote ? findsOneWidget : findsNothing);
        if (windows && isNote) {
          // A pointer in a different native window is not an outside tap.
          final router = tester.binding.pointerRouter;
          final otherView = tester.view.viewId + 1;
          router.route(PointerDownEvent(pointer: 401, viewId: otherView));
          router.route(PointerUpEvent(pointer: 401, viewId: otherView));
          await tester.pumpAndSettle();
        }
        expect(
          find.text('在新窗口打开'),
          isNote && windows ? findsOneWidget : findsNothing,
        );
        await capture(tester, root, '$name-${isNote ? 'note' : 'folder'}-menu');
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
      }
      await mouse.removePointer();
      if (name == 'wide-light') {
        for (final (card, label, _) in cards) {
          for (final trigger in [
            'touch',
            'context-menu-key',
            'shift-f10',
            'semantics',
          ]) {
            await tester.ensureVisible(card);
            await tester.pumpAndSettle();
            if (trigger == 'touch') {
              final touch = await tester.startGesture(tester.getCenter(card));
              await tester.pump(const Duration(milliseconds: 499));
              expect(find.text('重命名'), findsNothing);
              await tester.pump(const Duration(milliseconds: 1));
              expect(
                find.text('重命名'),
                findsNothing,
                reason: 'stationary touch opens only on release',
              );
              await touch.up();
            } else if (trigger == 'semantics') {
              final semanticSource = find
                  .ancestor(
                    of: card,
                    matching: find.byWidgetPredicate(
                      (widget) =>
                          widget is Semantics &&
                          widget.properties.onLongPress != null,
                    ),
                  )
                  .first;
              final node = tester.getSemantics(semanticSource);
              expect(
                node.getSemanticsData().hasAction(ui.SemanticsAction.longPress),
                true,
              );
              tester.binding.platformDispatcher.onSemanticsActionEvent!(
                ui.SemanticsActionEvent(
                  type: ui.SemanticsAction.longPress,
                  viewId: tester.view.viewId,
                  nodeId: node.id,
                ),
              );
            } else {
              Focus.of(tester.element(card)).requestFocus();
              await tester.pump();
              if (trigger == 'shift-f10') {
                await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
                await tester.sendKeyEvent(LogicalKeyboardKey.f10);
                await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
              } else {
                await tester.sendKeyEvent(LogicalKeyboardKey.contextMenu);
              }
            }
            await tester.pumpAndSettle();
            final live = find.byKey(const ValueKey('card-menu-live-source'));
            expect(
              find.descendant(of: live, matching: find.text(label)),
              findsOneWidget,
              reason: '$trigger opens the correct whole-card target',
            );
            expectNoOverflow(live);
            await tester.tap(find.widgetWithText(TextButton, '重命名'));
            await tester.pumpAndSettle();
            final field = find.descendant(
              of: find.byType(NoteDialog),
              matching: find.byType(TextField),
            );
            expect(tester.widget<TextField>(field).controller!.text, label);
            await tester.tap(find.text('取消'));
            await tester.pumpAndSettle();
          }
        }
        final noteCard = cards.last.$1;
        final rest = tester.getRect(noteCard);
        await openLibraryCardMenu(tester, noteCard);
        await tester.tap(find.byKey(const ValueKey('library-select')));
        await tester.pump();
        for (var frame = 0; frame < 15; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
        }
        final clip = tester.widget<ClipPath>(
          find.byWidgetPredicate(
            (w) =>
                w is ClipPath &&
                w.clipper.runtimeType.toString() == '_CardMenuClip',
          ),
        );
        final dynamic closing = (clip.clipper as dynamic).layout;
        expect((closing.source as Rect).top, greaterThan(rest.top + 10));
        expect(
          (closing.source as Rect).top,
          closeTo(tester.getTopLeft(noteCard).dy, 1),
        );
        await capture(tester, root, 'menu-follow-selection');
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(ValueKey('folder-select-${folder.id}')));
        await tester.tap(find.byKey(ValueKey('note-select-${note.id}')));
        await tester.pumpAndSettle();
        expect(librarySelectionCounts(1, 1), findsOneWidget);
        for (final (card, label, isNote) in cards) {
          await openLibraryCardMenu(tester, card);
          final live = find.byKey(const ValueKey('card-menu-live-source'));
          expect(
            find.descendant(of: live, matching: find.text(label)),
            findsOneWidget,
          );
          expectNoOverflow(live);
          await capture(
            tester,
            root,
            '$name-${isNote ? 'note' : 'folder'}-selected-menu',
          );
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pumpAndSettle();
          expect(librarySelectionCounts(1, 1), findsOneWidget);
        }
        final drag = await tester.startGesture(
          tester.getCenter(cards.last.$1),
          kind: PointerDeviceKind.mouse,
        );
        await drag.moveBy(const Offset(40, 0));
        await tester.pump();
        expect(
          find.byKey(const ValueKey('library-drag-preview')),
          findsOneWidget,
          reason: 'dragging a selected card lifts the selection',
        );
        await drag.cancel();
        await drag.removePointer();
        await tester.pumpAndSettle();
        expect(librarySelectionCounts(1, 1), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('library-select')));
        await tester.pumpAndSettle();
        await tester.tap(cards.first.$1);
        await tester.pumpAndSettle();
        expect(find.byKey(ValueKey('note-card-${inside.id}')), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('library-folder-up')));
        await tester.pumpAndSettle();
        await tester.tap(cards.last.$1);
        await tester.pumpAndSettle();
        expect(find.byType(NoteCanvas), findsOneWidget);
        await tapReturnToLibrary(tester);
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('列表视图'));
        await tester.pumpAndSettle();
        for (final (row, tooltip) in [
          (find.byKey(ValueKey('folder-row-${folder.id}')), '文件夹操作'),
          (find.byKey(ValueKey('note-row-${note.id}')), '笔记操作'),
        ]) {
          final button = find.descendant(
            of: row,
            matching: find.byTooltip(tooltip),
          );
          expect(button, findsOneWidget);
          await tapHoveredLibraryMenu(tester, button);
          expect(find.text('重命名'), findsOneWidget);
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pumpAndSettle();
        }
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await repo.close();
    });
  }
}
