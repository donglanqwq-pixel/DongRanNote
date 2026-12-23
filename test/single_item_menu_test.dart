import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/platform/note_sync_controller.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/card_menu.dart';
import 'package:lightweight_notes/ui/library_screen.dart';
import 'package:lightweight_notes/ui/note_screenshot.dart';
import 'package:lightweight_notes/ui/note_menu.dart';
import 'package:lightweight_notes/ui/toolbar_connected_glass.dart';
import 'package:lightweight_notes/ui/toolbar_popover.dart';
import 'package:lightweight_notes/ui/settings_screen.dart';

import 'card_menu_test.dart' show geometry;
import 'note_sync_dialog_test.dart' show FakeSyncController;
import 'support/font_fixtures.dart';

Future<void> _fonts(WidgetTester tester) async {
  await tester.runAsync(() async {
    for (final entry in {
      'NotoSansSC': 'assets/fonts/NotoSansSC-Regular.ttf',
      'packages/lucide_icons_flutter/Lucide':
          'packages/lucide_icons_flutter/assets/lucide.ttf',
    }.entries) {
      await (FontLoader(
        entry.key,
      )..addFont(loadFontFixture(entry.value))).load();
    }
  });
}

Future<void> _capture(WidgetTester tester, GlobalKey key, String name) async {
  expect(tester.takeException(), isNull);
  await tester.runAsync(() async {
    final rendered =
        await (key.currentContext!.findRenderObject()! as RenderRepaintBoundary)
            .toImage();
    try {
      final rgba = await rendered.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      );
      final bitmap = image.Image.fromBytes(
        width: rendered.width,
        height: rendered.height,
        bytes: rgba!.buffer,
        numChannels: 4,
        order: image.ChannelOrder.rgba,
      );
      final file = File('artifacts/reports/verification/single-menu/$name.jpg');
      await file.parent.create(recursive: true);
      await file.writeAsBytes(image.encodeJpg(bitmap, quality: 86));
    } finally {
      rendered.dispose();
    }
  });
}

