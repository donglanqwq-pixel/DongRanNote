import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/geometry.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/paper_space.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/ui/editor_screen.dart';
import 'package:lightweight_notes/ui/answer_curtain.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';
import 'package:lightweight_notes/ui/floating_toolbar.dart';
import 'package:lightweight_notes/ui/menu_motion.dart';
import 'package:lightweight_notes/ui/markdown_reading.dart';
import 'package:lightweight_notes/ui/toolbar_geometry.dart';

import 'support/font_fixtures.dart';
import 'support/test_frame.dart';
import 'support/test_view.dart';

// Optional review evidence, using the same capture helper as the reading tests:
// --dart-define=PAPER_WORKSPACE_CAPTURE=true
// --dart-define=PAPER_WORKSPACE_VIEW=narrow-dark (or wide-light; default: both).
const _captureFrames = bool.fromEnvironment('PAPER_WORKSPACE_CAPTURE');
const _onlyView = String.fromEnvironment('PAPER_WORKSPACE_VIEW');
const _sourceId = 'paper-flow-source';
const _targetId = 'paper-flow-target';
const _sourceTitle = '两题之间的演算';
const _targetTitle = '摘录复习纸';

String _manuscript(Notebook note) => jsonEncode({
  ...note.toJson(),
  // The editor creates disposable trailing sheets on open. Compare every
  // original page and all notebook metadata, not those generated identities.
  'pages': [
    for (final page in note.pages)
      if (!page.automaticBlank) page.toJson(),
  ],
});

typedef _View = ({String name, Size size, double textScale, String theme});

const _views = <_View>[
  (name: 'wide-light', size: Size(1220, 860), textScale: 1, theme: 'light'),
  (name: 'narrow-dark', size: Size(390, 900), textScale: 1.6, theme: 'dark'),
];

Notebook _sourceNote() => Notebook(
  id: _sourceId,
  title: _sourceTitle,
  pages: [
    NotePage(
      id: 'questions',
      width: 400,
      height: 600,
      objects: [
        NoteObject(
          id: 'question-one',
          type: ObjectType.text,
          text: '1. 求数列的极限。',
          position: const Offset(60, 70),
          width: 280,
          height: 34,
          fontSize: 18,
        ),
        NoteObject(
          id: 'source-working',
          type: ObjectType.ink,
          position: const Offset(90, 120),
          width: 100,
          height: 20,
          points: const [
            InkPoint(0, 10, pressure: .4, time: 1),
            InkPoint(45, 0, pressure: .8, time: 20),
            InkPoint(100, 20, pressure: .6, time: 40),
          ],
        ),
        NoteObject(
          id: 'question-two',
          type: ObjectType.text,
          text: '2. 证明函数连续。',
          position: const Offset(60, 300),
          width: 280,
          height: 34,
          fontSize: 18,
        ),
      ],
    ),
  ],
);

Future<void> _settle(WidgetTester tester) async {
  // Give the real repository, media decoder and autosave futures execution
  // time, without waiting indefinitely on an editor's recurring timers.
  for (var i = 0; i < 20; i++) {
    await tester.pump(const Duration(milliseconds: 25));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
  }
  await tester.pump();
}

class _WorkspaceFlow {
  _WorkspaceFlow(this.tester, this.view);

  final WidgetTester tester;
  final _View view;
  final store = MemoryKeyValueStore();
  final capture = GlobalKey();
  late LibraryRepository repo;

