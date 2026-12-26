import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/library_screen.dart';
import 'package:lightweight_notes/ui/note_menu.dart';

import 'support/font_fixtures.dart';
import 'support/library_actions.dart';

Future<void> _capture(GlobalKey key, String name) async {
  final output = Platform.environment['NOTE_COPY_CAPTURE'];
  if (output == null) return;
  final image =
      await (key.currentContext!.findRenderObject()! as RenderRepaintBoundary)
          .toImage();
  try {
    final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    final raster = img.Image.fromBytes(
      width: image.width,
      height: image.height,
      bytes: bytes!.buffer,
      numChannels: 4,
      order: img.ChannelOrder.rgba,
    );
    await File('$output/$name.jpg')
        .writeAsBytes(img.encodeJpg(raster, quality: 88));
  } finally {
    image.dispose();
  }
}

void main() {
  testWidgets(
    'deleting a real library source finishes its detached menu exit',
    (tester) async {
      tester.view.physicalSize = const Size(1100, 850);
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
      await repo.setLibraryBackground(null);
      final removed = await repo.createNotebook('退场中的笔记');
      final retained = await repo.createNotebook('保留的笔记');
      final capture = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: capture,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: buildNoteTheme(Brightness.light),
            home: LibraryScreen(repository: repo),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final source = find.byKey(ValueKey('note-card-${removed.id}'));
      await openLibraryCardMenu(tester, source);
      final deletePoint = tester.getCenter(
        find.widgetWithText(TextButton, '删除'),
      );
      await tester.tapAt(deletePoint);
      await tester.pump();
      await tester.pump();
      expect(
        repo.catalogEntry(removed.id)!.deletedAt,
        isNotNull,
        reason: 'the command commits immediately, before the menu exit',
      );
      expect(repo.catalogEntry(retained.id)!.deletedAt, isNull);
      expect(
        source,
        findsNothing,
        reason: 'deleted source leaves the actual library grid',
      );
      final live = find.byKey(const ValueKey('card-menu-live-source'));
      for (final elapsed in [60, 168]) {
        await tester.pump(Duration(milliseconds: elapsed == 60 ? 60 : 108));
        expect(
          live,
          findsOneWidget,
          reason: 'real source content remains at ${elapsed}ms',
        );
        expect(
          find.descendant(of: live, matching: find.text('退场中的笔记')),
          findsOneWidget,
        );
        expect(
          find.widgetWithText(TextButton, '删除').hitTestable(),
          findsNothing,
          reason: 'detached exit commands are isolated from pointer input',
        );
        expect(
          live.hitTestable(),
          findsNothing,
          reason: 'detached source cannot be activated again',
        );
        expect(tester.takeException(), isNull);
        await tester.runAsync(
          () => _capture(capture, 'delete-detached-${elapsed}ms'),
        );
        if (elapsed == 60) {
          await tester.tapAt(deletePoint);
          await tester.pump();
          expect(
            repo.catalogEntries.where((note) => note.deletedAt != null),
            hasLength(1),
            reason: 'detached exit cannot execute the command twice',
          );
          expect(repo.catalogEntry(retained.id)!.deletedAt, isNull);
        }
      }
      await tester.pump(const Duration(milliseconds: 132));
      expect(live, findsNothing, reason: 'exit content is removed after 280ms');
      expect(find.byKey(const ValueKey('card-menu-items')), findsNothing);
      expect(find.text('退场中的笔记'), findsNothing);
      expect(find.text('保留的笔记'), findsOneWidget);
      expect(repo.catalogEntry(retained.id)!.deletedAt, isNull);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await repo.close();
    },
  );

  testWidgets('list margin keeps its browser context menu', (tester) async {
    tester.view.physicalSize = const Size(1100, 850);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    final note = await repo.createNotebook('Margin probe');
    await tester.pumpWidget(MaterialApp(home: LibraryScreen(repository: repo)));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('列表视图'));
    await tester.pumpAndSettle();
    final row = find.byKey(ValueKey('note-row-${note.id}'));
    final outer = tester.getRect(row);
    final tile = tester.getRect(
      find.descendant(of: row, matching: find.byType(ListTile)),
    );
    final gap = Offset(outer.center.dx, outer.bottom - 5);
    expect(tile.contains(gap), isFalse);
    final mouse = find
        .ancestor(of: row, matching: find.byType(MouseRegion))
        .first;
    final target = tester.renderObject(mouse);
    final hits = HitTestResult();
    GestureBinding.instance.hitTestInView(hits, gap, tester.view.viewId);
    expect(hits.path.any((entry) => identical(entry.target, target)), isFalse);
    await tester.tapAt(
      gap,
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();
    expect(find.text('复制'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await repo.close();
  });

  for (final (size, brightness, scale, trigger) in [
    (const Size(1100, 850), Brightness.light, 1.0, 'keyboard'),
    (const Size(1100, 850), Brightness.dark, 1.0, 'right-click'),
    (const Size(390, 850), Brightness.dark, 1.6, 'hold'),
  ]) {
    testWidgets('copy command via $trigger at $size $brightness', (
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
      final note = await repo.createNotebook('课堂笔记');
      final capture = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: capture,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: buildNoteTheme(brightness),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                padding: const EdgeInsets.only(top: 24, bottom: 16),
                textScaler: TextScaler.linear(scale),
              ),
              child: child!,
            ),
            home: LibraryScreen(repository: repo),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final card = find.byKey(ValueKey('note-card-${note.id}'));
      if (trigger == 'keyboard') {
        Focus.of(tester.element(card)).requestFocus();
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.contextMenu);
      } else if (trigger == 'right-click') {
        await tester.tap(
          card,
          kind: PointerDeviceKind.mouse,
          buttons: kSecondaryMouseButton,
        );
      } else {
        await tester.longPress(card);
      }
      if (trigger == 'hold') {
        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 252));
        await tester.runAsync(() => _capture(capture, 'copy-hold-opening-252'));
      }
      await tester.pumpAndSettle();
      expect(find.text('复制'), findsOneWidget);
      for (final label in [
        '重命名',
        '复制',
        '移动',
        '收藏',
        '置顶',
        '导出 PDF / 图片',
        '导出可编辑笔记',
        '删除',
      ]) {
        final row = find.widgetWithText(TextButton, label);
        final text = find.descendant(of: row, matching: find.text(label));
        expect(
          tester.getCenter(text).dy,
          closeTo(tester.getCenter(row).dy, .01),
        );
        expect(
          tester.getRect(text).left,
          greaterThan(tester.getRect(row).left + 20),
        );
        if (trigger != 'right-click') {
          expect(
            tester.widget<TextButton>(row).style!.backgroundColor!.resolve({}),
            Colors.transparent,
          );
        }
      }
      expect(
        find.byKey(const ValueKey('library-item-menu-button')),
        findsNothing,
      );
      final deleteStyle = DefaultTextStyle.of(tester.element(find.text('删除')))
          .style;
      final renameStyle = DefaultTextStyle.of(tester.element(find.text('重命名')))
          .style;
      expect(
        deleteStyle.color,
        noteDestructiveColorFor(tester.element(find.text('删除'))),
      );
      expect(deleteStyle.fontFamily, renameStyle.fontFamily);
      expect(deleteStyle.fontSize, renameStyle.fontSize);
      final output = Platform.environment['NOTE_COPY_CAPTURE'];
      if (output != null) {
        await tester.runAsync(() async {
          final image =
              await (capture.currentContext!.findRenderObject()!
                      as RenderRepaintBoundary)
                  .toImage();
          try {
            final bytes = await image.toByteData(
              format: ui.ImageByteFormat.rawRgba,
            );
            final raster = img.Image.fromBytes(
              width: image.width,
              height: image.height,
              bytes: bytes!.buffer,
              numChannels: 4,
              order: img.ChannelOrder.rgba,
            );
            await File('$output/copy-$trigger.jpg')
                .writeAsBytes(img.encodeJpg(raster, quality: 88));
          } finally {
            image.dispose();
          }
        });
      }
      if (trigger == 'hold') {
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 84));
        await tester.runAsync(() => _capture(capture, 'copy-hold-closing-84'));
        await tester.pumpAndSettle();
        await tester.longPress(card);
        await tester.pumpAndSettle();
      }
      await tester.tap(find.text('复制'));
      await tester.pumpAndSettle();
      expect(repo.catalogEntries, hasLength(2));
      expect(repo.catalogEntry(note.id)!.title, '课堂笔记');
      expect(find.text('课堂笔记（副本）'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await repo.close();
    });
  }
}
