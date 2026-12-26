import 'support/font_fixtures.dart';
import 'support/library_actions.dart';

import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:image/image.dart' as img;
import 'package:flutter/gestures.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/platform/native_drag_source.dart';
import 'package:lightweight_notes/ui/library_screen.dart';
import 'package:lightweight_notes/ui/note_dialog.dart';
import 'package:lightweight_notes/ui/note_selection_checkbox.dart';
import 'package:lightweight_notes/ui/note_search_results.dart';

void main() {
  Future<void> mount(
    WidgetTester tester,
    LibraryRepository repo, {
    Size size = const Size(1400, 1100),
    Brightness brightness = Brightness.light,
    double scale = 1,
    GlobalKey? boundary,
    TargetPlatform platform = TargetPlatform.windows,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: buildNoteTheme(brightness).copyWith(platform: platform),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: TextScaler.linear(scale),
              padding: const EdgeInsets.only(top: 24, bottom: 16),
            ),
            child: child!,
          ),
          home: LibraryScreen(repository: repo),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder folderCard(String id) => find.byKey(ValueKey('folder-card-$id'));
  Finder noteCard(String id) => find.byKey(ValueKey('note-card-$id'));

  for (final size in [const Size(1024, 768), const Size(768, 1024)]) {
    testWidgets('iPad uses compact portrait cards at $size', (tester) async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final folder = await repo.createFolder('课堂资料');
      final note = await repo.createNotebook('课堂笔记');
      await mount(tester, repo, size: size, platform: TargetPlatform.iOS);
      final cardSize = tester.getSize(folderCard(folder.id));
      expect(cardSize.height, 168);
      expect(cardSize.width, lessThanOrEqualTo(140));
      expect(cardSize.height, greaterThan(cardSize.width));
      expect(
        tester.getSize(noteCard(note.id)),
        tester.getSize(folderCard(folder.id)),
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await repo.close();
    });
  }

  Future<void> capture(
    WidgetTester tester,
    GlobalKey key,
    String name,
  ) => tester.runAsync(() async {
    final image =
        await (key.currentContext!.findRenderObject()! as RenderRepaintBoundary)
            .toImage();
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    final file = File(
      'artifacts/reports/verification/library-card-no-overflow-20261125/$name.jpg',
    );
    await file.parent.create(recursive: true);
    await file.writeAsBytes(
      img.encodeJpg(img.decodePng(data!.buffer.asUint8List())!, quality: 88),
    );
    image.dispose();
  });

  for (final dark in [true, false]) {
    testWidgets('phone swipe drawer and drag to trash, dark=$dark', (
      tester,
    ) async {
      await tester.runAsync(() async {
        await (FontLoader('NotoSansSC')
              ..addFont(loadFontFixture('assets/fonts/NotoSansSC-Regular.ttf')))
            .load();
        await (FontLoader('packages/lucide_icons_flutter/Lucide')..addFont(
              rootBundle.load(
                'packages/lucide_icons_flutter/assets/lucide.ttf',
              ),
            ))
            .load();
      });

      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final folder = await repo.createFolder('课程资料');
      final note = await repo.createNotebook('课堂笔记');
      final boundary = GlobalKey();
      await mount(
        tester,
        repo,
        size: const Size(390, 844),
        platform: TargetPlatform.android,
        brightness: dark ? Brightness.dark : Brightness.light,
        boundary: boundary,
      );
      final card = noteCard(note.id);
      expect(tester.getSize(card).width, greaterThan(155));
      expect(
        tester.getTopLeft(card).dy,
        tester.getTopLeft(folderCard(folder.id)).dy,
      );
      await capture(tester, boundary, 'phone-grid-$dark');
      await tester.drag(card, const Offset(-80, 0));
      await tester.pumpAndSettle();
      expect(
        tester.state<ScaffoldState>(find.byType(Scaffold).first).isDrawerOpen,
        isTrue,
      );
      expect(find.text('重命名'), findsNothing);
      await capture(tester, boundary, 'phone-drawer-$dark');
      await tester.drag(find.byType(Drawer), const Offset(-280, 0));
      await tester.pumpAndSettle();
      expect(
        tester.state<ScaffoldState>(find.byType(Scaffold).first).isDrawerOpen,
        isFalse,
      );
      if (dark) {
        await tester.tap(find.byKey(const ValueKey('library-select')));
        await tester.pumpAndSettle();
        await tester.tap(card);
        await tester.tap(folderCard(folder.id));
        await tester.pumpAndSettle();
      }
      final pointer = await tester.startGesture(tester.getCenter(card));
      await tester.pump(const Duration(milliseconds: 510));
      await pointer.moveBy(const Offset(0, 40));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      final target = find.byKey(const ValueKey('library-drop-trash'));
      expect(target, findsOneWidget);
      await pointer.moveTo(tester.getCenter(target));
      await tester.pumpAndSettle();
      await capture(tester, boundary, 'phone-trash-$dark');
      await pointer.up();
      await tester.pumpAndSettle();
      expect(repo.catalogEntry(note.id)?.deletedAt, isNotNull);
      expect(
        repo.folders.firstWhere((f) => f.id == folder.id).deletedAt,
        dark ? isNotNull : isNull,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await repo.close();
    });
  }

  for (final dark in [false, true]) {
    for (final scale in [1.0, 1.6]) {
      testWidgets('phone drawer blank and list swipe dark=$dark scale=$scale', (
        tester,
      ) async {
        final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
        final note = await repo.createNotebook('手机侧栏手势');
        final boundary = GlobalKey();
        await mount(
          tester,
          repo,
          size: const Size(390, 844),
          platform: TargetPlatform.android,
          brightness: dark ? Brightness.dark : Brightness.light,
          scale: scale,
          boundary: boundary,
        );
        final scaffold = tester.state<ScaffoldState>(
          find.byType(Scaffold).first,
        );
        // Start well clear of the system back edge. Opening must track the
        // drag before release, and reverse without a second swipe.
        final finger = await tester.startGesture(const Offset(92, 600));
        await finger.moveBy(const Offset(72, 1));
        await tester.pump();
        final partial = tester.getRect(find.byType(Drawer));
        expect(partial.left, lessThan(0));
        expect(partial.right, inInclusiveRange(40, 85));
        await finger.moveBy(const Offset(-48, 0));
        await tester.pump(const Duration(milliseconds: 32));
        expect(
          tester.getRect(find.byType(Drawer)).right,
          lessThan(partial.right - 32),
        );
        await finger.moveBy(const Offset(48, 0));
        await tester.pump(const Duration(milliseconds: 32));
        await finger.moveBy(const Offset(160, 0));
        await tester.pump(const Duration(milliseconds: 70));
        expect(
          tester.getRect(find.byType(Drawer)).right,
          greaterThan(partial.right + 120),
        );
        await finger.up();
        await tester.pumpAndSettle();
        expect(scaffold.isDrawerOpen, isTrue);
        await tester.drag(find.byType(Drawer), const Offset(-300, 0));
        await tester.pumpAndSettle();
        expect(scaffold.isDrawerOpen, isFalse);
        await tester.drag(noteCard(note.id), const Offset(235, 0));
        await tester.pumpAndSettle();
        expect(scaffold.isDrawerOpen, isTrue);
        scaffold.closeDrawer();
        await tester.pumpAndSettle();
        await tester.dragFrom(const Offset(280, 600), const Offset(-130, 0));
        await tester.pumpAndSettle();
        expect(scaffold.isDrawerOpen, isTrue);
        await capture(tester, boundary, 'phone-drawer-$dark-scale-$scale');
        await tester.drag(find.byType(Drawer), const Offset(-300, 0));
        await tester.pumpAndSettle();
        expect(scaffold.isDrawerOpen, isFalse);

        // Keep the framework's conventional edge-right opening gesture.
        await tester.dragFrom(const Offset(2, 400), const Offset(280, 0));
        await tester.pumpAndSettle();
        expect(scaffold.isDrawerOpen, isTrue);
        scaffold.closeDrawer();
        await tester.pumpAndSettle();

        await tester.tap(find.byTooltip('列表视图'));
        await tester.pumpAndSettle();
        await tester.drag(
          find.byKey(ValueKey('note-row-${note.id}')),
          const Offset(-100, 0),
        );
        await tester.pumpAndSettle();
        expect(scaffold.isDrawerOpen, isTrue);
        scaffold.closeDrawer();
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await repo.close();
      });
    }
  }

  testWidgets('wide card swipe keeps command menu and phone hold keeps menu', (
    tester,
  ) async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    final note = await repo.createNotebook('原命令菜单');
    await mount(tester, repo);
    await tester.drag(noteCard(note.id), const Offset(-90, 0));
    await tester.pumpAndSettle();
    expect(find.text('重命名'), findsOneWidget);
    await tester.tapAt(const Offset(1300, 900));
    await tester.pumpAndSettle();
    await mount(tester, repo, size: const Size(390, 844));
    final hold = await tester.startGesture(tester.getCenter(noteCard(note.id)));
    await tester.pump(const Duration(milliseconds: 510));
    await hold.up();
    await tester.pumpAndSettle();
    expect(find.text('重命名'), findsOneWidget);
    expect(
      tester.state<ScaffoldState>(find.byType(Scaffold).first).isDrawerOpen,
      isFalse,
    );
    await tester.pumpWidget(const SizedBox());
    await repo.close();
  });

  testWidgets(
    'phone empty area opens drawer but vertical-first motion does not',
    (tester) async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      await mount(tester, repo, size: const Size(360, 780));
      final scaffold = tester.state<ScaffoldState>(find.byType(Scaffold).first);
      final vertical = await tester.startGesture(const Offset(280, 600));
      await vertical.moveBy(const Offset(-3, -25));
      await vertical.moveBy(const Offset(-100, -5));
      await vertical.up();
      await tester.pumpAndSettle();
      expect(scaffold.isDrawerOpen, isFalse);
      await tester.dragFrom(const Offset(280, 600), const Offset(-120, 0));
      await tester.pumpAndSettle();
      expect(scaffold.isDrawerOpen, isTrue);
      scaffold.closeDrawer();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await repo.close();
    },
  );

  testWidgets('trash folder back follows the previously visited trash view', (
    tester,
  ) async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    final folder = await repo.createFolder('已删除目录');
    final sub = await repo.createFolder('已删除子目录', parentId: folder.id);
    final note = await repo.createNotebook('回收站子项', folderId: sub.id);
    final live = await repo.createNotebook('主目录笔记');
    await repo.trashFolder(folder.id);
    await mount(tester, repo);
    await tester.tap(find.text('回收站'));
    await tester.pumpAndSettle();
    Future<void> open(NoteFolder target) async {
      await tester.tap(folderCard(target.id));
      await tester.pumpAndSettle();
    }

    Future<void> up() async {
      await tester.tap(find.byKey(const ValueKey('library-folder-up')));
      await tester.pumpAndSettle();
    }

    // The trash root is a flattened view. A direct jump into the child
    // returns to that root, not to its physical parent.
    await open(sub);
    expect(noteCard(note.id), findsOneWidget);
    expect(noteCard(live.id), findsNothing);
    await up();
    expect(find.byKey(const ValueKey('library-folder-up')), findsNothing);
    expect(folderCard(folder.id), findsOneWidget);
    expect(noteCard(live.id), findsNothing);
    await open(folder);
    expect(noteCard(note.id), findsNothing);
    await open(sub);
    expect(noteCard(note.id), findsOneWidget);
    await up();
    expect(folderCard(sub.id), findsOneWidget);
    expect(noteCard(note.id), findsNothing);
    await up();
    expect(folderCard(folder.id), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await repo.close();
  });

  for (final (width, brightness) in [
    (390.0, Brightness.light),
    (1400.0, Brightness.dark),
  ]) {
    testWidgets('folder baseline, selection motion and item menus $width', (
      tester,
    ) async {
      await tester.runAsync(() async {
        await (FontLoader('NotoSansSC')
              ..addFont(loadFontFixture('assets/fonts/NotoSansSC-Regular.ttf')))
            .load();
        await (FontLoader('packages/lucide_icons_flutter/Lucide')..addFont(
              rootBundle.load(
                'packages/lucide_icons_flutter/assets/lucide.ttf',
              ),
            ))
            .load();
      });
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final folder = await repo.createFolder('资料');
      final inside = await repo.createNotebook('文件夹笔记', folderId: folder.id);
      final note = await repo.createNotebook('根目录笔记');
      final boundary = GlobalKey();
      await mount(
        tester,
        repo,
        size: Size(width, 900),
        brightness: brightness,
        scale: width < 500 ? 1.6 : 1,
        boundary: boundary,
      );
      final cardTop = tester.getTopLeft(folderCard(folder.id)).dy;
      final heading = find.byKey(const ValueKey('library-location-heading'));
      final location = find.byKey(const ValueKey('library-location-context'));
      final controls = tester.getRect(find.byTooltip('导入'));
      await tester.tap(folderCard(folder.id));
      await tester.pump();
      expect(tester.getTopLeft(noteCard(inside.id)).dy, cardTop);
      final previous = <Finder, List<double>>{};
      final outgoingSamples = <Finder, int>{};
      final incomingSamples = <Finder, int>{};
      for (var sample = 0; sample < 24; sample++) {
        await tester.pump(const Duration(milliseconds: 16));
        for (final slot in [heading, location]) {
          final fades = tester.widgetList<FadeTransition>(
            find.descendant(of: slot, matching: find.byType(FadeTransition)),
          );
          expect(fades.length, 2);
          final alpha = fades.map((widget) => widget.opacity.value);
          expect(alpha.where((value) => value > 0), hasLength(1));
          expect(alpha.reduce(math.max), inExclusiveRange(0, 1));
          final values = alpha.toList();
          if (previous[slot] case final old?) {
            expect(values.first, lessThanOrEqualTo(old.first));
            expect(values.last, greaterThanOrEqualTo(old.last));
          }
          previous[slot] = values;
          if (values.first > 0 && values.first < 1) {
            outgoingSamples[slot] = (outgoingSamples[slot] ?? 0) + 1;
          }
          if (values.last > 0 && values.last < 1) {
            incomingSamples[slot] = (incomingSamples[slot] ?? 0) + 1;
          }
        }
        if (sample == 16) {
          await capture(tester, boundary, '$width-folder-transition');
        }
      }
      for (final slot in [heading, location]) {
        expect(outgoingSamples[slot], greaterThanOrEqualTo(10));
        expect(incomingSamples[slot], greaterThanOrEqualTo(10));
      }
      expect(tester.getRect(find.byTooltip('导入')), controls);
      expect(tester.getTopLeft(noteCard(inside.id)).dy, cardTop);
      await tester.pumpAndSettle();
      final navigation = find.byKey(
        const ValueKey('library-folder-navigation'),
      );
      expect(navigation, findsOneWidget);
      expect(
        find.descendant(of: navigation, matching: find.text(folder.name)),
        findsOneWidget,
      );
      expect(tester.getRect(navigation).bottom, lessThan(cardTop));
      if (width > 500) {
        expect(find.text('上一级'), findsOneWidget);
        final folderEntry = find.byKey(ValueKey('sidebar-folder-${folder.id}'));
        final rootEntry = find.byKey(const ValueKey('sidebar-root-folder'));
        final folderTile = tester.widget<ListTile>(folderEntry);
        final rootTile = tester.widget<ListTile>(rootEntry);
        expect(folderTile.selected, isTrue);
        expect(folderTile.selectedTileColor, rootTile.selectedTileColor);
        expect(
          (folderTile.shape as RoundedRectangleBorder).borderRadius,
          (rootTile.shape as RoundedRectangleBorder).borderRadius,
        );
        expect(tester.getSize(folderEntry), tester.getSize(rootEntry));
        expect(
          tester.getTopLeft(folderEntry).dx,
          tester.getTopLeft(rootEntry).dx,
        );
        final sidebar = tester.getRect(
          find.byKey(const ValueKey('library-sidebar')),
        );
        final row = tester.getRect(folderEntry);
        expect(row.left - sidebar.left, 12);
        expect(sidebar.right - row.right, 12);
        for (final entry in [rootEntry, folderEntry]) {
          final material = tester.widget<Material>(
            find.ancestor(of: entry, matching: find.byType(Material)).first,
          );
          expect(material.clipBehavior, Clip.antiAlias);
          expect(material.borderRadius, BorderRadius.circular(12));
        }
      }
      await capture(tester, boundary, '$width-folder-path');
      await tester.tap(find.byKey(const ValueKey('library-folder-up')));
      await tester.pump();
      expect(
        find.byKey(const ValueKey('library-folder-up')).hitTestable(),
        findsNothing,
      );
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(folderCard(folder.id)).dy, cardTop);
      final selection = find.byKey(const ValueKey('library-select'));
      await tester.tap(selection);
      await tester.pump();
      expect(tester.getTopLeft(folderCard(folder.id)).dy, cardTop);
      await tester.pump(const Duration(milliseconds: 32));
      final intermediate = tester.getTopLeft(folderCard(folder.id)).dy;
      expect(intermediate, greaterThan(cardTop));
      await capture(tester, boundary, '$width-selection-enter');
      await tester.pumpAndSettle();
      final expanded = tester.getTopLeft(folderCard(folder.id)).dy;
      expect(expanded, greaterThan(intermediate));
      final bar = tester.getRect(
        find.byKey(const ValueKey('library-selection-bar')),
      );
      final selectAll = tester.getRect(find.widgetWithText(TextButton, '全选'));
      expect(selectAll.left, greaterThan(bar.left));
      if (width < 880) {
        final cardLeft = tester.getTopLeft(folderCard(folder.id)).dx;
        final content = tester.getRect(
          find.byKey(const ValueKey('library-content')),
        );
        expect(cardLeft - content.left, 16);
      } else {
        expect(bar.left, greaterThanOrEqualTo(240));
      }
      for (final (tile, checkbox, title) in [
        (
          folderCard(folder.id),
          ValueKey('folder-select-${folder.id}'),
          folder.name,
        ),
        (noteCard(note.id), ValueKey('note-select-${note.id}'), note.title),
      ]) {
        final card = tester.getRect(tile);
        final check = find.byKey(checkbox);
        final checkRect = tester.getRect(check);
        expect(checkRect.left - card.left, closeTo(2, .01));
        expect(
          checkRect.top - card.top,
          closeTo(0, .01),
          reason: 'existing visual offset is still -2px',
        );
        final hitArea = tester.getRect(
          find
              .ancestor(
                of: check,
                matching: find.byType(NoteSelectionCheckboxFace),
              )
              .first,
        );
        expect(hitArea.top - card.top, closeTo(2, .01));
        expect(hitArea.left - card.left, closeTo(2, .01));
        expect(hitArea.size, const Size.square(44));
        expect(tester.getSize(check), const Size.square(44));
        expect(
          tester
              .widget<Text>(
                find.descendant(of: tile, matching: find.text(title)),
              )
              .style!
              .fontSize,
          13,
        );
      }
      final alignedMouse = await tester.createGesture(
        kind: PointerDeviceKind.mouse,
      );
      await alignedMouse.addPointer(
        location: tester.getCenter(folderCard(folder.id)),
      );
      await tester.pumpAndSettle();
      await capture(tester, boundary, '$width-aligned-card-actions');
      await alignedMouse.removePointer();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(tester.getTopLeft(folderCard(folder.id)).dy, expanded);
      await tester.pump(const Duration(milliseconds: 60));
      expect(
        tester.getTopLeft(folderCard(folder.id)).dy,
        inExclusiveRange(cardTop, expanded),
      );
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(folderCard(folder.id)).dy, cardTop);

      final source = noteCard(note.id);
      expect(find.byTooltip('笔记操作'), findsNothing);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: tester.getCenter(source));
      await tester.pumpAndSettle();
      expect(find.byTooltip('笔记操作'), findsNothing);
      expect(
        find.byKey(const ValueKey('library-item-menu-button')),
        findsNothing,
      );
      await capture(tester, boundary, '$width-card-hover-no-overflow');
      final sourceRect = tester.getRect(source);
      await openLibraryCardMenu(tester, source);
      final clip = tester.widget<ClipPath>(
        find.byWidgetPredicate(
          (widget) =>
              widget is ClipPath &&
              widget.clipper.runtimeType.toString() == '_CardMenuClip',
        ),
      );
      final dynamic layout = (clip.clipper as dynamic).layout;
      final Rect lifted = layout.card, menuRect = layout.menu;
      expect(lifted.width, closeTo(sourceRect.width * 1.2, .01));
      expect(lifted.height, closeTo(sourceRect.height * 1.2, .01));
      expect(
        (layout.horizontal as bool)
            ? ((layout.positive as bool)
                  ? menuRect.left - lifted.right
                  : lifted.left - menuRect.right)
            : ((layout.positive as bool)
                  ? menuRect.top - lifted.bottom
                  : lifted.top - menuRect.bottom),
        closeTo(28, .5),
      );
      expect(menuRect.left, greaterThanOrEqualTo(12));
      expect(menuRect.right, lessThanOrEqualTo(width - 12));
      expect(find.byTooltip('笔记操作'), findsNothing);
      await capture(tester, boundary, '$width-whole-card-menu');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      await mouse.removePointer();
      await tester.pumpAndSettle();

      for (final item in [folderCard(folder.id), noteCard(note.id)]) {
        final finger = await tester.startGesture(tester.getCenter(item));
        await tester.pump(const Duration(milliseconds: 500));
        await finger.moveBy(const Offset(4, 3));
        await tester.pump();
        expect(
          find.byKey(const ValueKey('library-drag-preview')),
          findsNothing,
        );
        await finger.up();
        await tester.pumpAndSettle();
        expect(find.text('重命名'), findsOneWidget);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.text('重命名'), findsNothing);
      }

      await tester.tap(find.byTooltip('列表视图'));
      await tester.pumpAndSettle();
      final divider = find.byKey(const ValueKey('library-list-divider'));
      expect(divider, findsOneWidget);
      final folderRow = find.byKey(ValueKey('folder-row-${folder.id}'));
      expect(
        tester.getRect(folderRow).bottom,
        lessThanOrEqualTo(tester.getRect(divider).top),
      );
      expect(
        tester.getRect(divider).bottom,
        lessThanOrEqualTo(
          tester.getRect(find.byKey(ValueKey('note-row-${note.id}'))).top,
        ),
      );
      await capture(tester, boundary, '$width-list-divider');
      await tester.tap(folderRow);
      await tester.pumpAndSettle();
      expect(divider, findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await repo.close();
    });
  }

  for (final brightness in Brightness.values) {
    for (final width in [320.0, 390.0, 1400.0]) {
      testWidgets('shared grid ${brightness.name} $width scale 1.6', (
        tester,
      ) async {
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
        final note = await repo.createNotebook('物理课堂');
        final key = GlobalKey();
        await mount(
          tester,
          repo,
          size: Size(width, 1100),
          brightness: brightness,
          scale: 1.6,
          boundary: key,
        );
        expect(find.byType(SliverGrid), findsOneWidget);
        expect(
          find.ancestor(
            of: folderCard(folder.id),
            matching: find.byType(SliverGrid),
          ),
          findsOneWidget,
        );
        expect(
          find.ancestor(
            of: folderCard(folder.id),
            matching: find.byType(SliverList),
          ),
          findsNothing,
        );
        expect(
          tester.getSize(folderCard(folder.id)),
          tester.getSize(noteCard(note.id)),
        );
        final cardSize = tester.getSize(noteCard(note.id));
        expect(cardSize.height, greaterThan(cardSize.width));
        if (width < 600) {
          final first = tester.getRect(folderCard(folder.id));
          final second = tester.getRect(noteCard(note.id));
          expect(first.left, 16);
          expect(second.top, first.top);
          expect(second.left - first.right, 10);
          expect(second.right, width - 16);
        } else {
          expect(cardSize.width, lessThanOrEqualTo(140));
        }
        final preview = find.descendant(
          of: folderCard(folder.id),
          matching: find.byType(FittedBox),
        );
        expect(preview, findsOneWidget);
        expect(tester.widget<FittedBox>(preview).fit, BoxFit.contain);
        expect(
          tester
              .widget<Icon>(
                find.descendant(of: preview, matching: find.byType(Icon)),
              )
              .size,
          90,
        );
        if (width > 880) {
          expect(
            tester.getTopLeft(folderCard(folder.id)).dy,
            tester.getTopLeft(noteCard(note.id)).dy,
          );
          expect(
            tester.getTopLeft(noteCard(note.id)).dx -
                tester.getTopRight(folderCard(folder.id)).dx,
            10,
          );
        }
        expect(tester.takeException(), isNull);
        await tester.runAsync(() async {
          final image =
              await (key.currentContext!.findRenderObject()!
                      as RenderRepaintBoundary)
                  .toImage();
          final data = await image.toByteData(format: ui.ImageByteFormat.png);
          final file = File(
            'artifacts/reports/verification/library-card-no-overflow-20261125/${brightness.name}-${width.toInt()}-1.6.jpg',
          );
          await file.parent.create(recursive: true);
          await file.writeAsBytes(
            img.encodeJpg(
              img.decodePng(data!.buffer.asUint8List())!,
              quality: 88,
            ),
          );
          image.dispose();
        });
        await tester.tap(find.byKey(const ValueKey('library-select')));
        await tester.pumpAndSettle();
        expect(find.text('完成'), findsOneWidget);
        expect(librarySelectionCounts(0, 0), findsOneWidget);
        await capture(
          tester,
          key,
          '${brightness.name}-${width.toInt()}-1.6-selection-zero',
        );
        await tester.tap(find.byKey(ValueKey('folder-select-${folder.id}')));
        await tester.tap(find.byKey(ValueKey('note-select-${note.id}')));
        await tester.pumpAndSettle();
        expect(librarySelectionCounts(1, 1), findsOneWidget);
        expect(tester.takeException(), isNull);
        await capture(
          tester,
          key,
          '${brightness.name}-${width.toInt()}-1.6-selection-mixed',
        );
        await tester.tap(find.byKey(const ValueKey('library-select')));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('列表视图'));
        await tester.pumpAndSettle();
        expect(find.byType(SliverGrid), findsNothing);
        expect(find.byType(Checkbox), findsNothing);
        await tester.tap(find.byKey(const ValueKey('library-select')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(ValueKey('folder-select-${folder.id}')),
          findsOneWidget,
        );
        expect(find.byKey(ValueKey('note-select-${note.id}')), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await repo.close();
      });
    }
  }

  testWidgets(
    'folder navigation, nested search, selection and menus remain usable',
    (tester) async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final folder = await repo.createFolder('课堂');
      final child = await repo.createFolder('数学', parentId: folder.id);
      final target = await repo.createFolder('归档');
      final note = await repo.createNotebook('微积分', folderId: child.id);
      await mount(tester, repo);
      await tester.tap(folderCard(folder.id));
      await tester.pumpAndSettle();
      expect(folderCard(child.id), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('library-select')));
      await tester.pumpAndSettle();
      await tester.tap(folderCard(child.id));
      await tester.pumpAndSettle();
      expect(librarySelectionCounts(0, 1), findsOneWidget);
      expect(find.text('课堂 / 数学'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('library-select')));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('搜索'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '数学');
      await tester.pump(const Duration(milliseconds: 250));
      // Committed-page reads can use real workers outside the fake test clock.
      for (
        var i = 0;
        i < 100 && find.byType(LinearProgressIndicator).evaluate().isNotEmpty;
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(find.byType(LinearProgressIndicator), findsNothing);
      await tester.pumpAndSettle();
      expect(find.byType(NoteSearchResults), findsOneWidget);
      expect(find.widgetWithText(ListTile, '数学'), findsOneWidget);
      await tester.tap(find.widgetWithText(ListTile, '数学'));
      await tester.pumpAndSettle();
      expect(noteCard(note.id), findsOneWidget);
      await tester.tap(find.widgetWithText(ListTile, '主文件夹'));
      await tester.pumpAndSettle();
      await tester.tap(folderCard(folder.id));
      await tester.pumpAndSettle();
      final menu = folderCard(child.id);
      await openLibraryCardMenu(tester, menu);
      await tester.pumpAndSettle();
      await tester.tap(find.text('重命名'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.descendant(
          of: find.byType(NoteDialog),
          matching: find.byType(TextField),
        ),
        '数学新',
      );
      await tester.tap(find.text('确定'));
      await tester.pumpAndSettle();
      expect(repo.folders.singleWhere((f) => f.id == child.id).name, '数学新');
      await openLibraryCardMenu(tester, menu);
      await tester.pumpAndSettle();
      await tester.tap(find.text('移动'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ListTile, '主文件夹'));
      await tester.pumpAndSettle();
      await tester.tap(folderCard(target.id));
      await tester.pumpAndSettle();
      await tester.tap(find.text('移到这里'));
      await tester.pumpAndSettle();
      expect(
        repo.folders.singleWhere((f) => f.id == child.id).parentId,
        target.id,
      );
      await tester.tap(find.widgetWithText(ListTile, '主文件夹'));
      await tester.pumpAndSettle();
      await tester.tap(folderCard(target.id));
      await tester.pumpAndSettle();
      await openLibraryCardMenu(tester, menu);
      await tester.pumpAndSettle();
      await tester.tap(find.text('删除'));
      await tester.pumpAndSettle();
      expect(repo.notebook(note.id)!.deletedAt, isNotNull);
      await tester.tap(find.text('回收站'));
      await tester.pumpAndSettle();
      await openLibraryCardMenu(tester, folderCard(child.id));
      await tester.pumpAndSettle();
      await tester.tap(find.text('恢复文件夹及内容'));
      await tester.pumpAndSettle();
      expect(repo.notebook(note.id)!.deletedAt, isNull);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await repo.close();
    },
  );

  testWidgets(
    'mouse drop moves notebook and cancellation leaves it unchanged',
    (tester) async {
      final native = _NativeMouseDrag(tester);
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final folder = await repo.createFolder('课堂');
      final note = await repo.createNotebook('课堂笔记');
      await mount(tester, repo);
      final mouse = await native.begin(noteCard(note.id));
      final target = tester.getCenter(folderCard(folder.id));
      await mouse.moveTo(target);
      expect(native.target(target), isTrue);
      await tester.pump();
      final card = tester.widget<Card>(folderCard(folder.id));
      expect((card.shape as RoundedRectangleBorder).side.width, 2);
      expect(native.target(target, commit: true), isTrue);
      native.end();
      await mouse.up();
      await tester.pumpAndSettle();
      expect(repo.notebook(note.id)!.folderId, folder.id);
      expect(noteCard(note.id), findsNothing);
      await tester.tap(folderCard(folder.id));
      await tester.pumpAndSettle();
      expect(noteCard(note.id), findsOneWidget);
      final cancel = await native.begin(
        noteCard(note.id),
        delta: const Offset(45, 0),
      );
      native.end();
      await cancel.cancel();
      await tester.pumpAndSettle();
      expect(repo.notebook(note.id)!.folderId, folder.id);
      final invalid = await native.begin(
        noteCard(note.id),
        delta: const Offset(45, 0),
      );
      await invalid.moveTo(const Offset(700, 160));
      expect(native.target(const Offset(700, 160), commit: true), isFalse);
      native.end();
      await invalid.up();
      await tester.pumpAndSettle();
      expect(repo.notebook(note.id)!.folderId, folder.id);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await repo.close();
    },
  );

  testWidgets('quick vertical touch scroll does not lift or select', (
    tester,
  ) async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    await repo.createFolder('课堂');
    for (var i = 0; i < 20; i++) {
      await repo.createNotebook('笔记 $i');
    }
    await mount(tester, repo, size: const Size(390, 1100));
    final firstNote = find
        .byWidgetPredicate((w) => w is Draggable<String>)
        .first;
    final before = tester.getTopLeft(firstNote);
    await tester.drag(firstNote, const Offset(0, -180));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(firstNote).dy, lessThan(before.dy));
    expect(repo.notebooks.every((n) => n.folderId == null), isTrue);
    expect(find.byKey(const ValueKey('library-drag-preview')), findsNothing);
    expect(find.byType(Checkbox), findsNothing);
    expect(find.text('完成'), findsNothing);
    expect(find.byKey(const ValueKey('note-canvas')), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await repo.close();
  });

  testWidgets(
    'root shows direct children while recent favorite and search span folders',
    (tester) async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final folder = await repo.createFolder('课堂');
      final child = await repo.createFolder('跨目录子夹', parentId: folder.id);
      final rootNote = await repo.createNotebook('根目录笔记');
      final directNote = await repo.createNotebook('课堂笔记', folderId: folder.id);
      final nestedNote = await repo.createNotebook('跨目录笔记', folderId: child.id);
      await repo.setFavorite(nestedNote.id, true);
      await repo.markOpened(nestedNote.id);
      await mount(tester, repo);
      expect(find.widgetWithText(ListTile, '主文件夹'), findsOneWidget);
      expect(folderCard(folder.id), findsOneWidget);
      expect(folderCard(child.id), findsNothing);
      expect(noteCard(rootNote.id), findsOneWidget);
      expect(noteCard(directNote.id), findsNothing);
      expect(noteCard(nestedNote.id), findsNothing);
      await tester.tap(folderCard(folder.id));
      await tester.pumpAndSettle();
      expect(folderCard(child.id), findsOneWidget);
      expect(noteCard(directNote.id), findsOneWidget);
      expect(noteCard(rootNote.id), findsNothing);
      expect(noteCard(nestedNote.id), findsNothing);
      await tester.tap(find.widgetWithText(ListTile, '最近打开'));
      await tester.pumpAndSettle();
      expect(noteCard(nestedNote.id), findsOneWidget);
      await tester.tap(find.widgetWithText(ListTile, '收藏'));
      await tester.pumpAndSettle();
      expect(noteCard(nestedNote.id), findsOneWidget);
      expect(noteCard(rootNote.id), findsNothing);
      expect(noteCard(directNote.id), findsNothing);
      await tester.tap(find.widgetWithText(ListTile, '主文件夹'));
      await tester.pumpAndSettle();
      expect(noteCard(nestedNote.id), findsNothing);
      await tester.tap(find.byTooltip('搜索'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '跨目录');
      await tester.pump(const Duration(milliseconds: 250));
      for (
        var i = 0;
        i < 100 && find.byType(LinearProgressIndicator).evaluate().isNotEmpty;
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(find.byType(LinearProgressIndicator), findsNothing);
      await tester.pumpAndSettle();
      expect(find.byType(NoteSearchResults), findsOneWidget);
      expect(find.widgetWithText(ListTile, child.name), findsOneWidget);
      final result = find.byKey(const ValueKey('search-hit-0'));
      expect(result, findsOneWidget);
      expect(
        (tester.widget<ListTile>(result).title! as Text).data,
        nestedNote.title,
      );
      expect(find.text('1 处匹配'), findsOneWidget);
      expect(noteCard(rootNote.id), findsNothing);
      await tester.enterText(find.byType(TextField), '');
      await tester.pumpAndSettle();
      expect(folderCard(child.id), findsNothing);
      expect(noteCard(nestedNote.id), findsNothing);
      expect(noteCard(rootNote.id), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await repo.close();
    },
  );

  testWidgets('selection button retains zero selection until Done', (
    tester,
  ) async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    final folder = await repo.createFolder('课堂');
    final note = await repo.createNotebook('课堂笔记');
    await mount(tester, repo);
    expect(find.byType(Checkbox), findsNothing);
    await tester.tap(find.byKey(const ValueKey('library-select')));
    await tester.pumpAndSettle();
    expect(find.text('完成'), findsOneWidget);
    expect(librarySelectionCounts(0, 0), findsOneWidget);
    await tester.tap(folderCard(folder.id));
    await tester.tap(noteCard(note.id));
    await tester.pumpAndSettle();
    expect(librarySelectionCounts(1, 1), findsOneWidget);
    expect(find.text('上一级'), findsNothing);
    expect(find.byKey(const ValueKey('note-canvas')), findsNothing);
    await tester.tap(folderCard(folder.id));
    await tester.tap(noteCard(note.id));
    await tester.pumpAndSettle();
    expect(librarySelectionCounts(0, 0), findsOneWidget);
    expect(find.text('完成'), findsOneWidget);
    expect(find.byType(Checkbox), findsNWidgets(2));
    await tester.tap(find.byKey(const ValueKey('library-select')));
    await tester.pumpAndSettle();
    expect(find.text('选择'), findsOneWidget);
    expect(find.byType(Checkbox), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await repo.close();
  });

  for (final delta in [const Offset(0, -40), const Offset(30, -40)]) {
    testWidgets('touch after 500ms lifts on purposeful movement $delta', (
      tester,
    ) async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final folder = await repo.createFolder('A课堂');
      for (final title in ['B课程', 'C课程', 'D课程']) {
        await repo.createFolder(title);
      }
      final note = await repo.createNotebook('课堂笔记');
      final key = GlobalKey();
      await mount(tester, repo, boundary: key);
      final start = tester.getCenter(noteCard(note.id));
      final target = tester.getCenter(folderCard(folder.id));
      final touch = await tester.startGesture(
        start,
        kind: PointerDeviceKind.touch,
      );
      await tester.pump(const Duration(milliseconds: 499));
      expect(find.byKey(const ValueKey('library-drag-preview')), findsNothing);
      expect(find.byType(Checkbox), findsNothing);
      expect(find.text('完成'), findsNothing);
      await tester.pump(const Duration(milliseconds: 1));
      expect(find.byKey(const ValueKey('library-drag-preview')), findsNothing);
      await touch.moveBy(delta);
      await tester.pump();
      expect(
        find.byKey(const ValueKey('library-drag-preview')),
        findsOneWidget,
      );
      expect(find.byType(Checkbox), findsNothing);
      final available = tester.widget<Card>(folderCard(folder.id));
      expect((available.shape as RoundedRectangleBorder).side.width, 1);
      await touch.moveTo(target);
      await tester.pump();
      final hovered = tester.widget<Card>(folderCard(folder.id));
      expect((hovered.shape as RoundedRectangleBorder).side.width, 2);
      if (delta.dx == 0) await capture(tester, key, 'touch-hover');
      await touch.up();
      await tester.pumpAndSettle();
      expect(repo.notebook(note.id)!.folderId, folder.id);
      expect(find.byKey(const ValueKey('library-drag-preview')), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await repo.close();
    });
  }

  testWidgets(
    'sidebar accepts mouse drop; cancel and invalid drop do not move',
    (tester) async {
      final native = _NativeMouseDrag(tester);
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final folder = await repo.createFolder('课堂');
      final note = await repo.createNotebook('课堂笔记');
      await mount(tester, repo);
      final sidebar = find.byKey(ValueKey('sidebar-folder-${folder.id}'));

      final cancel = await native.begin(noteCard(note.id));
      final target = tester.getCenter(sidebar);
      await cancel.moveTo(target);
      expect(native.target(target), isTrue);
      await tester.pump();
      expect(
        (tester.widget<ListTile>(sidebar).shape as RoundedRectangleBorder)
            .side
            .width,
        2,
      );
      native.end();
      await cancel.cancel();
      await tester.pumpAndSettle();
      expect(repo.notebook(note.id)!.folderId, isNull);
      final invalid = await native.begin(noteCard(note.id));
      await invalid.moveTo(const Offset(700, 50));
      expect(native.target(const Offset(700, 50), commit: true), isFalse);
      native.end();
      await invalid.up();
      await tester.pumpAndSettle();
      expect(repo.notebook(note.id)!.folderId, isNull);
      final drop = await native.begin(noteCard(note.id));
      await drop.moveTo(target);
      expect(native.target(target), isTrue);
      await tester.pump();
      expect(native.target(target, commit: true), isTrue);
      native.end();
      await drop.up();
      await tester.pumpAndSettle();
      expect(repo.notebook(note.id)!.folderId, folder.id);
      await tester.tap(sidebar);
      await tester.pumpAndSettle();
      expect(noteCard(note.id), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await repo.close();
    },
  );

  for (final kind in [PointerDeviceKind.mouse, PointerDeviceKind.stylus]) {
    for (final initialDelta in [const Offset(0, -40), const Offset(30, -40)]) {
      testWidgets(
        '${kind.name} begins $initialDelta drag to folder in prior row',
        (tester) async {
          final native = kind == PointerDeviceKind.mouse
              ? _NativeMouseDrag(tester)
              : null;
          final repo = await LibraryRepository.open(
            store: MemoryKeyValueStore(),
          );
          final folder = await repo.createFolder('A课堂');
          // Fill exactly one row regardless of the current window's columns.
          await mount(tester, repo);
          final grid = tester.widget<SliverGrid>(find.byType(SliverGrid));
          final columns =
              (grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount)
                  .crossAxisCount;
          for (var i = 1; i < columns; i++) {
            await repo.createFolder('B课程 $i');
          }
          final note = await repo.createNotebook('课堂笔记');
          await mount(tester, repo);
          final start = tester.getCenter(noteCard(note.id));
          final target = tester.getCenter(folderCard(folder.id));
          expect(start.dx, target.dx);
          expect(start.dy, greaterThan(target.dy));
          final TestGesture pointer;
          if (native != null) {
            pointer = await native.begin(
              noteCard(note.id),
              delta: initialDelta,
            );
          } else {
            pointer = await tester.startGesture(start, kind: kind);
            await pointer.moveBy(initialDelta);
            await tester.pump();
            expect(
              find.byKey(const ValueKey('library-drag-preview')),
              findsOneWidget,
            );
          }
          await pointer.moveTo(target);
          if (native != null) expect(native.target(target), isTrue);
          await tester.pump();
          final card = tester.widget<Card>(folderCard(folder.id));
          expect((card.shape as RoundedRectangleBorder).side.width, 2);
          if (native != null) {
            expect(native.target(target, commit: true), isTrue);
            native.end();
          }
          await pointer.up();
          await tester.pumpAndSettle();
          expect(repo.notebook(note.id)!.folderId, folder.id);
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox());
          await repo.close();
        },
      );
    }
  }

  for (final kind in [PointerDeviceKind.touch, PointerDeviceKind.mouse]) {
    testWidgets('list ${kind.name} drop and explicit selection remain usable', (
      tester,
    ) async {
      final native = kind == PointerDeviceKind.mouse
          ? _NativeMouseDrag(tester)
          : null;
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final folder = await repo.createFolder('课堂');
      final note = await repo.createNotebook('课堂笔记');
      await mount(tester, repo);
      await tester.tap(find.byTooltip('列表视图'));
      await tester.pumpAndSettle();
      final row = find.byKey(ValueKey('note-row-${note.id}'));
      final folderRow = find.byKey(ValueKey('folder-row-${folder.id}'));
      expect(row, findsOneWidget);
      expect(folderRow, findsOneWidget);
      expect(find.byType(Checkbox), findsNothing);
      await tester.tap(find.byKey(const ValueKey('library-select')));
      await tester.pumpAndSettle();
      await tester.tap(row);
      await tester.tap(folderRow);
      await tester.pumpAndSettle();
      expect(librarySelectionCounts(1, 1), findsOneWidget);
      expect(find.text('上一级'), findsNothing);
      expect(find.byKey(const ValueKey('note-canvas')), findsNothing);
      await tester.tap(row);
      await tester.tap(folderRow);
      await tester.pumpAndSettle();
      expect(librarySelectionCounts(0, 0), findsOneWidget);
      expect(find.text('完成'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('library-select')));
      await tester.pumpAndSettle();
      final TestGesture pointer;
      if (native != null) {
        pointer = await native.begin(row);
      } else {
        pointer = await tester.startGesture(tester.getCenter(row), kind: kind);
        await tester.pump(const Duration(milliseconds: 499));
        expect(
          find.byKey(const ValueKey('library-drag-preview')),
          findsNothing,
        );
        await tester.pump(const Duration(milliseconds: 1));
        await pointer.moveBy(const Offset(-40, 0));
        await tester.pump();
        expect(
          find.byKey(const ValueKey('library-drag-preview')),
          findsOneWidget,
        );
      }
      final target = kind == PointerDeviceKind.touch
          ? folderRow
          : find.byKey(ValueKey('sidebar-folder-${folder.id}'));
      final targetPoint = tester.getCenter(target);
      await pointer.moveTo(targetPoint);
      if (native != null) expect(native.target(targetPoint), isTrue);
      await tester.pump();
      expect(
        (tester.widget<ListTile>(target).shape as RoundedRectangleBorder)
            .side
            .width,
        2,
      );
      if (native != null) {
        expect(native.target(targetPoint, commit: true), isTrue);
        native.end();
      }
      await pointer.up();
      await tester.pumpAndSettle();
      expect(repo.notebook(note.id)!.folderId, folder.id);
      expect(find.byKey(const ValueKey('library-drag-preview')), findsNothing);
      expect(find.text('选择'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await repo.close();
    });
  }
}

/// Models the Windows runner owning a file drag after armDrag/beginArmDrag.
/// The preview belongs to the OS, so no Flutter feedback overlay is expected.
class _NativeMouseDrag {
  _NativeMouseDrag(this.tester) {
    final previousPlatform = debugDefaultTargetPlatformOverride;
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(NativeDragRegistry.channel, (
      call,
    ) async {
      if (call.method == 'armDrag') {
        offer = Map<Object?, Object?>.from(call.arguments as Map);
      } else if (call.method == 'beginArmDrag') {
        id = call.arguments as String;
        expect(id, offer?['id']);
        NativeDragRegistry.retain(id!);
        NativeDragRegistry.started(id!);
      }
      return null;
    });
    addTearDown(() {
      end();
      messenger.setMockMethodCallHandler(NativeDragRegistry.channel, null);
      debugDefaultTargetPlatformOverride = previousPlatform;
    });
  }

  final WidgetTester tester;
  Map<Object?, Object?>? offer;
  String? id;

  Future<TestGesture> begin(
    Finder source, {
    Offset delta = const Offset(-40, 0),
  }) async {
    final point = tester.getCenter(source);
    final nativeSource = tester.widget<NativeDragSource>(
      find.ancestor(of: source, matching: find.byType(NativeDragSource)).first,
    );
    // PNG encoding uses real asynchronous image work outside the fake clock.
    for (
      var attempt = 0;
      attempt < 50 && nativeSource.preview?.call(point) == null;
      attempt++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    final pointer = await tester.startGesture(
      point,
      kind: PointerDeviceKind.mouse,
    );
    await pointer.moveBy(delta);
    await tester.pump();
    expect(id, isNotNull);
    expect(offer?['mouse'], isTrue);
    expect(offer?['local'], isTrue);
    final bytes = offer?['preview'] as Uint8List?;
    expect(bytes, isNotNull);
    final image = img.decodePng(bytes!);
    expect(image, isNotNull);
    expect(offer?['previewWidth'], greaterThan(0));
    expect(offer?['previewHeight'], greaterThan(0));
    expect(
      offer?['hotspotX'],
      inInclusiveRange(0, offer!['previewWidth'] as num),
    );
    expect(
      offer?['hotspotY'],
      inInclusiveRange(0, offer!['previewHeight'] as num),
    );
    expect(find.byKey(const ValueKey('library-drag-preview')), findsNothing);
    return pointer;
  }

  bool target(Offset point, {bool commit = false}) =>
      NativeDragRegistry.target(id!, point, commit);

  void end() {
    final active = id;
    if (active == null) return;
    NativeDragRegistry.ended(active);
    NativeDragRegistry.release(active);
    id = null;
  }
}