void main() {
  for (final (width, scale) in [
    (390.0, 1.0),
    (320.0, 1.6),
    (1180.0, 1.0),
    (1180.0, 1.6),
  ]) {
    for (final brightness in Brightness.values) {
      final name = '${width.toInt()}-$scale-${brightness.name}';
      testWidgets('actual single background menu $name', (tester) async {
        tester.view.physicalSize = Size(width, 900);
        tester.view.devicePixelRatio = 1;
        tester.view.padding = const FakeViewPadding(
          top: 28,
          bottom: 24,
          left: 8,
          right: 8,
        );
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await _fonts(tester);
        final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
        final boundary = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildNoteTheme(brightness),
              home: Scaffold(
                body: Align(
                  alignment: Alignment.centerLeft,
                  child: SizedBox(
                    width: width < 600 ? width - 40 : 340,
                    child: SettingsScreen(repository: repo, onClose: () {}),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final source = find.byTooltip('笔记窗口背景');
        await tester.scrollUntilVisible(
          source,
          240,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.ensureVisible(source);
        await tester.pumpAndSettle();
        final resting = tester.getRect(source);
        await tester.tap(source);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 220));
        await _capture(tester, boundary, 'settings-$name-enter');
        await tester.pumpAndSettle();
        final layout = geometry(tester);
        final card = layout.card as Rect, menu = layout.menu as Rect;
        expect(find.text('选择图片'), findsOneWidget);
        expect(
          layout.horizontal,
          isTrue,
          reason: 'single value menus fit beside their source even on narrow screens',
        );
        expect(
          card.height,
          closeTo(resting.height * cardMenuScale, .01),
          reason: 'one line does not add ListTile default height or duplicate safe-area padding',
        );
        expect(
          tester.getSize(find.text('选择图片')).height,
          lessThanOrEqualTo(24 * scale + .01),
        );
        if (layout.horizontal as bool) {
          expect(card.height, closeTo(menu.height, .01));
          expect(card.center.dy, closeTo(menu.center.dy, .01));
          expect(tester.getRect(source).height, closeTo(card.height, .01));
          final x =
              (card.center.dx < menu.center.dx
                  ? card.right + menu.left
                  : card.left + menu.right) /
              2;
          final path = layout.path as Path;
          expect(path.contains(Offset(x, card.top + .5)), isTrue);
          expect(path.contains(Offset(x, card.bottom - .5)), isTrue);
          expect(
            card.height,
            greaterThanOrEqualTo(resting.height * cardMenuScale - .01),
          );
        }
        final safe = Rect.fromLTRB(20, 40, width - 20, 864);
        expect(safe.inflate(.01).contains(menu.topLeft), isTrue);
        expect(safe.inflate(.01).contains(menu.bottomRight), isTrue);
        await _capture(tester, boundary, 'settings-$name-open');
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 84));
        await _capture(tester, boundary, 'settings-$name-exit');
        await tester.pumpAndSettle();
        expect(find.text('选择图片'), findsNothing);
        expect(tester.getRect(source), resting);
        await tester.pumpWidget(const SizedBox());
        await repo.close();
      });

      testWidgets('actual single editor sync menu $name', (tester) async {
        tester.view.physicalSize = Size(width, 900);
        tester.view.devicePixelRatio = 1;
        tester.view.padding = const FakeViewPadding(
          top: 28,
          bottom: 24,
          left: 8,
          right: 8,
        );
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await _fonts(tester);
        final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
        await repo.createNotebook('单项菜单');
        await repo.saveSettings({
          'toolbarDock': brightness == Brightness.light ? 'left' : 'right',
        });
        final sync = FakeSyncController()
          ..registered = true
          ..pendingCount = 3;
        final boundary = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: NoteSyncScope(
              controller: sync,
              child: MaterialApp(
                debugShowCheckedModeBanner: false,
                theme: buildNoteTheme(brightness),
                builder: (context, child) => NoteScreenshotHost(child: child!),
                home: LibraryScreen(repository: repo),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('单项菜单'));
        await tester.pumpAndSettle();
        final source = find.byTooltip('同步状态');
        void checkAdjacentGlyphs() {
          final glass = tester.widget<ConnectedToolbarGlass>(
            find.byType(ConnectedToolbarGlass),
          );
          final geometry = glass.geometry()!;
          final glyphs = [
            find.descendant(
              of: find.byTooltip('调笔'),
              matching: find.byWidgetPredicate(
                (widget) =>
                    widget is Container &&
                    widget.constraints?.maxWidth == 22 &&
                    widget.constraints?.maxHeight == 22,
              ),
            ),
            find.descendant(
              of: find.byTooltip('更多工具'),
              matching: find.byType(Icon),
            ),
          ];
          for (final glyph in glyphs) {
            final bounds = tester
                .getRect(glyph)
                .shift(-geometry.globalOrigin)
                .inflate(1);
            final overlap = Path.combine(
              PathOperation.intersect,
              geometry.connectionPath(glass.horizontal),
              Path()..addRect(bounds),
            );
            expect(
              overlap.getBounds().isEmpty,
              isTrue,
              reason: 'connected menu leaves the adjacent glyph and its stroke clearance untouched',
            );
          }
        }

        await tester.longPress(source);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        await _capture(tester, boundary, 'sync-$name-enter');
        checkAdjacentGlyphs();
        await tester.pumpAndSettle();
        final glass = tester.widget<ConnectedToolbarGlass>(
          find.byType(ConnectedToolbarGlass),
        );
        final g = glass.geometry()!;
        expect(g.singleMenuItem, isTrue);
        expect(glass.horizontal, isTrue);
        expect(find.text('待发 3'), findsOneWidget);
        expect(g.panel.center.dy, closeTo(g.anchor.dy, .01));
        final x =
            (g.anchor.dx +
                (g.panel.center.dx > g.anchor.dx
                    ? g.panel.left
                    : g.panel.right)) /
            2;
        expect(
          g.connectionPath(true).contains(Offset(x, g.panel.top + .5)),
          isTrue,
        );
        expect(
          g.connectionPath(true).contains(Offset(x, g.panel.bottom - .5)),
          isTrue,
        );
        await _capture(tester, boundary, 'sync-$name-open');
        checkAdjacentGlyphs();
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        await _capture(tester, boundary, 'sync-$name-exit');
        checkAdjacentGlyphs();
        await tester.pumpAndSettle();
        expect(find.text('待发 3'), findsNothing);
        expect(find.byType(ConnectedToolbarGlass), findsNothing);
        await tester.pumpWidget(const SizedBox());
        await repo.close();
        sync.dispose();
      });
    }
  }

  testWidgets('single value menu uses equal full edges when sides cannot fit', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(200, 700);
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(
      top: 28,
      bottom: 24,
      left: 8,
      right: 8,
    );
    tester.platformDispatcher.textScaleFactorTestValue = 1.6;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await _fonts(tester);
    final boundary = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: buildNoteTheme(Brightness.dark),
          home: Scaffold(
            body: Center(
              child: NoteMenuButton<String>(
                tooltip: '单项值',
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'choose', child: Text('选择图片')),
                ],
                child: const Text('关闭'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('单项值'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 220));
    await _capture(tester, boundary, 'fallback-200-1.6-dark-enter');
    await tester.pumpAndSettle();
    final layout = geometry(tester);
    expect(layout.horizontal, isFalse);
    final card = layout.card as Rect, menu = layout.menu as Rect;
    expect(card.width, closeTo(menu.width, .01));
    expect(card.center.dx, closeTo(menu.center.dx, .01));
    final y =
        (card.center.dy < menu.center.dy
            ? card.bottom + menu.top
            : card.top + menu.bottom) /
        2;
    expect((layout.path as Path).contains(Offset(card.left + .5, y)), isTrue);
    expect((layout.path as Path).contains(Offset(card.right - .5, y)), isTrue);
    await _capture(tester, boundary, 'fallback-200-1.6-dark-open');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 84));
    await _capture(tester, boundary, 'fallback-200-1.6-dark-exit');
    await tester.pumpAndSettle();
    expect(find.text('选择图片'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  test(
    'single toolbar row keeps its full edge on both sides and near bounds',
    () {
      for (final direction in [-1.0, 1.0]) {
        for (final offset in [0.0, 18.0]) {
          const anchor = Offset(250, 250);
          final panel = Rect.fromLTWH(
            direction > 0 ? 306 : 14,
            227 + offset,
            180,
            46,
          );
          final path = connectedToolbarPanelPath(
            anchor,
            panel,
            true,
            matchPanelEdge: true,
          );
          final edge = direction > 0 ? panel.left : panel.right;
          expect(
            path.contains(Offset(edge + direction, panel.top + .5)),
            isTrue,
          );
          expect(
            path.contains(Offset(edge + direction, panel.bottom - .5)),
            isTrue,
          );
          expect(path.contains(anchor), isTrue);
        }
      }
    },
  );
}
