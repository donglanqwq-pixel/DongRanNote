import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/ui/answer_curtain.dart';
import 'package:lightweight_notes/ui/common.dart';
import 'package:lightweight_notes/ui/editor_screen.dart';
import 'package:lightweight_notes/ui/floating_toolbar.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';
import 'package:lightweight_notes/ui/toolbar_geometry.dart';

import 'support/font_fixtures.dart';
import 'support/test_frame.dart';
import 'support/test_view.dart';

void main() {
  setUpAll(
    () => loadTestFonts([
      FixtureFont.sans,
      FixtureFont.genericSans,
      FixtureFont.lucide,
    ]),
  );

  void narrowView(WidgetTester tester) {
    tester.useView(
      const Size(390, 844),
      textScale: 1.8,
      safeArea: const FakeViewPadding(top: 28, bottom: 20),
    );
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
  }

  Future<void> shot(WidgetTester tester, GlobalKey key, String name) async {
    await tester.runAsync(
      () => saveTestFrame(
        key,
        'artifacts/reports/verification/grip-clearance/$name.jpg',
        jpegQuality: 88,
        rawRgba: true,
      ),
    );
  }

  testWidgets('grip clearance: split center drag clears the real toolbar', (
    tester,
  ) async {
    narrowView(tester);
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    await repo.saveSettings({
      'theme': 'dark',
      'toolbarDock': 'top',
      'toolbarX': .5,
      'toolbarY': .5,
    });
    final first = await repo.createNotebook('题目');
    final second = await repo.createNotebook('答案');
    final capture = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: capture,
        child: NotesApp(repository: repo),
      ),
    );
    Future<void> tap(Finder finder) async {
      await tester.ensureVisible(finder);
      await tester.pumpAndSettle();
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    await tester.pumpAndSettle();
    await tap(find.text(first.title));
    await tap(find.byTooltip('更多工具'));
    await tap(find.byTooltip('笔记与页面'));
    await tap(find.text('分屏打开'));
    await tap(find.text(second.title).last);
    expect(find.byType(EditorWorkspace), findsOneWidget);
    expect(find.byType(NoteCanvas), findsNWidgets(2));
    await tap(find.byTooltip('关闭笔记与页面'));
    await tap(find.byTooltip('更多工具'));
    final toolbar = tester.widget<FloatingToolbar>(
      find.byType(FloatingToolbar),
    );
    final bar = tester.getRect(find.byKey(toolbar.geometry!.surfaceKey));
    final grip = find.byKey(const ValueKey('split-divider'));
    final firstPane = find.byWidgetPredicate(
      (widget) => widget is NoteCanvas && widget.editor.notebook.id == first.id,
    );
    final before = tester.getSize(firstPane).height;
    // Guard the repro itself: without avoidance the centered grip is covered.
    expect(bar.contains(const Offset(195, 422)), isTrue);
    expect(tester.getSize(grip), const Size.square(44));
    expect(grip.hitTestable(), findsOneWidget);
    expect(tester.getRect(grip).overlaps(bar), isFalse);
    await shot(tester, capture, 'split-obstructed-center');
    await tester.dragFrom(
      tester.getCenter(grip),
      const Offset(0, 90),
      kind: PointerDeviceKind.touch,
    );
    await tester.pumpAndSettle();
    expect(tester.getSize(firstPane).height, closeTo(before + 90, 1));
    expect(find.byType(FloatingToolbar), findsOneWidget);
    await shot(tester, capture, 'split-dragged');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await repo.close();
  });

  testWidgets('grip clearance: curtain close and drag clear a full toolbar', (
    tester,
  ) async {
    narrowView(tester);
    final geometry = FloatingToolbarGeometry();
    final capture = GlobalKey();
    var visible = false;
    var closeCount = 0;
    // Use the actual two production components without split-pane coordinate
    // changes: the toolbar covers both original control centers at once.
    await tester.pumpWidget(
      RepaintBoundary(
        key: capture,
        child: MaterialApp(
          theme: ThemeData(brightness: Brightness.dark),
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                return Stack(
                  children: [
                    const Positioned.fill(
                      child: ColoredBox(color: Color(0xff253849)),
                    ),
                    if (visible)
                      Positioned.fill(
                        child: AnswerCurtain(
                          toolbar: geometry,
                          onClose: () => setState(() {
                            visible = false;
                            closeCount++;
                          }),
                        ),
                      ),
                    FloatingToolbar(
                      geometry: geometry,
                      dock: 'top',
                      position: const Offset(.5, .03),
                      onPlacementChanged: (_) {},
                      children: [
                        ToolButton(
                          icon: LucideIcons.blinds,
                          label: '打开答案幕布',
                          compact: true,
                          onPressed: () => setState(() => visible = true),
                        ),
                        for (var i = 0; i < 8; i++)
                          ToolButton(
                            icon: LucideIcons.penLine,
                            label: '书写工具 $i',
                            compact: true,
                            onPressed: () {},
                          ),
                      ],
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    Future<void> open() async {
      await tester.tap(find.byTooltip('打开答案幕布'));
      await tester.pumpAndSettle();
      expect(find.byType(AnswerCurtain), findsOneWidget);
    }

    final handle = find.byKey(const ValueKey('answer-curtain-handle'));
    final close = find.byTooltip('关闭答案幕布');
    final cover = find.byKey(const ValueKey('answer-curtain-cover'));
    await open();
    final bar = tester.getRect(find.byKey(geometry.surfaceKey));
    expect(bar.contains(const Offset(195, 52)), isTrue);
    expect(bar.contains(const Offset(358, 60)), isTrue);
    expect(handle.hitTestable(), findsOneWidget);
    expect(close.hitTestable(), findsOneWidget);
    expect(tester.getSize(handle), const Size.square(48));
    expect(tester.getRect(handle).overlaps(bar), isFalse);
    expect(tester.getRect(close).overlaps(bar), isFalse);
    await shot(tester, capture, 'curtain-obstructed-controls');
    await tester.tap(close);
    await tester.pumpAndSettle();
    expect(find.byType(AnswerCurtain), findsNothing);
    expect(closeCount, 1);
    await open();
    await tester.dragFrom(
      tester.getCenter(handle),
      const Offset(0, 180),
      kind: PointerDeviceKind.touch,
    );
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(cover).dy, greaterThan(100));
    await shot(tester, capture, 'curtain-revealed');
    await tester.dragFrom(
      tester.getCenter(handle),
      const Offset(0, -350),
      kind: PointerDeviceKind.touch,
    );
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(cover).dy, 0);
    expect(close.hitTestable(), findsOneWidget);
    await tester.tap(close);
    await tester.pumpAndSettle();
    expect(closeCount, 2);
    expect(find.byType(AnswerCurtain), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    geometry.dispose();
  });
}