  Future<void> open() async {
    tester.useView(
      view.size,
      textScale: view.textScale,
      safeArea: const FakeViewPadding(top: 24, bottom: 20),
    );
    repo = (await tester.runAsync(() async {
      final repository = await LibraryRepository.open(store: store);
      await repository.saveSettings({
        'theme': view.theme,
        'toolbarDock': 'bottom',
        'pencilTool': 'pen',
      });
      await repository.saveNotebook(_sourceNote());
      await repository.saveNotebook(
        Notebook(
          id: _targetId,
          title: _targetTitle,
          pages: [NotePage(id: 'review', width: 400, height: 600)],
        ),
      );
      return repository;
    }))!;
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await _settle(tester);
      await tester.runAsync(repo.close);
    });
    await mount();
    await tap(find.text(_sourceTitle));
    expect(find.byType(EditorWorkspace), findsOneWidget);
  }

  Future<void> mount() async {
    await tester.pumpWidget(
      RepaintBoundary(
        key: capture,
        child: NotesApp(key: UniqueKey(), repository: repo),
      ),
    );
    await _settle(tester);
  }

  Finder pane(String id) => find.byWidgetPredicate(
    (widget) => widget is NoteCanvas && widget.editor.notebook.id == id,
  );

  NoteCanvas canvas(String id) => tester.widget<NoteCanvas>(pane(id));
  NotePage page(String id) => canvas(id).editor.page;

  Offset screen(String id, Offset point) {
    final state = tester.state<NoteCanvasState>(pane(id));
    final box = tester.renderObject<RenderBox>(pane(id));
    return box.localToGlobal(state.pageToScreen(point));
  }

  Future<void> tap(Finder target) async {
    expect(target, findsOneWidget);
    await tester.ensureVisible(target);
    await _settle(tester);
    await tester.tap(target);
    await _settle(tester);
  }

  Finder get visibleSidebar =>
      find.byKey(const ValueKey('editor-utility-panel')).hitTestable();

  Future<void> tapTransition(Finder target, String stage) async {
    expect(target, findsOneWidget);
    await tester.ensureVisible(target);
    await _settle(tester);
    expect(target.hitTestable(), findsOneWidget);
    await tester.tap(target.hitTestable());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 70));
    await shot(stage);
    await _settle(tester);
  }

  Future<void> sidebar() async {
    if (visibleSidebar.evaluate().isNotEmpty) {
      expect(visibleSidebar, findsOneWidget);
      return;
    }
    if (find.byTooltip('笔记与页面').hitTestable().evaluate().isEmpty) {
      await tap(find.byTooltip('更多工具').hitTestable());
    }
    await tap(find.byTooltip('笔记与页面').hitTestable());
  }

  Future<void> closeSidebar() async {
    if (visibleSidebar.evaluate().isEmpty) return;
    expect(visibleSidebar, findsOneWidget);
    // Commands lower down can scroll the heading out of view. Reveal the
    // actual close button before hit-testing it; its absence on screen does
    // not mean that the panel has closed. Scope to the one visible panel so
    // a retained inactive pane cannot supply a different close button.
    final close = find.descendant(
      of: visibleSidebar,
      matching: find.byTooltip('关闭笔记与页面'),
    );
    expect(close, findsOneWidget);
    await tester.ensureVisible(close);
    await _settle(tester);
    expect(close.hitTestable(), findsOneWidget);
    await tester.tap(close.hitTestable());
    await _settle(tester);
    expect(visibleSidebar, findsNothing);
  }

  Future<void> stroke(String id, Offset start) async {
    expect(visibleSidebar, findsNothing);
    final position = screen(id, start);
    final box = tester.renderObject<RenderBox>(pane(id));
    expect(tester.getRect(pane(id)).contains(position), isTrue);
    expect(
      tester.hitTestOnBinding(position).path.any((hit) => hit.target == box),
      isTrue,
      reason: 'The pen must reach this notebook canvas, not a covering panel.',
    );
    final gesture = await tester.startGesture(
      position,
      kind: PointerDeviceKind.stylus,
    );
    await gesture.moveTo(screen(id, start + const Offset(16, 8)));
    await tester.pump(const Duration(milliseconds: 20));
    await gesture.moveTo(screen(id, start + const Offset(40, -6)));
    await gesture.up();
    await _settle(tester);
  }

  Future<void> shot(String stage) async {
    if (!_captureFrames) return;
    await tester.runAsync(
      () => saveTestFrame(
        capture,
        'artifacts/reports/paper-space/${view.name}-$stage.jpg',
        jpegQuality: 88,
        rawRgba: true,
      ),
    );
  }

  Future<void> leave() async {
    await closeSidebar();
    // Escape dismisses the expanded tool row and selection before exiting.
    // Keep that actual user path, rather than calling the save implementation.
    for (
      var layer = 0;
      layer < 4 && find.byType(EditorWorkspace).evaluate().isNotEmpty;
      layer++
    ) {
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _settle(tester);
    }
    expect(find.byType(EditorWorkspace), findsNothing);
    expect(find.text(_sourceTitle), findsOneWidget);
  }

  Future<void> reopenRepository(String title) async {
    await tester.pumpWidget(const SizedBox());
    await _settle(tester);
    await tester.runAsync(repo.close);
    repo = (await tester.runAsync(() => LibraryRepository.open(store: store)))!;
    await mount();
    await tap(find.text(title));
    expect(find.byType(EditorWorkspace), findsOneWidget);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(
    () => loadTestFonts([
      FixtureFont.sans,
      FixtureFont.genericSans,
      FixtureFont.lucide,
    ]),
  );

  for (final view in _views.where(
    (view) => _onlyView.isEmpty || view.name == _onlyView,
  )) {
    testWidgets(
      'growing a fold keeps the committed ink visible on the next frame ${view.name}',
      (tester) async {
        final flow = _WorkspaceFlow(tester, view);
        await flow.open();
        final editor = flow.canvas(_sourceId).editor;
        editor.changePaper(editor.page.insertFold(180, 100), '展开');
        await _settle(tester);
        final before = editor.page;
        final bottom = before.objects.last;
        // The wide layout initially fits 400 pt to 1220 px. Frame both
        // lines before touching the paper, never between the two strokes.
        final canvas = flow.pane(_sourceId);
        const lines = Rect.fromLTRB(110, 237, 205, 324);
        final lastPoint = flow.screen(_sourceId, lines.bottomRight);
        if (!tester.getRect(canvas).contains(lastPoint)) {
          tester.state<NoteCanvasState>(canvas).revealPageRect(lines);
          await _settle(tester);
        }
        final start = flow.screen(_sourceId, const Offset(110, 264));
        final pen = await tester.startGesture(
          start,
          kind: PointerDeviceKind.stylus,
        );
        await pen.moveTo(flow.screen(_sourceId, const Offset(143, 271)));
        await tester.pump(const Duration(milliseconds: 16));
        await pen.moveTo(flow.screen(_sourceId, const Offset(205, 237)));
        await pen.up();
        await tester.pump();
        expect(editor.page.height, before.height + 120);
        expect(editor.page.objects.last.type, ObjectType.ink);
        expect(
          editor.page.objects.singleWhere((o) => o.id == bottom.id).position,
          bottom.position.translate(0, 120),
        );
        expect(flow.screen(_sourceId, const Offset(110, 264)), start);
        expect(
          find.byKey(const ValueKey('paper-resize-questions')),
          findsNothing,
        );
        await flow.shot('extension-commit');
        await flow.stroke(_sourceId, const Offset(110, 316));
        expect(editor.page.objects.length, before.objects.length + 2);
        expect(editor.page.height, before.height + 120);
        await flow.shot('extension-next');
        editor.undo();
        editor.undo();
        await _settle(tester);
        expect(editor.page.toJson(), before.toJson());
      },
    );

    testWidgets(
      'fold, write, trace and reopen through workspace ${view.name}',
      (tester) async {
        final flow = _WorkspaceFlow(tester, view);
        await flow.open();
        final original = flow.page(_sourceId);
        final firstQuestion = original.objects.first.toJson();
        final secondQuestion = original.objects.last;

        await flow.sidebar();
        await flow.shot('fold-sidebar');
        await flow.tap(find.text('折叠纸张'));
        // The explicit fold command exits after one completed pull gesture.
        await flow.closeSidebar();
        final pull = await tester.startGesture(
          flow.screen(_sourceId, const Offset(200, 180)),
          kind: PointerDeviceKind.stylus,
        );
        await pull.moveBy(const Offset(0, 96));
        await tester.pump();
        await flow.shot('fold-pull');
        await pull.up();
        await _settle(tester);
        final fold = flow.page(_sourceId).folds.single;
        expect(fold.collapsed, isFalse);
        expect(fold.y, closeTo(180, 1));
        expect(fold.extent, greaterThan(40));
        expect(flow.page(_sourceId).objects.first.toJson(), firstQuestion);
        expect(
          flow.page(_sourceId).objects.last.position,
          secondQuestion.position.translate(0, fold.extent),
        );

        await flow.stroke(_sourceId, Offset(110, fold.y + fold.extent * .4));
        final answer = flow
            .page(_sourceId)
            .objects
            .singleWhere(
              (object) => !original.objects.any((old) => old.id == object.id),
            );
        expect(answer.type, ObjectType.ink);
        expect(answer.points.length, greaterThanOrEqualTo(2));
        final expanded = jsonEncode(flow.page(_sourceId).toJson());
        await flow.shot('fold-written');

        final edge = find.byKey(const ValueKey('paper-fold-edge-0'));
        await tester.tap(edge);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 70));
        await flow.shot('fold-close-mid');
        await _settle(tester);
        expect(flow.page(_sourceId).folds.single.collapsed, isTrue);
        expect(
          flow.page(_sourceId).objects.any((o) => o.id == answer.id),
          isFalse,
        );
        expect(
          flow
              .page(_sourceId)
              .objects
              .singleWhere((o) => o.id == secondQuestion.id)
              .position,
          secondQuestion.position,
        );
        expect(flow.page(_sourceId).objects.first.toJson(), firstQuestion);
        await flow.shot('fold-closed');
        await flow.tap(edge);
        expect(jsonEncode(flow.page(_sourceId).toJson()), expanded);

        await flow.sidebar();
        await flow.tap(find.text('平行纸面'));
        await flow.tapTransition(find.text('新建纸面'), 'parallel-new-mid');
        expect(flow.page(_sourceId).faces.map((face) => face.name), [
          '纸面 1',
          '纸面 2',
        ]);
        expect(flow.page(_sourceId).activeFace, 1);
        expect(flow.page(_sourceId).objects, isEmpty);
        await flow.shot('parallel-new-sidebar');
        await flow.closeSidebar();
        await flow.shot('parallel-new-before-ink');
        await flow.stroke(_sourceId, const Offset(100, 90));
        final secondFaceInk = flow.page(_sourceId).objects.single;
        expect(secondFaceInk.type, ObjectType.ink);
        await flow.sidebar();
        final beforeTrace = jsonEncode(flow.page(_sourceId).toJson());
        await flow.tap(find.byTooltip('透写 纸面 1'));
        expect(find.byKey(const ValueKey('paper-trace')), findsOneWidget);
        expect(jsonEncode(flow.page(_sourceId).toJson()), beforeTrace);
        expect(flow.page(_sourceId).objects.single.id, secondFaceInk.id);
        await flow.shot('parallel-trace-sidebar');
        await flow.closeSidebar();
        await flow.shot('parallel-trace');
        await flow.sidebar();
        await flow.tapTransition(find.text('纸面 1'), 'parallel-switch-mid');
        expect(flow.page(_sourceId).activeFace, 0);
        expect(
          flow.page(_sourceId).objects.map((o) => o.id),
          contains(answer.id),
        );
        expect(
          flow.page(_sourceId).objects.map((o) => o.id),
          isNot(contains(secondFaceInk.id)),
        );
        final persisted = jsonEncode(flow.page(_sourceId).toJson());
        await flow.leave();
        await flow.reopenRepository(_sourceTitle);
        expect(jsonEncode(flow.page(_sourceId).toJson()), persisted);
        await flow.sidebar();
        await flow.tap(find.text('平行纸面'));
        await flow.tap(find.text('纸面 2'));
        expect(
          flow.page(_sourceId).objects.single.toJson(),
          secondFaceInk.toJson(),
        );
        await flow.closeSidebar();
        await flow.shot('parallel-reopened');
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('excerpt desk crop, direct drop and one undo ${view.name}', (
      tester,
    ) async {
      final flow = _WorkspaceFlow(tester, view);
      await flow.open();
      final source = _manuscript(flow.canvas(_sourceId).editor.notebook);
      await flow.sidebar();
      await flow.tap(find.text('摘录台'));
      await flow.tap(find.text(_targetTitle));
      expect(find.byType(NoteCanvas), findsNWidgets(2));
      expect(find.byTooltip('取消摘录'), findsOneWidget);
      final destination = flow.canvas(_targetId).editor;
      final initial = jsonEncode(destination.page.toJson());
      final undo = destination.undoCount;
      const crop = Rect.fromLTRB(45, 55, 350, 155);
      final select = await tester.startGesture(
        flow.screen(_sourceId, crop.topLeft),
        kind: PointerDeviceKind.mouse,
      );
      await select.moveTo(flow.screen(_sourceId, crop.bottomRight));
      await select.up();
      await _settle(tester);
      await flow.shot('excerpt-selected');
      const landing = Offset(200, 220);
      final drag = await tester.startGesture(
        flow.screen(_sourceId, crop.center),
        kind: PointerDeviceKind.mouse,
      );
      await drag.moveTo(flow.screen(_targetId, landing));
      await tester.pump();
      await flow.shot('excerpt-drag');
      await drag.up();
      await _settle(tester);
      expect(find.byTooltip('取消摘录'), findsNothing);
      expect(destination.undoCount, undo + 1);
      final placed = destination.page.objects;
      final label = placed.singleWhere((o) => o.link != null);
      expect(label.text, '$_sourceTitle · 第 1 页');
      expect(label.link!.noteId, _sourceId);
      expect(label.link!.pageId, 'questions');
      final region = label.link!.region!;
      expect(region.left, closeTo(crop.left, .01));
      expect(region.top, closeTo(crop.top, .01));
      expect(region.right, closeTo(crop.right, .01));
      expect(region.bottom, closeTo(crop.bottom, .01));
      final image = placed.firstWhere((o) => o.type == ObjectType.image);
      expect(image.position.dx + image.width / 2, closeTo(landing.dx, .01));
      expect(image.position.dy + image.height / 2, closeTo(landing.dy, .01));
      final copiedInk = placed.singleWhere((o) => o.type == ObjectType.ink);
      expect(copiedInk.id, isNot('source-working'));
      expect(
        copiedInk.points.map((p) => p.toJson()),
        _sourceNote().pages.single.objects[1].points.map((p) => p.toJson()),
      );
      expect(placed.map((o) => o.groupId).toSet(), hasLength(1));
      expect(placed.first.groupId, isNotNull);
      expect(_manuscript(flow.canvas(_sourceId).editor.notebook), source);
      await flow.shot('excerpt-placed');

      // Select the receiving pane through the shared toolbar before undoing:
      // the source keeps its own independent undo stack.
      await flow.sidebar();
      await flow.tap(find.byKey(const ValueKey('select-pane-$_targetId')));
      await flow.closeSidebar();
      await flow.tap(find.byTooltip('撤销').hitTestable());
      expect(jsonEncode(destination.page.toJson()), initial);
      expect(_manuscript(flow.canvas(_sourceId).editor.notebook), source);
      await flow.tap(find.byTooltip('重做').hitTestable());
      expect(
        destination.page.objects.map((o) => o.id),
        placed.map((o) => o.id),
      );
      final saved = jsonEncode(destination.page.toJson());
      await flow.leave();
      await flow.reopenRepository(_targetTitle);
      expect(jsonEncode(flow.page(_targetId).toJson()), saved);
      final original = (await tester.runAsync(
        () => flow.repo.loadNotebook(_sourceId),
      ))!;
      expect(_manuscript(original), source);
      await flow.shot('excerpt-reopened');
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'study tools replay branch and editable geometry ${view.name}',
      (tester) async {
        final flow = _WorkspaceFlow(tester, view);
        await flow.open();
        await flow.stroke(_sourceId, const Offset(100, 195));
        await flow.stroke(_sourceId, const Offset(110, 245));
        final answer = flow.page(_sourceId);
        final originalObjects = answer.objects.map((o) => o.toJson()).toList();
        await flow.sidebar();
        await flow.tapTransition(find.text('笔迹时光机'), 'study-replay-open-mid');
        final timeline = find.byKey(const ValueKey('ink-replay-time'));
        expect(timeline, findsOneWidget);
        final end = tester.widget<Slider>(timeline).value;
        await flow.shot('study-replay-open');
        await flow.tap(find.byTooltip('前一步'));
        expect(tester.widget<Slider>(timeline).value, end - 1);
        expect(
          flow.page(_sourceId).objects.map((o) => o.toJson()),
          originalObjects,
        );
        await flow.shot('study-replay-back');
        await flow.tapTransition(
          find.text('从这里新建纸面'),
          'study-replay-branch-mid',
        );
        final branch = flow.page(_sourceId);
        expect(branch.faces, hasLength(2));
        expect(branch.activeFace, 1);
        expect(
          branch.faces.first.objects.map((o) => o.toJson()),
          originalObjects,
        );
        expect(
          branch.objects
              .map((o) => o.id)
              .toSet()
              .intersection(answer.objects.map((o) => o.id).toSet()),
          isEmpty,
        );
        expect(
          branch.objects.where((o) => o.type == ObjectType.ink).length,
          answer.objects.where((o) => o.type == ObjectType.ink).length - 1,
        );
        await flow.shot('study-replay-branch');

        await flow.closeSidebar();
        final toolbar = find.byType(FloatingToolbar);
        expect(toolbar, findsOneWidget);
        // Cover entry from a collapsed row on wide screens. Keep the narrow
        // row's existing scroll position to exercise revealing an offscreen
        // command without accidentally toggling the entire row closed.
        if (view.size.width > 600 &&
            tester
                .widget<FloatingToolbar>(toolbar)
                .secondaryChildren
                .isNotEmpty) {
          await flow.tap(find.byTooltip('更多工具').hitTestable());
        }
        if (tester.widget<FloatingToolbar>(toolbar).secondaryChildren.isEmpty) {
          await flow.tap(find.byTooltip('更多工具').hitTestable());
        }
        expect(
          tester.widget<FloatingToolbar>(toolbar).secondaryChildren,
          isNotEmpty,
        );
        final geometryEntry = find.descendant(
          of: find.byKey(const ValueKey('toolbar-secondary-actions')),
          matching: find.byTooltip('插入几何图形'),
        );
        expect(geometryEntry, findsOneWidget);
        await Scrollable.ensureVisible(
          tester.element(geometryEntry),
          alignment: .5,
        );
        await _settle(tester);
        expect(geometryEntry.hitTestable(), findsOneWidget);
        await tester.tap(geometryEntry.hitTestable());
        await _settle(tester);
        await flow.tapTransition(find.text('动态几何'), 'study-geometry-open-mid');
        final plot = find.byKey(const ValueKey('geometry-plot'));
        expect(plot, findsOneWidget);
        final handle = find.byKey(const ValueKey('geometry-handle-0'));
        final beforeHandle = tester.getCenter(handle);
        await tester.drag(handle, const Offset(16, -12));
        await _settle(tester);
        expect(
          (tester.getCenter(handle) - beforeHandle).distance,
          greaterThan(5),
        );
        await flow.shot('study-geometry-dragged');
        final editor = flow.canvas(_sourceId).editor;
        final beforeInsert = jsonEncode(editor.page.toJson());
        final undo = editor.undoCount;
        final ids = editor.page.objects.map((o) => o.id).toSet();
        await flow.tapTransition(find.text('插入图形'), 'study-geometry-close-mid');
        expect(plot, findsNothing);
        final vector = editor.page.objects
            .where((o) => !ids.contains(o.id))
            .toList();
        expect(vector.length, greaterThan(2));
        final drawing = unionBounds(vector)!;
        await flow.shot('study-geometry-inserted');
        expect(
          editor.page.objects
              .where((o) => ids.contains(o.id))
              .where((o) => drawing.overlaps(objectBounds(o)))
              .map((o) => '${o.id} ${objectBounds(o)}'),
          isEmpty,
          reason: 'The new $drawing should fit beside the question.',
        );
        expect(vector.map((o) => o.groupId).toSet(), hasLength(1));
        expect(vector.first.groupId, isNotNull);
        expect(vector.every((o) => !o.locked && o.assetId == null), isTrue);
        expect(
          vector.every(
            (o) => o.type == ObjectType.ink || o.type == ObjectType.text,
          ),
          isTrue,
        );
        expect(
          vector
              .where((o) => o.type == ObjectType.ink)
              .every((o) => o.points.length >= 2),
          isTrue,
        );
        expect(
          editor.selectionView.objects.map((o) => o.id).toSet(),
          vector.map((o) => o.id).toSet(),
        );
        expect(editor.undoCount, undo + 1);
        expect(
          editor.page.faces.first.objects.map((o) => o.toJson()),
          originalObjects,
        );
        await flow.tap(find.byTooltip('撤销').hitTestable());
        expect(jsonEncode(editor.page.toJson()), beforeInsert);
        expect(
          editor.page.faces.first.objects.map((o) => o.toJson()),
          originalObjects,
        );
        await flow.shot('study-geometry-undone');
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'study tools answer curtain leaves other pane editable ${view.name}',
      (tester) async {
        final flow = _WorkspaceFlow(tester, view);
        await flow.open();
        await flow.sidebar();
        await flow.tap(find.text('分屏打开'));
        await flow.tap(find.text(_targetTitle));
        expect(find.byType(NoteCanvas), findsNWidgets(2));
        await flow.closeSidebar();
        await flow.stroke(_targetId, const Offset(120, 200));
        expect(flow.page(_targetId).objects.single.type, ObjectType.ink);
        await flow.shot('study-curtain-answer-before-cover');
        final sourceBefore = jsonEncode(flow.page(_sourceId).toJson());
        final coveredBefore = jsonEncode(flow.page(_targetId).toJson());
        Finder presenceFor(String id) => find.descendant(
          of: find.byWidgetPredicate(
            (w) => w is EditorScreen && w.notebook.id == id,
          ),
          matching: find.byKey(const ValueKey('answer-curtain-presence')),
        );
        double fadeFor(String id) {
          final presence = presenceFor(id);
          expect(presence, findsOneWidget);
          expect(tester.widget(presence), isA<NotePresence>());
          // The first FadeTransition is NotePresence's own fade, not the
          // workspace swap, tool chrome or the curtain's peek opacity.
          return tester
              .widget<FadeTransition>(
                find
                    .descendant(
                      of: presence,
                      matching: find.byType(FadeTransition),
                    )
                    .first,
              )
              .opacity
              .value;
        }

        Future<void> beginCurtain() async {
          await flow.sidebar();
          final command = find.text('答案幕布');
          await tester.ensureVisible(command);
          await _settle(tester);
          expect(command.hitTestable(), findsOneWidget);
          await tester.tap(command.hitTestable());
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 70));
        }

        await beginCurtain();
        expect(fadeFor(_targetId), allOf(greaterThan(0), lessThan(1)));
        await flow.shot('study-curtain-open-mid');
        await _settle(tester);
        await flow.closeSidebar();
        final curtain = find.byType(AnswerCurtain);
        final handle = find.byKey(const ValueKey('answer-curtain-handle'));
        final cover = find.byKey(const ValueKey('answer-curtain-cover'));
        final opacity = find.byKey(const ValueKey('answer-curtain-opacity'));
        expect(curtain, findsOneWidget);
        expect(
          tester
              .getRect(curtain)
              .overlaps(tester.getRect(flow.pane(_sourceId))),
          isFalse,
        );
        expect(
          tester
              .getRect(curtain)
              .overlaps(tester.getRect(flow.pane(_targetId))),
          isTrue,
        );
        final close = find.descendant(
          of: curtain,
          matching: find.byTooltip('关闭答案幕布'),
        );
        expect(tester.getRect(close).top, greaterThanOrEqualTo(24));
        expect(tester.getRect(close).right, lessThanOrEqualTo(view.size.width));
        await flow.shot('study-curtain-open');
        final oldTop = tester.getRect(cover).top;
        await tester.drag(handle, const Offset(0, 90));
        await _settle(tester);
        expect(tester.getRect(cover).top, greaterThan(oldTop + 40));
        await flow.shot('study-curtain-dragged');
        final hold = await tester.startGesture(tester.getCenter(cover));
        await tester.pump(const Duration(milliseconds: 650));
        expect(tester.widget<Opacity>(opacity).opacity, 0);
        await flow.shot('study-curtain-peek');
        await hold.up();
        await tester.pump();
        expect(
          tester.widget<Opacity>(opacity).opacity,
          1,
          reason: 'Releasing the hold immediately restores the cover.',
        );
        expect(jsonEncode(flow.page(_targetId).toJson()), coveredBefore);
        expect(jsonEncode(flow.page(_sourceId).toJson()), sourceBefore);
        await flow.shot('study-curtain-restored');

        // Keep the cover open and write through the other real canvas. The
        // hit-test assertion in stroke detects any cross-pane interception.
        final oldInk = flow.page(_sourceId).objects.map((o) => o.id).toSet();
        await flow.stroke(_sourceId, const Offset(120, 200));
        final added = flow
            .page(_sourceId)
            .objects
            .where((o) => !oldInk.contains(o.id))
            .single;
        expect(added.type, ObjectType.ink);
        expect(added.points.length, greaterThanOrEqualTo(2));
        expect(
          jsonEncode(
            flow
                .page(_sourceId)
                .copyWith(
                  objects: flow
                      .page(_sourceId)
                      .objects
                      .where((o) => oldInk.contains(o.id))
                      .toList(),
                )
                .toJson(),
          ),
          sourceBefore,
        );
        expect(curtain, findsOneWidget);
        expect(jsonEncode(flow.page(_targetId).toJson()), coveredBefore);
        await flow.shot('study-curtain-other-pane-ink');
        await tester.tap(close.hitTestable());
        await tester.pump();
        expect(
          close.hitTestable(),
          findsNothing,
          reason: 'An exiting curtain stops accepting input immediately.',
        );
        final targetBox = tester.renderObject<RenderBox>(flow.pane(_targetId));
        final releasedPoint = flow.screen(_targetId, const Offset(200, 200));
        expect(
          tester
              .hitTestOnBinding(releasedPoint)
              .path
              .any((hit) => hit.target == targetBox),
          isTrue,
        );
        await tester.pump(const Duration(milliseconds: 70));
        expect(fadeFor(_targetId), allOf(greaterThan(0), lessThan(1)));
        await flow.shot('study-curtain-close-mid');
        await _settle(tester);
        expect(curtain, findsNothing);
        expect(jsonEncode(flow.page(_targetId).toJson()), coveredBefore);
        expect(
          flow.page(_sourceId).objects.map((o) => o.id),
          contains(added.id),
        );
        await flow.shot('study-curtain-closed');

        // The pen above activated the other pane. Re-enter through its real
        // menu, then dismiss with Escape before the entrance has completed.
        final sourceAfterWriting = jsonEncode(flow.page(_sourceId).toJson());
        await beginCurtain();
        final entering = fadeFor(_sourceId);
        expect(entering, allOf(greaterThan(0), lessThan(1)));
        await flow.shot('study-curtain-quick-before-escape');
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pump();
        expect(find.byTooltip('关闭答案幕布').hitTestable(), findsNothing);
        await tester.pump(const Duration(milliseconds: 16));
        expect(fadeFor(_sourceId), allOf(greaterThan(0), lessThan(entering)));
        await flow.shot('study-curtain-quick-reverse');
        await _settle(tester);
        expect(find.byType(AnswerCurtain), findsNothing);
        expect(find.byType(EditorWorkspace), findsOneWidget);
        expect(find.byType(NoteCanvas), findsNWidgets(2));
        final sourceBox = tester.renderObject<RenderBox>(flow.pane(_sourceId));
        expect(
          tester
              .hitTestOnBinding(flow.screen(_sourceId, const Offset(200, 200)))
              .path
              .any((hit) => hit.target == sourceBox),
          isTrue,
        );
        expect(jsonEncode(flow.page(_sourceId).toJson()), sourceAfterWriting);
        expect(jsonEncode(flow.page(_targetId).toJson()), coveredBefore);
        await flow.shot('study-curtain-quick-dismissed');
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Markdown curtain is split-local and preserves reading ${view.name}',
      (tester) async {
        final flow = _WorkspaceFlow(tester, view);
        await flow.open();
        await tester.runAsync(() async {
          final media = MediaService(flow.repo);
          try {
            final imported = await media.importDroppedPaper(
              utf8.encode(
                '# 连续性参考答案\n\n先验证定义域，再计算左右极限。\n\n'
                '## 推导\n\n若左右极限均等于函数值，则函数在该点连续。\n\n'
                r'$$\lim_{x\to 0} x^2 = 0$$',
              ),
              '连续性参考答案.md',
            );
            final target = await flow.repo.loadNotebook(_targetId);
            await flow.repo.saveNotebook(
              target.copyWith(
                pages: imported.pages,
                chapters: imported.chapters,
              ),
            );
          } finally {
            media.dispose();
          }
        });
        await flow.leave();
        final title = find.text(_targetTitle);
        await tester.ensureVisible(title);
        await _settle(tester);
        expect(title.hitTestable(), findsOneWidget);
        await tester.tap(title);
        // Wait for the single open request: it can render the imported
        // Markdown for up to two seconds before showing the editor.
        final workspace = find.byType(EditorWorkspace);
        for (var frame = 0; frame < 6; frame++) {
          await _settle(tester);
          if (workspace.evaluate().isNotEmpty) break;
          if (frame == 0) await flow.shot('markdown-curtain-opening');
        }
        if (workspace.evaluate().isEmpty) {
          await flow.shot('markdown-curtain-opening-failed');
        }
        expect(find.byType(EditorWorkspace), findsOneWidget);
        expect(find.byType(NoteCanvas), findsOneWidget);
        expect(flow.page(_targetId).background.kind, BackgroundKind.markdown);
        final manuscript = _manuscript(flow.canvas(_targetId).editor.notebook);
        final source = (await tester.runAsync(
          () => flow.repo.loadNotebook(_sourceId),
        ))!;
        final sourceManuscript = _manuscript(source);

        await flow.sidebar();
        expect(find.text('答案幕布'), findsNothing);
        expect(find.byTooltip('答案幕布'), findsNothing);
        expect(
          find.byKey(const ValueKey('markdown-reading-size')),
          findsNothing,
        );
        expect(find.byType(MarkdownReadingView), findsNothing);
        await flow.shot('markdown-curtain-single-window-menu');

        // Reopen the writing note first, then open the imported answer as
        // the second pane so its initial workspace supplies the reading entry.
        await flow.leave();
        await flow.tap(find.text(_sourceTitle));
        await flow.sidebar();
        await flow.tap(find.text('分屏打开'));
        await flow.tap(find.text(_targetTitle));
        expect(find.byType(NoteCanvas), findsNWidgets(2));
        await flow.sidebar();
        // The reader keeps the live canvas offstage until reading ends.
        final answer = flow.canvas(_targetId).editor;
        final sizeChoice = find.byKey(const ValueKey('markdown-reading-size'));
        expect(find.text('阅读字号'), findsOneWidget);
        await flow.tap(sizeChoice);
        await flow.tap(find.text('12 pt'));
        final reading = find.byKey(const ValueKey('markdown-reading-view'));
        expect(reading, findsOneWidget);
        expect(tester.widget<MarkdownReadingView>(reading).font, 12);
        expect(
          find.descendant(
            of: reading,
            matching: find.byType(CircularProgressIndicator),
          ),
          findsNothing,
        );
        expect(_manuscript(answer.notebook), manuscript);
        final readerCurtain = find.descendant(
          of: reading,
          matching: find.byTooltip('答案幕布'),
        );
        await flow.tap(readerCurtain);
        final curtain = find.byType(AnswerCurtain);
        expect(curtain, findsOneWidget);
        final coverOpacity = find.byKey(
          const ValueKey('answer-curtain-opacity'),
        );
        expect(tester.widget<Opacity>(coverOpacity).opacity, 1);
        expect(
          tester.getRect(curtain).overlaps(tester.getRect(reading)),
          isTrue,
        );
        expect(
          tester
              .getRect(curtain)
              .overlaps(tester.getRect(flow.pane(_sourceId))),
          isFalse,
        );
        expect(_manuscript(answer.notebook), manuscript);
        await flow.shot('markdown-curtain-reading-covered');

        await flow.tap(
          find.descendant(of: curtain, matching: find.byTooltip('关闭答案幕布')),
        );
        expect(curtain, findsNothing);
        expect(reading, findsOneWidget);
        expect(tester.widget<MarkdownReadingView>(reading).font, 12);
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('reading-font')),
            matching: find.text('12 pt'),
          ),
          findsOneWidget,
        );
        expect(_manuscript(answer.notebook), manuscript);
        await flow.shot('markdown-curtain-reading-restored');
        await flow.tap(
          find.descendant(of: reading, matching: find.byTooltip('退出阅读')),
        );
        expect(reading, findsNothing);
        expect(find.byType(NoteCanvas), findsNWidgets(2));
        expect(_manuscript(flow.canvas(_targetId).editor.notebook), manuscript);
        expect(
          _manuscript(flow.canvas(_sourceId).editor.notebook),
          sourceManuscript,
        );
        final persisted = (await tester.runAsync(
          () => flow.repo.loadNotebook(_targetId),
        ))!;
        expect(_manuscript(persisted), manuscript);
        await flow.shot('markdown-curtain-reading-exited');
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'quick excerpt reveals first question without toolbar overlap ${view.name}',
      (tester) async {
        final flow = _WorkspaceFlow(tester, view);
        await flow.open();
        await flow.leave();
        await tester.runAsync(() async {
          await flow.repo.saveSettings({
            'toolbarDock': view.size.width > 600 ? 'top' : 'bottom',
          });
          final original = await flow.repo.loadNotebook(_sourceId);
          final first = original.pages.first;
          await flow.repo.saveNotebook(
            original.copyWith(
              pages: [
                first.copyWith(
                  objects: [
                    ...first.objects.where((o) => o.id != 'question-two'),
                    NoteObject(
                      id: 'long-first-answer',
                      type: ObjectType.text,
                      position: const Offset(60, 160),
                      width: 280,
                      height: 230,
                      fontSize: 17,
                      text: List.filled(9, '先比较相邻两项，再利用有界性证明收敛。').join('\n'),
                    ),
                    first.objects.last.copyWith(
                      position: const Offset(60, 480),
                    ),
                  ],
                ),
              ],
            ),
          );
        });
        await flow.tap(find.text(_sourceTitle));
        final sourceBefore = _manuscript(
          flow.canvas(_sourceId).editor.notebook,
        );
        await flow.sidebar();
        await flow.tap(find.text('摘录台'));
        await flow.tap(find.text(_targetTitle));
        expect(find.byType(NoteCanvas), findsNWidgets(2));
        final targetState = tester.state<NoteCanvasState>(flow.pane(_targetId));
        final initialScale = targetState.viewport.scale;
        const crop = Rect.fromLTRB(45, 55, 350, 430);
        final select = await tester.startGesture(
          flow.screen(_sourceId, crop.topLeft),
          kind: PointerDeviceKind.mouse,
        );
        await select.moveTo(flow.screen(_sourceId, crop.bottomRight));
        await select.up();
        await _settle(tester);
        await flow.shot('quick-excerpt-selected-long-question');
        await flow.tap(find.byTooltip('放到另一侧'));
        await flow.shot('quick-excerpt-visible-with-source');
        expect(find.byTooltip('取消摘录'), findsNothing);
        final editor = flow.canvas(_targetId).editor;
        final link = editor.selectionView.objects
            .singleWhere((o) => o.link != null)
            .link!;
        expect(link.noteId, _sourceId);
        expect(link.pageId, 'questions');
        expect(link.region!.left, closeTo(crop.left, .01));
        expect(link.region!.top, closeTo(crop.top, .01));
        expect(link.region!.bottom, closeTo(crop.bottom, .01));
        expect(editor.selectionView.objects.length, editor.page.objects.length);
        final bounds = editor.selectionBounds!;
        expect(
          bounds.top,
          closeTo(12, .1),
          reason: 'Revealing the excerpt must not move its paper coordinates.',
        );
        final placedBeforeView = jsonEncode(editor.page.toJson());
        final corners = [
          bounds.topLeft,
          bounds.topRight,
          bounds.bottomRight,
          bounds.bottomLeft,
        ].map((p) => flow.screen(_targetId, p)).toList();
        final targetRect = tester.getRect(flow.pane(_targetId));
        for (final corner in corners) {
          expect(
            targetRect.inflate(.5).contains(corner),
            isTrue,
            reason: 'The complete excerpt, including its source, must remain visible.',
          );
        }
        final screenBounds = boundsOfPoints(corners);
        final mainSurface = find.byType(FloatingToolbarSurface);
        final selectionSurface = find.byKey(
          const ValueKey('selection-toolbar-surface'),
        );
        expect(mainSurface, findsOneWidget);
        expect(selectionSurface, findsOneWidget);
        expect(screenBounds.overlaps(tester.getRect(mainSurface)), isFalse);
        expect(
          screenBounds.overlaps(tester.getRect(selectionSurface)),
          isFalse,
        );
        if (view.size.width < 600) {
          final naturalHeight = bounds.height * initialScale;
          final obstacles =
              [
                  tester.getRect(mainSurface),
                  tester.getRect(selectionSurface),
                ].where((rect) => rect.overlaps(targetRect)).toList()
                ..sort((a, b) => a.top.compareTo(b.top));
          var edge = targetRect.top;
          var largestFreeHeight = 0.0;
          for (final obstacle in obstacles) {
            final top = obstacle.top
                .clamp(targetRect.top, targetRect.bottom)
                .toDouble();
            if (top - edge > largestFreeHeight) largestFreeHeight = top - edge;
            if (obstacle.bottom > edge) {
              edge = obstacle.bottom
                  .clamp(targetRect.top, targetRect.bottom)
                  .toDouble();
            }
          }
          if (targetRect.bottom - edge > largestFreeHeight) {
            largestFreeHeight = targetRect.bottom - edge;
          }
          expect(
            naturalHeight,
            greaterThan(largestFreeHeight),
            reason: 'The narrow case must actually need room beyond the bottom controls.',
          );
          expect(
            targetState.viewport.scale,
            lessThan(initialScale),
            reason: 'An oversized excerpt must be fitted by the viewport, not document movement.',
          );
        }
        expect(
          _manuscript(flow.canvas(_sourceId).editor.notebook),
          sourceBefore,
        );
        final sourceAction = find.descendant(
          of: selectionSurface,
          matching: find.byTooltip('查看出处'),
        );
        await flow.tap(sourceAction);
        expect(flow.canvas(_sourceId).editor.page.id, link.pageId);
        expect(
          tester
              .getRect(flow.pane(_sourceId))
              .contains(flow.screen(_sourceId, crop.center)),
          isTrue,
        );
        expect(jsonEncode(editor.page.toJson()), placedBeforeView);
        expect(editor.selectionBounds!.top, closeTo(12, .1));
        expect(
          _manuscript(flow.canvas(_sourceId).editor.notebook),
          sourceBefore,
        );
        await flow.shot('quick-excerpt-source-opened');
        expect(tester.takeException(), isNull);
      },
    );
  }
}
