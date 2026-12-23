import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/gestures.dart';
import 'package:lightweight_notes/ui/note_menu.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/ui/floating_toolbar.dart';
import 'package:lightweight_notes/ui/card_menu.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';
import 'package:lightweight_notes/ui/toolbar_popover.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/editor_dialogs.dart';
import 'package:lightweight_notes/ui/note_dialog.dart';
import 'package:material_ui/material_ui.dart';

import 'support/font_fixtures.dart';

dynamic cardGeometry(WidgetTester tester) =>
    (tester
                .widget<ClipPath>(
                  find.byWidgetPredicate(
                    (w) =>
                        w is ClipPath &&
                        w.clipper.runtimeType.toString() == '_CardMenuClip',
                  ),
                )
                .clipper
            as dynamic)
        .layout;

Future<void> jpeg(
  WidgetTester tester,
  GlobalKey key,
  String name, {
  String directory = 'artifacts/reports/verification/card-material-20261125',
}) async {
  await tester.runAsync(() async {
    final image =
        await (key.currentContext!.findRenderObject()! as RenderRepaintBoundary)
            .toImage();
    try {
      final data = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      final raster = img.Image.fromBytes(
        width: image.width,
        height: image.height,
        bytes: data.buffer,
        numChannels: 4,
        order: img.ChannelOrder.rgba,
      );
      final file = File('$directory/$name.jpg');
      await file.parent.create(recursive: true);
      await file.writeAsBytes(img.encodeJpg(raster, quality: 88));
    } finally {
      image.dispose();
    }
  });
}

Future<List<int>> pixel(
  WidgetTester tester,
  GlobalKey key,
  Offset point,
) async => (await tester.runAsync(() async {
  final image =
      await (key.currentContext!.findRenderObject()! as RenderRepaintBoundary)
          .toImage();
  try {
    final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    final index = (point.dy.floor() * image.width + point.dx.floor()) * 4;
    return List.generate(4, (channel) => bytes.getUint8(index + channel));
  } finally {
    image.dispose();
  }
}))!;

Future<void> loadMenuFonts(WidgetTester tester) => tester.runAsync(() async {
  for (final font in {
    'NotoSansSC': 'assets/fonts/NotoSansSC-Regular.ttf',
    'packages/lucide_icons_flutter/Lucide':
        'packages/lucide_icons_flutter/assets/lucide.ttf',
  }.entries) {
    await (FontLoader(font.key)..addFont(loadFontFixture(font.value))).load();
  }
});

