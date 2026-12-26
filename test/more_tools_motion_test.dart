import 'support/font_fixtures.dart';

import 'package:lightweight_notes/core/models.dart';

import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/ui/common.dart';
import 'package:lightweight_notes/ui/editor_screen.dart';

void main() {
  Future<LibraryRepository> open(
    WidgetTester tester, {
    String theme = 'light',
    Size size = const Size(1100, 850),
    double scale = 1,
    GlobalKey? boundary,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;

    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    await repo.saveSettings({...repo.settings, 'theme': theme});
    await repo.createNotebook('菜单测试');
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: NotesApp(repository: repo),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('菜单测试'));
    await tester.pumpAndSettle();
    return repo;
  }

  Future<void> close(WidgetTester tester, LibraryRepository repo) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    await repo.close();
  }

  Future<void> utility(WidgetTester tester) async {
    await tester.tap(find.byTooltip('更多工具'));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('toolbar-secondary-actions')),
      findsOneWidget,
    );
    await tester.ensureVisible(find.byTooltip('笔记与页面'));
    await tester.tap(find.byTooltip('笔记与页面'));
    await tester.pumpAndSettle();
  }

  testWidgets('direct secondary row and collapse animation', (tester) async {
    final repo = await open(tester);
    await utility(tester);
    final toolbar = find.byKey(const ValueKey('floating-toolbar'));
    double? mainExpandedWidth;
    double opacity(String key) {
      final target = find.byKey(ValueKey(key));
      return target.evaluate().isEmpty
          ? 0
          : tester.widget<Opacity>(target).opacity;
    }

    final collapse = tester.widget<ToolButton>(
      find.byWidgetPredicate((w) => w is ToolButton && w.label == '收起工具栏'),
    );
    await tester.ensureVisible(find.byTooltip('收起工具栏'));
    await tester.tap(find.byTooltip('收起工具栏'));
    collapse.onPressed!(); // Stale callback cannot dispatch twice.
    await tester.pump();
    // Collapse waits for brush writes before beginning its visual exit.
    await tester.pump();
    expect(find.byKey(const ValueKey('editor-utility-panel')), findsOneWidget);
    expect(find.byTooltip('收起工具栏').hitTestable(), findsNothing);

    var sawIntactFade = false;
    var sawHiddenMorph = false;
    var sawBallFade = false;
    // Retiring the secondary row can change the expanded shell length.
    // Measure its main-row width when the glyph fade actually starts.
    // Auxiliary layers retire first, then the main shell runs its
    // 112 ms glyph fade / 168 ms morph / final 56 ms ball fade.
    for (var frame = 0; frame < 40; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
      final width = tester.getSize(toolbar).width;
      final glyphs = opacity('toolbar-collapse-expanded-opacity');
      final ball = opacity('toolbar-collapse-bubble-opacity');
      if (glyphs > 0 && glyphs < 1) {
        mainExpandedWidth ??= width;
        sawIntactFade = true;
        expect(width, closeTo(mainExpandedWidth, .01));
        expect(ball, 0);
      }
      if (sawIntactFade && width > 44.01 && width < mainExpandedWidth! - .01) {
        sawHiddenMorph = true;
        expect(glyphs, 0);
      }
      if (ball > 0 && ball < 1) {
        sawBallFade = true;
        expect(glyphs, 0);
      }
      expect(find.byTooltip('收起工具栏').hitTestable(), findsNothing);
      if (ball < 1) {
        expect(find.byTooltip('展开工具栏').hitTestable(), findsNothing);
      }
    }
    expect(sawIntactFade, isTrue);
    expect(sawHiddenMorph, isTrue);
    expect(sawBallFade, isTrue);
    final expandedWidth = mainExpandedWidth!;

    expect(find.byType(EditorScreen), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('editor-utility-panel')), findsNothing);
    expect(
      find.byKey(const ValueKey('collapsed-toolbar-ball')),
      findsOneWidget,
    );
    expect(tester.getSize(toolbar), const Size.square(44));
    expect(opacity('toolbar-collapse-bubble-opacity'), 1);
    await tester.tap(find.byTooltip('展开工具栏'));
    await tester.pump();

    await tester.pump(const Duration(milliseconds: 140));
    expect(tester.getSize(toolbar).width, inExclusiveRange(44, expandedWidth));
    expect(opacity('toolbar-collapse-expanded-opacity'), 0);
    expect(find.byTooltip('更多工具').hitTestable(), findsNothing);
    await tester.pump(const Duration(milliseconds: 56));
    expect(tester.getSize(toolbar).width, closeTo(expandedWidth, .01));
    expect(
      opacity('toolbar-collapse-expanded-opacity'),
      inExclusiveRange(0, 1),
    );

    await tester.pumpAndSettle();
    expect(tester.getSize(toolbar).width, expandedWidth);
    expect(find.byTooltip('更多工具').hitTestable(), findsOneWidget);
    await utility(tester);
    await tester.tap(find.byTooltip('关闭笔记与页面'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('editor-utility-panel')), findsNothing);
    expect(find.byType(EditorScreen), findsOneWidget);
    expect(tester.takeException(), isNull);
    await close(tester, repo);
  });

  testWidgets(
    'compact utility keeps canvas live then opens content-width settings',
    (tester) async {
      final repo = await open(tester);
      final canvas = find.byKey(const ValueKey('note-canvas'));
      final bounds = tester.getRect(canvas);
      final barriers = find.byType(ModalBarrier).evaluate().length;
      await utility(tester);
      final panel = find.byKey(const ValueKey('editor-utility-panel'));
      expect(tester.getSize(panel).width, 340);
      expect(tester.getRect(canvas), bounds);
      expect(find.byType(ModalBarrier).evaluate().length, barriers);
      final state = tester.state(find.byType(EditorScreen)) as dynamic;
      final before = (state.editor.notebook as Notebook).pages
          .expand((p) => p.objects)
          .length;
      final gesture = await tester.startGesture(
        const Offset(800, 300),
        kind: ui.PointerDeviceKind.stylus,
      );
      await gesture.moveTo(const Offset(850, 350));
      await gesture.up();
      await tester.pumpAndSettle();
      expect(
        (state.editor.notebook as Notebook).pages
            .expand((p) => p.objects)
            .length,
        greaterThan(before),
      );
      expect(panel, findsOneWidget);
      final settings = find.descendant(
        of: find.byKey(const ValueKey('toolbar-secondary-actions')),
        matching: find.byTooltip('设置'),
      );
      if (settings.evaluate().isEmpty) {
        await tester.tap(find.byTooltip('更多工具'));
        await tester.pumpAndSettle();
      }
      expect(settings, findsOneWidget);
      await tester.ensureVisible(settings);
      await tester.tap(settings);
      await tester.pumpAndSettle();
      expect(panel, findsNothing);
      expect(
        tester
            .getSize(find.byKey(const ValueKey('editor-settings-panel')))
            .width,
        520,
      );
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(EditorScreen), findsOneWidget);
      await close(tester, repo);
    },
  );

  for (final theme in ['light', 'dark']) {
    for (final size in [const Size(390, 844), const Size(1100, 850)]) {
      testWidgets('menu actual render $theme $size large text midpoint and end', (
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
        final boundary = GlobalKey();
        final repo = await open(
          tester,
          theme: theme,
          size: size,
          scale: 1.6,
          boundary: boundary,
        );
        Future<void> capture(String stage) => tester.runAsync(() async {
          final image =
              await (boundary.currentContext!.findRenderObject()!
                      as RenderRepaintBoundary)
                  .toImage();
          final data = await image.toByteData(format: ui.ImageByteFormat.png);
          final file = File(
            'artifacts/reports/verification/donglan/menu-motion-$theme-${size.width.toInt()}-$stage.png',
          );
          await file.parent.create(recursive: true);
          await file.writeAsBytes(data!.buffer.asUint8List());
          image.dispose();
        });
        await tester.ensureVisible(find.byTooltip('更多工具'));
        await tester.tap(find.byTooltip('更多工具'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 90));
        await capture('midpoint');
        await tester.pumpAndSettle();
        await capture('open');
        expect(tester.takeException(), isNull);
        await tester.ensureVisible(find.byTooltip('更多工具'));
        await tester.tap(find.byTooltip('更多工具'));
        await tester.pumpAndSettle();
        await close(tester, repo);
      });
    }
  }
}
