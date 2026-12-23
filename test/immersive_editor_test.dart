import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/interaction.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';
import 'package:lightweight_notes/ui/note_menu.dart';
import 'package:lightweight_notes/ui/settings_screen.dart';
import 'package:lightweight_notes/ui/setting_choice.dart';

void main() {
  Future<LibraryRepository> openEditor(
    WidgetTester tester,
    Size size, {
    MemoryKeyValueStore? store,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final repo = await LibraryRepository.open(
      store: store ?? MemoryKeyValueStore(),
    );
    await repo.createNotebook('沉浸书写');
    await tester.pumpWidget(NotesApp(repository: repo));
    await tester.pumpAndSettle();
    await tester.tap(find.text('沉浸书写'));
    await tester.pumpAndSettle();
    return repo;
  }

  Future<void> closeEditor(WidgetTester tester, LibraryRepository repo) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    await repo.close();
  }

  Future<void> secondary(
    WidgetTester tester,
    String tooltip, {
    bool long = true,
  }) async {
    if (find.byTooltip(tooltip).evaluate().isEmpty) {
      await tester.ensureVisible(find.byTooltip('更多工具'));
      await tester.tap(find.byTooltip('更多工具'));
      await tester.pumpAndSettle();
    }
    await tester.ensureVisible(find.byTooltip(tooltip).last);
    if (long) {
      await tester.longPress(find.byTooltip(tooltip).last);
    } else {
      await tester.tap(
        find.byTooltip(tooltip).last,
        kind: ui.PointerDeviceKind.stylus,
      );
    }
    await tester.pumpAndSettle();
  }

  testWidgets('eraser long press cancels or applies from both toolbars', (
    tester,
  ) async {
    final store = MemoryKeyValueStore();
    final repo = await openEditor(tester, const Size(1100, 850), store: store);
    final canvas = tester.widget<NoteCanvas>(find.byType(NoteCanvas));
    final before = canvas.coordinator.pencilTool;
    await secondary(tester, '橡皮擦');
    await tester.pumpAndSettle();
    expect(find.text('橡皮擦属性'), findsOneWidget);
    expect(find.text('半径 9.0'), findsOneWidget);
    await tester.tap(find.byTooltip('收起工具属性'));
    await tester.pumpAndSettle();
    expect(repo.settings['eraserRadius'], isNull);
    expect(canvas.coordinator.pencilTool, before);
    await tester.ensureVisible(find.byTooltip('更多工具'));
    await tester.tap(find.byTooltip('更多工具'));
    await tester.pumpAndSettle();
    await secondary(tester, '橡皮擦');
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);
    await tester.tap(find.text('整笔擦除'));
    await tester.pumpAndSettle();
    tester.widget<Slider>(find.byType(Slider)).onChanged!(24);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('收起工具属性'));
    await tester.pumpAndSettle();
    expect(canvas.coordinator.pencilTool, before);
    expect(repo.settings['eraserRadius'], 24);
    expect(repo.settings['eraserMode'], 'whole');
    await closeEditor(tester, repo);
    final reopened = await LibraryRepository.open(store: store);
    expect(reopened.settings['eraserRadius'], 24);
    expect(reopened.settings['eraserMode'], 'whole');
    await reopened.close();
  });

  testWidgets('eraser save failure keeps old settings and selected tool', (
    tester,
  ) async {
    final store = MemoryKeyValueStore();
    final repo = await openEditor(tester, const Size(1100, 850), store: store);
    await repo.saveSettings({
      ...repo.settings,
      'eraserRadius': 12.0,
      'eraserMode': 'whole',
    });
    await repo.flush();
    final canvas = tester.widget<NoteCanvas>(find.byType(NoteCanvas));
    final before = canvas.coordinator.pencilTool;
    await secondary(tester, '橡皮擦');
    await tester.pumpAndSettle();
    store.failNextCommit = true;
    await tester.drag(find.byType(Slider), const Offset(70, 0));
    await tester.pumpAndSettle();
    expect(tester.widget<Slider>(find.byType(Slider)).value, greaterThan(12));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pumpAndSettle();
    expect(canvas.coordinator.pencilTool, before);
    expect(repo.settings['eraserRadius'], 12);
    expect(repo.settings['eraserMode'], 'whole');
    expect(find.text('工具属性未保存，请重试'), findsOneWidget);
    await tester.tap(find.byTooltip('收起工具属性'));
    await tester.pumpAndSettle();
    expect(repo.settings['eraserRadius'], greaterThan(12));
    expect(tester.takeException(), isNull);
    await closeEditor(tester, repo);
  });

  testWidgets('pen long press opens existing brush dialog from both toolbars', (
    tester,
  ) async {
    final repo = await openEditor(tester, const Size(1100, 850));
    await tester.tap(find.byTooltip('调笔'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('toolbar-property-bar')), findsOneWidget);
    expect(find.byKey(const ValueKey('brush-primary-palette')), findsOneWidget);
    await tester.tapAt(const Offset(1088, 838));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byTooltip('更多工具'));
    await tester.tap(find.byTooltip('更多工具'));
    await tester.pumpAndSettle();
    await secondary(tester, '书写笔');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('toolbar-property-bar')), findsOneWidget);
    expect(find.byKey(const ValueKey('brush-primary-palette')), findsOneWidget);
    await tester.tapAt(const Offset(1088, 838));
    await tester.pumpAndSettle();
    await closeEditor(tester, repo);
  });

  testWidgets(
    'opening brush preserves eraser; edits apply immediately and persist',
    (tester) async {
      final store = MemoryKeyValueStore();
      final repo = await openEditor(
        tester,
        const Size(1100, 850),
        store: store,
      );
      final canvas = tester.widget<NoteCanvas>(find.byType(NoteCanvas));
      await secondary(tester, '橡皮擦', long: false);
      expect(canvas.coordinator.pencilTool, InputTool.eraser);
      await tester.tap(find.byTooltip('调笔'));
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(1088, 838));
      await tester.pumpAndSettle();
      expect(canvas.coordinator.pencilTool, InputTool.eraser);
      expect(repo.settings['currentBrush'], isNull);
      await tester.tap(find.byTooltip('调笔'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('笔触与精确色值'), findsNothing);
      await tester.ensureVisible(find.bySemanticsLabel('颜色 #f7b4c6').first);
      await tester.tap(find.bySemanticsLabel('颜色 #f7b4c6').first);
      tester
          .widget<Slider>(find.byKey(const ValueKey('brush-width')))
          .onChanged!(12);
      await tester.pumpAndSettle();
      expect(canvas.coordinator.pencilTool, InputTool.eraser);
      expect(find.text('应用'), findsNothing);
      await tester.tapAt(const Offset(1088, 838));
      await tester.pumpAndSettle();
      await repo.flush();
      expect((repo.settings['currentBrush'] as Map)['width'], 12);
      expect((repo.settings['currentBrush'] as Map)['color'], 0xfff7b4c6);
      await closeEditor(tester, repo);
      final reopened = await LibraryRepository.open(store: store);
      expect((reopened.settings['currentBrush'] as Map)['width'], 12);
      expect((reopened.settings['currentBrush'] as Map)['color'], 0xfff7b4c6);
      await reopened.close();
    },
  );

  testWidgets(
    'canvas fills screen while a compact palette moves and persists',
    (tester) async {
      final repo = await openEditor(tester, const Size(1100, 850));
      final canvas = tester.widget<NoteCanvas>(find.byType(NoteCanvas));
      expect(
        tester.getSize(find.byKey(const ValueKey('note-canvas'))),
        const Size(1100, 850),
      );
      expect(find.byType(AppBar), findsNothing);
      expect(
        canvas.editor.notebook.pages.where((p) => p.automaticBlank),
        hasLength(2),
      );
      final palette = find.byKey(const ValueKey('floating-toolbar'));
      expect(tester.getSize(palette).height, lessThanOrEqualTo(96));
      final before = tester.getTopLeft(palette);
      final transform = canvas.viewport.snapshot;
      await tester.drag(
        find.byKey(const ValueKey('toolbar-drag-handle')),
        const Offset(120, 160),
      );
      await tester.pumpAndSettle();
      await repo.flush();
      expect(tester.getTopLeft(palette).dy, greaterThan(before.dy + 80));
      expect(repo.settings['toolbarX'], isA<double>());
      expect(repo.settings['toolbarY'], greaterThan(0));
      expect(canvas.viewport.scale, transform.scale);
      expect(canvas.viewport.translation, transform.translation);
      expect(canvas.viewport.rotation, transform.rotation);
      expect(tester.takeException(), isNull);
      await closeEditor(tester, repo);
    },
  );

  testWidgets('toolbar can hide and return without changing canvas bounds', (
    tester,
  ) async {
    final repo = await openEditor(tester, const Size(390, 844));
    final rect = tester.getRect(find.byKey(const ValueKey('note-canvas')));
    await tester.ensureVisible(find.byTooltip('更多工具'));
    await tester.tap(find.byTooltip('更多工具'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byTooltip('笔记与页面'));
    await tester.tap(find.byTooltip('笔记与页面'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('收起工具栏'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('展开工具栏'), findsOneWidget);
    expect(find.byTooltip('更多工具'), findsNothing);
    expect(tester.getRect(find.byKey(const ValueKey('note-canvas'))), rect);
    await tester.tap(find.byTooltip('展开工具栏'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('更多工具'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await closeEditor(tester, repo);
  });

  testWidgets(
    'selection actions appear above the selected object without refitting',
    (tester) async {
      final repo = await openEditor(tester, const Size(1100, 850));
      final canvas = tester.widget<NoteCanvas>(find.byType(NoteCanvas));
      final state = tester.state<NoteCanvasState>(find.byType(NoteCanvas));
      final before = canvas.viewport.snapshot;
      canvas.editor.addObject(
        NoteObject(
          id: 'contextual-text',
          type: ObjectType.text,
          text: '选区菜单',
          position: const Offset(130, 320),
          width: 240,
          height: 80,
        ),
        select: true,
      );
      await tester.pumpAndSettle();
      final top = state.pageToScreen(canvas.editor.selectionBounds!.topLeft).dy;
      expect(tester.getRect(find.byTooltip('创建副本')).bottom, lessThan(top));
      expect(canvas.viewport.scale, before.scale);
      expect(canvas.viewport.translation, before.translation);
      expect(
        tester.getSize(find.byKey(const ValueKey('note-canvas'))),
        const Size(1100, 850),
      );
      expect(tester.takeException(), isNull);
      await closeEditor(tester, repo);
    },
  );

  testWidgets('docked palette stays reachable after phone rotation', (
    tester,
  ) async {
    final repo = await openEditor(tester, const Size(320, 568));
    await repo.saveSettings({
      ...repo.settings,
      'toolbarDock': 'left',
      'compactToolbar': false,
    });
    await tester.pumpAndSettle();
    tester.view.physicalSize = const Size(568, 320);
    await tester.pumpAndSettle();
    final rect = tester.getRect(find.byKey(const ValueKey('floating-toolbar')));
    expect(rect.left, greaterThanOrEqualTo(0));
    expect(rect.top, greaterThanOrEqualTo(0));
    expect(rect.right, lessThanOrEqualTo(568));
    expect(rect.bottom, lessThanOrEqualTo(320));
    expect(tester.takeException(), isNull);
    await closeEditor(tester, repo);
  });

  testWidgets(
    'dragged side orientation and position survive repository reopen',
    (tester) async {
      final store = MemoryKeyValueStore();
      final repo = await openEditor(
        tester,
        const Size(1100, 850),
        store: store,
      );
      await repo.flush();
      final commitsBeforeDrag = store.commitCount;
      final gesture = await tester.startGesture(
        tester.getCenter(find.byKey(const ValueKey('toolbar-drag-handle'))),
      );
      await gesture.moveTo(const Offset(1058, 330));
      await tester.pump();
      // Orientation now animates; verify its in-flight vertical expansion.
      await tester.pump(const Duration(milliseconds: 110));
      final palette = find.byKey(const ValueKey('floating-toolbar'));
      expect(tester.getSize(palette).height, greaterThan(48));
      expect(store.commitCount, commitsBeforeDrag);
      await gesture.up();
      await tester.pumpAndSettle();
      await repo.flush();
      expect(store.commitCount, commitsBeforeDrag + 1);
      expect(repo.settings['toolbarDock'], 'right');
      final savedX = repo.settings['toolbarX'];
      final savedY = repo.settings['toolbarY'];
      final savedRect = tester.getRect(palette);
      await closeEditor(tester, repo);

      final reopened = await LibraryRepository.open(store: store);
      expect(reopened.settings['toolbarDock'], 'right');
      expect(reopened.settings['toolbarX'], savedX);
      expect(reopened.settings['toolbarY'], savedY);
      await tester.pumpWidget(NotesApp(repository: reopened));
      await tester.pumpAndSettle();
      await tester.tap(find.text('沉浸书写'));
      await tester.pumpAndSettle();
      expect(tester.getRect(palette), savedRect);
      expect(tester.takeException(), isNull);
      await closeEditor(tester, reopened);
    },
  );

  testWidgets(
    'settings dock choice clears free position and restores at its edge',
    (tester) async {
      final store = MemoryKeyValueStore();
      final repo = await openEditor(
        tester,
        const Size(1100, 850),
        store: store,
      );
      await repo.saveSettings({
        ...repo.settings,
        'toolbarDock': 'right',
        'toolbarX': .85,
        'toolbarY': .55,
      });
      await tester.pumpAndSettle();
      await tester.pumpWidget(
        MaterialApp(home: SettingsScreen(repository: repo)),
      );
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('浮动工具栏停靠'),
        400,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      final tile = find.ancestor(
        of: find.text('浮动工具栏停靠'),
        matching: find.byType(SettingChoice<String>),
      );
      await tester.tap(
        find.descendant(
          of: tile,
          matching: find.byType(NoteMenuButton<String>),
        ),
      );
      await tester.pumpAndSettle();
      await repo.flush();
      final commitsBeforeChoice = store.commitCount;
      await tester.tap(find.text('顶部').last);
      await tester.pumpAndSettle();
      await repo.flush();
      expect(store.commitCount, commitsBeforeChoice + 1);
      expect(repo.settings['toolbarDock'], 'top');
      expect(repo.settings['toolbarX'], isNull);
      expect(repo.settings['toolbarY'], isNull);
      await closeEditor(tester, repo);

      final reopened = await LibraryRepository.open(store: store);
      await tester.pumpWidget(NotesApp(repository: reopened));
      await tester.pumpAndSettle();
      await tester.tap(find.text('沉浸书写'));
      await tester.pumpAndSettle();
      final rect = tester.getRect(
        find.byKey(const ValueKey('floating-toolbar')),
      );
      expect(rect.top, lessThan(24));
      expect(rect.center.dx, closeTo(550, .01));
      expect(rect.width, greaterThan(rect.height));
      expect(tester.takeException(), isNull);
      await closeEditor(tester, reopened);
    },
  );
}