void main() {
  for (final closeMode in ['canvas', 'escape', 'close-button']) {
    testWidgets(
      'editor settings nested menu clears after $closeMode dismissal and reopens',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await loadMenuFonts(tester);
        final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
        await repo.saveSettings({'theme': 'dark'});
        await repo.createNotebook('设置菜单收起回归');
        final capture = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: capture,
            child: NotesApp(repository: repo),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('设置菜单收起回归'));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('更多工具'));
        await tester.pumpAndSettle();
        Future<void> openSettings() async {
          if (find.byTooltip('设置').evaluate().isEmpty) {
            await tester.tap(find.byTooltip('更多工具'));
            await tester.pumpAndSettle();
          }
          await tester.ensureVisible(find.byTooltip('设置'));
          await tester.tap(find.byTooltip('设置'));
          await tester.pumpAndSettle();
        }

        Future<void> frame(String phase) => jpeg(
          tester,
          capture,
          '$closeMode-$phase',
          directory: 'artifacts/reports/verification/settings-menu-dismiss-20261125',
        );
        final drawer = find.byKey(const ValueKey('editor-settings-panel'));
        final live = find.byKey(const ValueKey('card-menu-live-source'));
        final items = find.byKey(const ValueKey('card-menu-items'));
        final outline = find.byWidgetPredicate(
          (widget) =>
              widget is ClipPath &&
              widget.clipper.runtimeType.toString() == '_CardMenuClip',
        );
        await openSettings();
        await tester.sendEventToBinding(
          const PointerScrollEvent(
            position: Offset(280, 410),
            scrollDelta: Offset(0, 200),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('灵敏度'));
        await tester.pumpAndSettle();
        expect(find.widgetWithText(TextButton, '普通'), findsNWidgets(2));
        expect(live, findsOneWidget);
        await frame('menu-open');
        if (closeMode == 'canvas') {
          const point = Offset(1180, 750);
          expect(tester.getRect(find.byType(NoteCanvas)).contains(point), true);
          await tester.tapAt(point);
        } else if (closeMode == 'escape') {
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        } else {
          await tester.tap(find.byTooltip('关闭设置'));
        }
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        await frame('dismiss-060ms');
        await tester.pump(const Duration(milliseconds: 240));
        await tester.pump();
        await frame('dismiss-300ms');
        await tester.pump(const Duration(milliseconds: 700));
        await frame('dismiss-1000ms');
        debugPrint(
          'settings $closeMode at 1000ms: drawer=${drawer.evaluate().length}, live=${live.evaluate().length}, items=${items.evaluate().length}, outline=${outline.evaluate().length}',
        );
        expect(
          live,
          findsNothing,
          reason: 'hidden source TickerMode must not strand the live source overlay',
        );
        expect(items, findsNothing);
        expect(
          outline,
          findsNothing,
          reason: 'no residual glass neck or blue outline remains',
        );
        if (closeMode == 'escape') {
          expect(
            drawer,
            findsOneWidget,
            reason: 'first Escape closes only the upper menu',
          );
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pumpAndSettle();
        }
        expect(drawer, findsNothing);
        await frame('fully-dismissed');
        await openSettings();
        await tester.tap(find.byTooltip('灵敏度'));
        await tester.pumpAndSettle();
        expect(live, findsOneWidget);
        await tester.tap(find.widgetWithText(TextButton, '灵敏'));
        await tester.pumpAndSettle();
        expect(repo.settings['scribbleSensitivity'], 'sensitive');
        expect(drawer, findsOneWidget);
        expect(live, findsNothing);
        await frame('reopened-and-selected');
        await tester.tap(find.byTooltip('关闭设置'));
        await tester.pumpAndSettle();
        expect(drawer, findsNothing);
        expect(live, findsNothing);
        expect(outline, findsNothing);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        await repo.close();
      },
    );
  }

  testWidgets(
    'source removal cancels a pointer already held on the live button',
    (tester) async {
      tester.view.physicalSize = const Size(620, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await loadMenuFonts(tester);
      final capture = GlobalKey();
      final anchor = GlobalKey<NoteCardMenuAnchorState>();
      late StateSetter update;
      var visible = true, callbacks = 0;
      await tester.pumpWidget(
        RepaintBoundary(
          key: capture,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: buildNoteTheme(Brightness.dark),
            home: Scaffold(
              body: StatefulBuilder(
                builder: (context, setState) {
                  update = setState;
                  return Center(
                    child: visible
                        ? NoteCardMenuAnchor(
                            key: anchor,
                            child: NoteCardMenuContent(
                              child: TextButton(
                                onPressed: () {
                                  callbacks++;
                                  anchor.currentState?.openMenu<String>(
                                    label: '按住来源',
                                    entries: const [
                                      PopupMenuItem(
                                        value: 'one',
                                        child: Text('菜单项目'),
                                      ),
                                    ],
                                  );
                                },
                                child: const Text('按住来源'),
                              ),
                            ),
                          )
                        : const SizedBox.shrink(),
                  );
                },
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('按住来源'));
      await tester.pumpAndSettle();
      expect(callbacks, 1);
      final live = find.byKey(const ValueKey('card-menu-live-source'));
      final held = await tester.startGesture(
        tester.getCenter(live),
        pointer: 41,
      );
      await tester.pump();
      update(() => visible = false);
      await tester.pump();
      await tester.pump();
      await tester.pump();
      expect(live, findsOneWidget);
      await held.up();
      await tester.pump();
      expect(
        callbacks,
        1,
        reason: 'a pointer held before source removal must be canceled rather than activating on release',
      );
      await tester.pump(const Duration(milliseconds: 60));
      await jpeg(tester, capture, 'source-removal-held-pointer-released');
      await tester.pump(const Duration(milliseconds: 221));
      await tester.pump();
      expect(live, findsNothing);
      expect(find.byKey(const ValueKey('card-menu-items')), findsNothing);
      expect(callbacks, 1);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'real editor settings value outside drawer preserves settings group and follows scroll',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await loadMenuFonts(tester);
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      await repo.saveSettings({'theme': 'dark'});
      await repo.createNotebook('设置菜单回归');
      final capture = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: capture,
          child: NotesApp(repository: repo),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('设置菜单回归'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('更多工具'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byTooltip('设置'));
      await tester.tap(find.byTooltip('设置'));
      await tester.pumpAndSettle();
      final drawer = find.byKey(const ValueKey('editor-settings-panel'));
      expect(drawer, findsOneWidget);
      // Match the real Web repro while keeping the opening group away from
      // the bottom safety clamp, which would legitimately change its delta.
      await tester.sendEventToBinding(
        const PointerScrollEvent(
          position: Offset(280, 410),
          scrollDelta: Offset(0, 80),
        ),
      );
      await tester.pumpAndSettle();
      final sensitivityElement = tester.element(
        find
            .ancestor(
              of: find.byTooltip('灵敏度'),
              matching: find.byType(NoteCardMenuAnchor),
            )
            .first,
      );
      final origin = find.byElementPredicate(
        (element) => identical(element, sensitivityElement),
      );
      final originBefore = tester.getRect(origin);
      expect(
        originBefore.center.dy,
        inInclusiveRange(550, 720),
        reason: 'match the Web source position without starting in the safety clamp',
      );
      await tester.tap(find.byTooltip('灵敏度'));
      await tester.pumpAndSettle();
      final liveSource = find.byKey(const ValueKey('card-menu-live-source'));
      final liveBefore = tester.getRect(liveSource);
      final menuBefore = cardGeometry(tester).menu as Rect;
      debugPrint(
        'Before drawer scroll: origin=$originBefore live=$liveBefore menu=$menuBefore',
      );
      await jpeg(
        tester,
        capture,
        'real-editor-settings-sensitivity-before-scroll',
      );
      await tester.sendEventToBinding(
        const PointerScrollEvent(
          position: Offset(280, 410),
          scrollDelta: Offset(0, 340),
        ),
      );
      await tester.pumpAndSettle();
      final originBox = sensitivityElement.findRenderObject() as RenderBox;
      debugPrint(
        'After drawer scroll origin transform: size=${originBox.size}, global=${originBox.localToGlobal(Offset.zero)}, matrix=${originBox.getTransformTo(null).storage}',
      );
      debugPrint(
        'After drawer scroll: originMounted=${sensitivityElement.mounted}, drawerCount=${drawer.evaluate().length}, liveCount=${liveSource.evaluate().length}, labelCount=${find.text('灵敏度').evaluate().length}',
      );
      final originAfter = tester.getRect(origin);
      final liveAfter = tester.getRect(liveSource);
      final menuAfter = cardGeometry(tester).menu as Rect;
      await jpeg(
        tester,
        capture,
        'real-editor-settings-sensitivity-after-scroll',
      );
      debugPrint(
        'Drawer sensitivity scroll: origin ${originBefore.center} -> ${originAfter.center}; live ${liveBefore.center} -> ${liveAfter.center}; menu ${menuBefore.center} -> ${menuAfter.center}',
      );
      final originDelta = originAfter.center.dy - originBefore.center.dy;
      expect(
        originDelta,
        lessThan(-150),
        reason: 'the actual settings drawer content must scroll substantially',
      );
      expect(
        liveAfter.center.dy - liveBefore.center.dy,
        closeTo(originDelta, 1),
        reason: 'the lifted real source must follow its scrolled origin placeholder',
      );
      expect(
        menuAfter.center.dy - menuBefore.center.dy,
        closeTo(originDelta, 1),
        reason:
            'the connected menu and neck must follow the original settings row',
      );
      expect(liveAfter.center.dy, closeTo(originAfter.center.dy, 1));
      expect(liveAfter.width, closeTo(originAfter.width * 1.2, .01));
      await tester.sendEventToBinding(
        const PointerScrollEvent(
          position: Offset(280, 410),
          scrollDelta: Offset(0, 500),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        liveSource,
        findsNothing,
        reason: 'a source scrolled out of the viewport must close its menu',
      );
      expect(find.byKey(const ValueKey('card-menu-items')), findsNothing);
      expect(drawer, findsOneWidget);
      expect(
        tester.takeException(),
        isNull,
        reason: 'unlaid-out sliver bounds must not put NaN in menu geometry',
      );
      await jpeg(
        tester,
        capture,
        'real-editor-settings-sensitivity-outside-viewport',
      );
      await tester.scrollUntilVisible(
        find.byTooltip('吸附角度步长'),
        300,
        scrollable: find
            .descendant(of: drawer, matching: find.byType(Scrollable))
            .first,
      );
      await tester.ensureVisible(find.byTooltip('吸附角度步长'));
      await tester.pumpAndSettle();
      final drawerRect = tester.getRect(drawer);
      await tester.tap(find.byTooltip('吸附角度步长'));
      await tester.pumpAndSettle();
      final choice = find.widgetWithText(TextButton, '30°');
      expect(
        tester.getCenter(choice).dx,
        greaterThan(drawerRect.right),
        reason: 'the selected menu row genuinely lies outside the drawer',
      );
      await jpeg(tester, capture, 'real-editor-settings-menu-outside');
      await tester.tap(choice);
      await tester.pumpAndSettle();
      expect(repo.settings['snapStep'], 30);
      expect(drawer, findsOneWidget);
      expect(find.byTooltip('关闭设置'), findsOneWidget);
      await jpeg(tester, capture, 'real-editor-settings-value-selected');
      const canvasPoint = Offset(1100, 820);
      expect(
        tester.getRect(find.byType(NoteCanvas)).contains(canvasPoint),
        true,
      );
      await tester.tapAt(canvasPoint);
      await tester.pumpAndSettle();
      expect(
        drawer,
        findsNothing,
        reason: 'a genuine canvas click still dismisses settings',
      );
      expect(find.byType(NoteCanvas), findsOneWidget);
      await jpeg(tester, capture, 'real-editor-settings-canvas-dismissed');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await repo.close();
    },
  );

  testWidgets(
    'real editor nested font and alignment menu preserve toolbar text panel',
    (tester) async {
      tester.view.physicalSize = const Size(390, 900);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.6;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await loadMenuFonts(tester);
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      await repo.saveSettings({'theme': 'dark'});
      await repo.createNotebook('嵌套菜单回归');
      final capture = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: capture,
          child: NotesApp(repository: repo),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('嵌套菜单回归'));
      await tester.pumpAndSettle();
      expect(find.byType(NoteCanvas), findsOneWidget);
      await tester.ensureVisible(find.byTooltip('更多工具'));
      await tester.tap(find.byTooltip('更多工具'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byTooltip('插入文字'));
      await tester.tap(find.byTooltip('插入文字'));
      await tester.pumpAndSettle();
      expect(find.byType(FloatingToolbar), findsOneWidget);
      expect(find.byType(ToolbarPopoverHost), findsOneWidget);
      expect(find.byType(ToolbarPopoverScope), findsOneWidget);
      final session = tester
          .widget<ToolbarPopoverScope>(find.byType(ToolbarPopoverScope))
          .session;
      await tester.enterText(
        find.byKey(const ValueKey('text-content')),
        '宿主面板保持打开',
      );
      await tester.ensureVisible(find.byTooltip('字体'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('字体'));
      await tester.pumpAndSettle();
      await jpeg(tester, capture, 'real-editor-nested-font-open');
      await tester.tap(find.widgetWithText(TextButton, '衬线'));
      await tester.pumpAndSettle();
      expect(
        session.isOpen,
        true,
        reason: 'font selection belongs to the toolbar TapRegion group',
      );
      expect(find.byType(ToolbarPopoverScope), findsOneWidget);
      expect(find.byType(NoteDialog), findsOneWidget);
      expect(find.text('衬线'), findsOneWidget);
      expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('text-content')))
            .controller!
            .text,
        '宿主面板保持打开',
      );
      await jpeg(tester, capture, 'real-editor-nested-font-selected');
      await tester.tap(find.byTooltip('文字对齐'));
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('居中'));
      await tester.pumpAndSettle();
      expect(
        session.isOpen,
        true,
        reason: 'alignment selection keeps the same text panel alive',
      );
      expect(find.byType(ToolbarPopoverScope), findsOneWidget);
      expect(find.bySemanticsLabel('居中'), findsOneWidget);
      await jpeg(tester, capture, 'real-editor-nested-align-selected');
      const canvasPoint = Offset(375, 860);
      expect(
        tester.getRect(find.byType(NoteCanvas)).contains(canvasPoint),
        true,
      );
      await tester.tapAt(canvasPoint);
      await tester.pumpAndSettle();
      expect(
        session.isOpen,
        false,
        reason: 'a genuine canvas click still dismisses the outer panel',
      );
      expect(find.byType(ToolbarPopoverScope), findsNothing);
      expect(find.byType(NoteDialog), findsNothing);
      expect(find.byType(NoteCanvas), findsOneWidget);
      await jpeg(tester, capture, 'real-editor-canvas-dismissed-panel');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await repo.close();
    },
  );

  testWidgets(
    'live button still hovers and background scrolls without dismissing menu',
    (tester) async {
      tester.view.physicalSize = const Size(620, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await loadMenuFonts(tester);
      final capture = GlobalKey();
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(
        RepaintBoundary(
          key: capture,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: buildNoteTheme(Brightness.dark),
            home: Scaffold(
              body: ListView(
                controller: scroll,
                children: [
                  const SizedBox(height: 280),
                  Center(
                    child: SizedBox(
                      width: 110,
                      child: NoteMenuButton<String>(
                        tooltip: '实时来源',
                        child: const Text('当前字体'),
                        itemBuilder: (_) => const [
                          PopupMenuItem(value: 'default', child: Text('默认')),
                          PopupMenuItem(value: 'serif', child: Text('衬线')),
                          PopupMenuItem(value: 'mono', child: Text('等宽')),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 1400),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byTooltip('实时来源'));
      await tester.pumpAndSettle();
      final live = find.byKey(const ValueKey('card-menu-live-source'));
      expect(live, findsOneWidget);
      expect(
        find.descendant(of: live, matching: find.byType(TextButton)),
        findsOneWidget,
        reason: 'source is a real interactive button, not a raster copy',
      );
      final rect = tester.getRect(live);
      final sample = Offset(rect.left + 8, rect.center.dy);
      final before = await pixel(tester, capture, sample);
      final layout = cardGeometry(tester);
      final card = layout.card as Rect, menu = layout.menu as Rect;
      final neckSample = Offset((card.right + menu.left) / 2, card.center.dy);
      final neckBefore = await pixel(tester, capture, neckSample);
      final row = tester.getRect(find.widgetWithText(TextButton, '默认'));
      final rowSample = Offset(row.right - 14, row.center.dy);
      final rowBefore = await pixel(tester, capture, rowSample);
      final outsideCorner = menu.topLeft + const Offset(3, 3);
      final outsideBefore = await pixel(tester, capture, outsideCorner);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(4, 4));
      addTearDown(mouse.removePointer);
      await mouse.moveTo(rect.center);
      await tester.pumpAndSettle();
      final after = await pixel(tester, capture, sample);
      expect(
        after,
        isNot(before),
        reason: 'hover updates the lifted source material',
      );
      final neckAfter = await pixel(tester, capture, neckSample);
      for (var channel = 0; channel < 4; channel++) {
        expect(
          after[channel],
          closeTo(neckAfter[channel], 1),
          reason: 'source blank area and connection share one hover material',
        );
      }
      expect(neckAfter, isNot(neckBefore));
      await jpeg(tester, capture, 'live-source-hover');
      await mouse.moveTo(row.center);
      await tester.pumpAndSettle();
      final sourceAfterLeave = await pixel(tester, capture, sample);
      final neckAfterLeave = await pixel(tester, capture, neckSample);
      for (var channel = 0; channel < 4; channel++) {
        expect(sourceAfterLeave[channel], closeTo(before[channel], 1));
        expect(neckAfterLeave[channel], closeTo(neckBefore[channel], 1));
      }
      expect(
        await pixel(tester, capture, rowSample),
        isNot(rowBefore),
        reason: 'menu row hover takes over after source highlight clears',
      );
      await jpeg(tester, capture, 'live-menu-hover-source-cleared');
      final outsideAfter = await pixel(tester, capture, outsideCorner);
      for (var channel = 0; channel < 4; channel++) {
        expect(
          outsideAfter[channel],
          closeTo(outsideBefore[channel], 1),
          reason: 'menu row hover must remain clipped inside the rounded connected outline',
        );
      }
      await mouse.moveTo(const Offset(590, 560));
      await tester.sendEventToBinding(
        const PointerScrollEvent(
          position: Offset(590, 560),
          scrollDelta: Offset(0, 120),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        scroll.offset,
        greaterThan(0),
        reason: 'menu does not intercept background scrolling',
      );
      expect(find.byKey(const ValueKey('card-menu-items')), findsOneWidget);
      await jpeg(tester, capture, 'live-source-background-scroll');
      final afterBackground = scroll.offset;
      await tester.sendEventToBinding(
        PointerScrollEvent(
          position: tester.getCenter(live),
          scrollDelta: const Offset(0, 40),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        scroll.offset,
        greaterThan(afterBackground),
        reason: 'wheel over live source reaches its original scrollable',
      );
      final afterWheel = scroll.offset;
      await tester.dragFrom(tester.getCenter(live), const Offset(0, -40));
      await tester.pumpAndSettle();
      expect(
        scroll.offset,
        greaterThan(afterWheel),
        reason: 'touch drag over live source still scrolls its original panel',
      );
      expect(find.byKey(const ValueKey('card-menu-items')), findsOneWidget);
      await jpeg(tester, capture, 'live-source-forwarded-scroll');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('card-menu-items')), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'open menu keeps live source aligned after window width changes',
    (tester) async {
      tester.view.physicalSize = const Size(620, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await loadMenuFonts(tester);
      final capture = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: capture,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: buildNoteTheme(Brightness.dark),
            home: Scaffold(
              body: LayoutBuilder(
                builder: (context, constraints) => Center(
                  child: SizedBox(
                    width: constraints.maxWidth / 3,
                    child: NoteMenuButton<String>(
                      tooltip: '窗口字体',
                      child: const Text('默认字体'),
                      itemBuilder: (_) => const [
                        PopupMenuItem(value: 'default', child: Text('默认')),
                        PopupMenuItem(value: 'serif', child: Text('衬线')),
                        PopupMenuItem(value: 'mono', child: Text('等宽')),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byTooltip('窗口字体'));
      await tester.pumpAndSettle();
      final live = find.byKey(const ValueKey('card-menu-live-source'));
      final before = tester.getRect(live);
      final beforeCard = cardGeometry(tester).card as Rect;
      expect(before.left, closeTo(beforeCard.left, .01));
      expect(before.width, closeTo(beforeCard.width, .01));
      await jpeg(tester, capture, 'live-window-620-before-resize');
      tester.view.physicalSize = const Size(390, 700);
      await tester.pumpAndSettle();
      final after = tester.getRect(live);
      final layout = cardGeometry(tester);
      final card = layout.card as Rect, menu = layout.menu as Rect;
      expect(
        after.width,
        lessThan(before.width),
        reason: 'fixture actually changes source width',
      );
      expect(after.width, closeTo(390 / 3 * 1.2, .01));
      expect(after.left, closeTo(card.left, .01));
      expect(after.top, closeTo(card.top, .01));
      expect(after.width, closeTo(card.width, .01));
      expect(after.height, closeTo(card.height, .01));
      expect(menu.left, greaterThanOrEqualTo(12));
      expect(menu.right, lessThanOrEqualTo(378));
      await jpeg(tester, capture, 'live-window-390-after-resize');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'removing source dispatches now and retains disabled exit for 280ms',
    (tester) async {
      tester.view.physicalSize = const Size(620, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await loadMenuFonts(tester);
      final capture = GlobalKey();
      var visible = true, dispatches = 0, sourceOpens = 0;
      await tester.pumpWidget(
        RepaintBoundary(
          key: capture,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: buildNoteTheme(Brightness.dark),
            home: Scaffold(
              body: StatefulBuilder(
                builder: (context, update) => Center(
                  child: visible
                      ? SizedBox(
                          key: const ValueKey('original-source-slot'),
                          width: 110,
                          child: NoteMenuButton<String>(
                            tooltip: '可移除来源',
                            child: const Text('来源按钮'),
                            itemBuilder: (_) {
                              sourceOpens++;
                              return const [
                                PopupMenuItem(
                                  value: 'remove',
                                  child: Text('移除来源'),
                                ),
                                PopupMenuItem(
                                  value: 'again',
                                  child: Text('重复操作'),
                                ),
                              ];
                            },
                            onSelected: (_) {
                              dispatches++;
                              update(() => visible = false);
                            },
                          ),
                        )
                      : const SizedBox.shrink(),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byTooltip('可移除来源'));
      await tester.pumpAndSettle();
      final fullMenu = cardGeometry(tester).menu as Rect;
      await jpeg(tester, capture, 'source-removal-before-command');
      await tester.tap(find.widgetWithText(TextButton, '移除来源'));
      await tester.pump();
      expect(
        dispatches,
        1,
        reason: 'source-removing command dispatches without waiting for exit',
      );
      expect(find.byKey(const ValueKey('original-source-slot')), findsNothing);
      final live = find.byKey(const ValueKey('card-menu-live-source'));
      final items = find.byKey(const ValueKey('card-menu-items'));
      expect(live, findsOneWidget);
      expect(items, findsOneWidget);
      // Complete the zero-time overlay handoff and seed its detached ticker.
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      final closingMenu = cardGeometry(tester).menu as Rect;
      expect(closingMenu.width, greaterThan(0));
      expect(closingMenu.width, lessThan(fullMenu.width));
      expect(
        find
            .ancestor(of: items, matching: find.byType(IgnorePointer))
            .evaluate()
            .any((element) => (element.widget as IgnorePointer).ignoring),
        true,
        reason: 'retained menu is visible but cannot dispatch during exit',
      );
      await tester.tapAt(closingMenu.center);
      await tester.pump();
      await tester.tapAt(tester.getCenter(live));
      await tester.pump();
      expect(
        sourceOpens,
        1,
        reason: 'removed source cannot reactivate its original callback',
      );
      expect(dispatches, 1);
      await jpeg(tester, capture, 'source-removal-exit-060ms');
      await tester.pump(const Duration(milliseconds: 108));
      expect(live, findsOneWidget);
      expect(tester.getRect(live).width, greaterThan(0));
      await jpeg(tester, capture, 'source-removal-exit-168ms');
      await tester.pump(const Duration(milliseconds: 112));
      await tester.pump();
      if (live.evaluate().isNotEmpty) {
        expect(cardGeometry(tester).scale, 0.0);
        expect(cardGeometry(tester).reveal, 0.0);
        debugPrint(
          'Source removal at 280ms: scale=${cardGeometry(tester).scale}, reveal=${cardGeometry(tester).reveal}',
        );
      }
      // Observe the first frame strictly after the 280ms animation endpoint.
      await tester.pump(const Duration(milliseconds: 1));
      expect(live, findsNothing);
      expect(items, findsNothing);
      expect(find.text('移除来源'), findsNothing);
      expect(dispatches, 1);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('menu first reveal and reverse fade have no opaque sliver', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(620, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await loadMenuFonts(tester);
    final capture = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: capture,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: buildNoteTheme(Brightness.dark),
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 110,
                child: NoteMenuButton<String>(
                  tooltip: '渐变菜单',
                  child: const Text('当前字体'),
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: 'default', child: Text('默认')),
                    PopupMenuItem(value: 'serif', child: Text('衬线')),
                    PopupMenuItem(value: 'mono', child: Text('等宽')),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    final background = await pixel(tester, capture, const Offset(500, 100));
    await tester.tap(find.byTooltip('渐变菜单'));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 144));
    final scaledCard = cardGeometry(tester).card as Rect;
    // The menu extends above the source; sample its narrow entering edge in
    // that external band so the already enlarged source cannot mask a flash.
    final sampleY = (scaledCard.top - 16).floorToDouble();
    Future<int> maximumDifference(List<Offset> points) async {
      var maximum = 0;
      for (final point in points) {
        final value = await pixel(tester, capture, point);
        for (var channel = 0; channel < 3; channel++) {
          final difference = (value[channel] - background[channel]).abs();
          if (difference > maximum) maximum = difference;
        }
      }
      return maximum;
    }

    List<Offset> externalStrip() {
      final menu = cardGeometry(tester).menu as Rect;
      return [
        for (var dx = -1; dx <= 2; dx++)
          for (var dy = -2; dy <= 2; dy++)
            Offset(menu.left.floorToDouble() + dx, sampleY + dy),
      ];
    }

    Future<int> bodyDifference() {
      final menu = cardGeometry(tester).menu as Rect;
      return maximumDifference([Offset(menu.right - 14, sampleY)]);
    }

    await tester.pump(const Duration(milliseconds: 8));
    final first = await maximumDifference(externalStrip());
    expect(
      first,
      lessThanOrEqualTo(2),
      reason:
          'first menu frame must not draw an opaque blue line or glass strip',
    );
    await jpeg(tester, capture, 'font-reveal-008ms');
    await tester.pump(const Duration(milliseconds: 64));
    final early = await bodyDifference();
    await jpeg(tester, capture, 'font-reveal-072ms');
    await tester.pump(const Duration(milliseconds: 72));
    final middle = await bodyDifference();
    await jpeg(tester, capture, 'font-reveal-144ms');
    await tester.pump(const Duration(milliseconds: 72));
    final full = await bodyDifference();
    expect(early, greaterThan(0));
    expect(middle, greaterThan(early));
    expect(full, greaterThan(middle));
    await jpeg(tester, capture, 'font-reveal-complete');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 160));
    final reversed = await maximumDifference(externalStrip());
    debugPrint(
      'Raw RGB delta from flat background: first8ms=$first, 72ms=$early, 144ms=$middle, complete=$full, reverse160ms=$reversed',
    );
    expect(
      reversed,
      lessThanOrEqualTo(2),
      reason: 'reverse reveal returns the external strip to background before source shrinks',
    );
    await jpeg(tester, capture, 'font-reverse-160ms');
    await tester.pump(const Duration(milliseconds: 120));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('card-menu-items')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  for (final bottom in [false, true]) {
    testWidgets(
      'genuinely narrow font menu connects ${bottom ? 'up' : 'down'}',
      (tester) async {
        tester.view.physicalSize = const Size(240, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await loadMenuFonts(tester);
        final capture = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: capture,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildNoteTheme(Brightness.dark),
              home: Scaffold(
                body: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 60),
                  child: Align(
                    alignment: bottom
                        ? Alignment.bottomCenter
                        : Alignment.topCenter,
                    child: NoteMenuButton<String>(
                      tooltip: '窄屏字体',
                      child: const Text('默认字体'),
                      itemBuilder: (_) => const [
                        PopupMenuItem(value: 'default', child: Text('默认')),
                        PopupMenuItem(value: 'serif', child: Text('衬线')),
                        PopupMenuItem(value: 'mono', child: Text('等宽')),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        final source = tester.getRect(find.byTooltip('窄屏字体'));
        await tester.tap(find.byTooltip('窄屏字体'));
        await tester.pumpAndSettle();
        final layout = cardGeometry(tester);
        expect(layout.horizontal, false);
        expect(layout.positive, !bottom);
        final card = layout.card as Rect, menu = layout.menu as Rect;
        expect(card.width, closeTo(source.width * 1.2, .01));
        expect(
          bottom ? card.top - menu.bottom : menu.top - card.bottom,
          closeTo(28, .01),
        );
        expect(menu.left, greaterThanOrEqualTo(12));
        expect(menu.right, lessThanOrEqualTo(228));
        await jpeg(tester, capture, 'font-narrow-${bottom ? 'up' : 'down'}');
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final width in [320.0, 390.0, 1180.0]) {
    for (final brightness in Brightness.values) {
      testWidgets(
        'real text panel font and alignment $width ${brightness.name}',
        (tester) async {
          tester.view.physicalSize = Size(width, 900);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          await tester.runAsync(() async {
            for (final font in {
              'NotoSansSC': 'assets/fonts/NotoSansSC-Regular.ttf',
              'NotoSerifSC': 'assets/fonts/NotoSerifSC-Regular.ttf',
              'NotoSansMono': 'assets/fonts/NotoSansMono-Regular.ttf',
              'packages/lucide_icons_flutter/Lucide':
                  'packages/lucide_icons_flutter/assets/lucide.ttf',
            }.entries) {
              await (FontLoader(
                font.key,
              )..addFont(loadFontFixture(font.value))).load();
            }
          });
          final boundary = GlobalKey();
          final original = NoteObject(
            id: 'original',
            type: ObjectType.text,
            text: '保留原文 Text',
            fontFamily: 'sans-serif',
          );
          NoteObject? result;
          var completed = false;
          await tester.pumpWidget(
            RepaintBoundary(
              key: boundary,
              child: MaterialApp(
                debugShowCheckedModeBanner: false,
                theme: buildNoteTheme(brightness),
                builder: (context, child) => MediaQuery(
                  data: MediaQuery.of(context).copyWith(
                    padding: const EdgeInsets.only(top: 24, bottom: 20),
                    textScaler: TextScaler.linear(width < 600 ? 1.6 : 1),
                  ),
                  child: child!,
                ),
                home: Scaffold(
                  body: Builder(
                    builder: (context) => TextButton(
                      child: const Text('打开文字'),
                      onPressed: () async {
                        result = await showTextDialog(
                          context,
                          object: original,
                          anchor: const Rect.fromLTWH(72, 48, 44, 44),
                          toolbar: const Rect.fromLTWH(28, 48, 220, 56),
                        );
                        completed = true;
                      },
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.tap(find.text('打开文字'));
          await tester.pumpAndSettle();
          await tester.ensureVisible(find.byTooltip('字体'));
          await tester.pumpAndSettle();
          final panel = tester.getRect(find.byType(NoteDialog));
          final panelRoute = ModalRoute.of(
            tester.element(find.byType(NoteDialog)),
          );
          final source = tester.getRect(find.byTooltip('字体'));
          Focus.of(tester.element(find.text('默认'))).requestFocus();
          await tester.pump();
          final previousFocus = FocusManager.instance.primaryFocus;
          await tester.tap(find.byTooltip('字体'));
          await tester.pumpAndSettle();
          var geometry = cardGeometry(tester);
          final card = geometry.card as Rect;
          final menu = geometry.menu as Rect;
          expect(card.width, closeTo(source.width * 1.2, .01));
          expect(card.height, closeTo(source.height * 1.2, .01));
          expect(menu.width, greaterThanOrEqualTo(160));
          expect(menu.left, greaterThanOrEqualTo(12));
          expect(menu.right, lessThanOrEqualTo(width - 12));
          expect(menu.top, greaterThanOrEqualTo(36));
          expect(menu.bottom, lessThanOrEqualTo(868));
          if (geometry.horizontal as bool) {
            expect(
              (geometry.positive as bool)
                  ? menu.left - card.right
                  : card.left - menu.right,
              closeTo(28, .01),
            );
          } else {
            expect(
              (geometry.positive as bool)
                  ? menu.top - card.bottom
                  : card.top - menu.bottom,
              closeTo(28, .01),
            );
          }
          expect(
            panelRoute!.isCurrent,
            true,
            reason: 'opening font menu adds no modal route',
          );
          if (width == 390) {
            expect(
              panel.contains(menu.topLeft) && panel.contains(menu.bottomRight),
              false,
              reason: 'narrow font menu extends beyond the text panel',
            );
          }
          await jpeg(
            tester,
            boundary,
            'text-font-${width.toInt()}-${brightness.name}',
          );
          // Glass picks up the palette underneath. Compare either side of each
          // divider: a row highlight produces a step, the backdrop only a gradient.
          final colors = await tester.runAsync(() async {
            final image =
                await (boundary.currentContext!.findRenderObject()!
                        as RenderRepaintBoundary)
                    .toImage();
            try {
              final data = (await image.toByteData(
                format: ui.ImageByteFormat.rawRgba,
              ))!;
              return [
                for (final label in ['默认', '衬线', '等宽'])
                  (() {
                    final rect = tester.getRect(
                      find.widgetWithText(TextButton, label).last,
                    );
                    int sample(double y) => data.getUint32(
                      (y.floor() * image.width + rect.right.floor() - 14) * 4,
                    );
                    return (sample(rect.top + 5), sample(rect.bottom - 5));
                  })(),
              ];
            } finally {
              image.dispose();
            }
          });
          for (var i = 1; i < colors!.length; i++) {
            for (final shift in [0, 8, 16, 24]) {
              expect(
                ((colors[i].$1 >> shift) & 255) -
                    ((colors[i - 1].$2 >> shift) & 255),
                inInclusiveRange(-12, 12),
                reason: 'opening must not highlight a default row',
              );
            }
          }
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pumpAndSettle();
          expect(find.byType(NoteDialog), findsOneWidget);
          expect(FocusManager.instance.primaryFocus, same(previousFocus));
          await tester.tap(find.byTooltip('字体'));
          await tester.pumpAndSettle();
          await tester.tap(find.widgetWithText(TextButton, '衬线'));
          await tester.pumpAndSettle();
          expect(find.byType(NoteDialog), findsOneWidget);
          expect(find.text('衬线'), findsOneWidget);
          await tester.tap(find.byTooltip('文字对齐'));
          await tester.pumpAndSettle();
          geometry = cardGeometry(tester);
          final alignMenu = geometry.menu as Rect;
          expect(alignMenu.left, greaterThanOrEqualTo(12));
          expect(alignMenu.right, lessThanOrEqualTo(width - 12));
          await jpeg(
            tester,
            boundary,
            'text-align-${width.toInt()}-${brightness.name}',
          );
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pumpAndSettle();
          expect(find.byType(NoteDialog), findsOneWidget);
          expect(find.bySemanticsLabel('居中'), findsOneWidget);
          await tester.tap(find.text('取消'));
          await tester.pumpAndSettle();
          expect(completed, true);
          expect(result, isNull);
          expect(original.text, '保留原文 Text');
          expect(original.fontFamily, 'sans-serif');
          expect(original.textAlign, 'left');
          expect(tester.takeException(), isNull);
        },
      );
    }
  }
}
