import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/core/continuous_layout.dart';
import 'package:lightweight_notes/core/geometry.dart';
import 'package:lightweight_notes/core/gesture_audit.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/interaction.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/scribble.dart';
import 'package:lightweight_notes/core/scribble_repeat.dart';
import 'package:lightweight_notes/core/viewport.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';
import 'package:lightweight_notes/ui/retained_paper_paint.dart';
import 'package:lightweight_notes/ui/scribble_fade.dart';

import 'support/font_fixtures.dart';
import 'support/retained_punctuation.dart';
import 'support/clipped_loop.dart';
import 'support/pass_envelope.dart';
import 'support/inherited_graze.dart';
import 'support/row_band_shared.dart';
import 'support/bounded_return.dart';

class _RecordingRecognizer extends ScribbleEraseRecognizer {
  _RecordingRecognizer({this.erase = false}) : super.disabled();
  final bool erase;
  final paths = <List<Offset>>[];

  @override
  ScribbleResult classify(
    List<Offset> points, {
    bool hasInkTargets = true,
    double durationMs = 0,
    ScribbleSensitivity sensitivity = defaultScribbleSensitivity,
    bool Function(Offset axis)? hasOpposingInkContact,
    Iterable<ScribbleRepeatPage> Function()? repeatedBodyContext,
  }) {
    paths.add(points);
    return ScribbleResult(
      isErase: erase,
      confidence: erase ? 1 : 0,
      reason: 'record',
    );
  }
}

class _CanvasHarness {
  _CanvasHarness(
    this.editor,
    this.media,
    this.repository, {
    InputTool fingerTool = InputTool.lasso,
  }) {
    coordinator = InteractionCoordinator(
      viewport: viewport,
      fingerTool: fingerTool,
      onAction: (action) => key.currentState?.handleAction(action),
      isSelectedHit: (point) => key.currentState?.selectedHit(point) ?? false,
    );
  }
  final EditorController editor;
  final LibraryRepository repository;
  final MediaService media;
  final ViewportController viewport = ViewportController();
  late final InteractionCoordinator coordinator;
  final key = GlobalKey<NoteCanvasState>();
  final captureKey = GlobalKey();
  static Future<_CanvasHarness> create({
    Notebook? notebook,
    InputTool fingerTool = InputTool.lasso,
    int automaticBlankPages = 0,
  }) async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    return _CanvasHarness(
      EditorController(
        notebook ?? Notebook.blank(width: 400, height: 400),
        automaticBlankPages: automaticBlankPages,
      ),
      MediaService(repo),
      repo,
      fingerTool: fingerTool,
    );
  }

  Future<void> pump(
    WidgetTester tester, {
    BrushPreset brush = const BrushPreset(),
    Map<String, dynamic> settings = const {},
    Offset? focusDocument,
    ScribbleEraseRecognizer? recognizer,
    bool resetViewport = true,

    Size size = const Size(600, 500),
    Offset origin = Offset.zero,
    EdgeInsets safePadding = EdgeInsets.zero,
    double textScale = 1,
    Brightness brightness = Brightness.light,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(brightness: brightness),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            padding: safePadding,
            textScaler: TextScaler.linear(textScale),
          ),
          child: SafeArea(child: child!),
        ),
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: Padding(
              padding: EdgeInsets.only(left: origin.dx, top: origin.dy),
              child: RepaintBoundary(
                key: captureKey,
                child: SizedBox(
                  width: size.width,
                  height: size.height,
                  child: NoteCanvas(
                    key: key,
                    editor: editor,
                    media: media,
                    viewport: viewport,
                    coordinator: coordinator,
                    brush: brush,
                    settings: settings,
                    recognizer: recognizer,
                    focusDocument: focusDocument,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    if (resetViewport && focusDocument == null) {
      viewport.setTransform(scale: 1, rotation: 0, translation: Offset.zero);
      await tester.pump();
    }
  }

  Future<void> close(WidgetTester tester) async {
    key.currentState?.cancel();
    await tester.pumpWidget(const SizedBox());
    coordinator.dispose();
    viewport.dispose();
    editor.dispose();
    media.dispose();
    await repository.close();
  }

  Future<List<int>> pixel(WidgetTester tester, Offset point) async {
    return (await tester.runAsync(() async {
      final boundary =
          captureKey.currentContext!.findRenderObject()!
              as RenderRepaintBoundary;
      final image = await boundary.toImage(pixelRatio: 1);
      final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      final bytes = data!.buffer.asUint8List();
      final start = (point.dy.round() * image.width + point.dx.round()) * 4;
      final color = bytes.sublist(start, start + 4);
      image.dispose();
      return color;
    }))!;
  }
}

// Take the reference from the same rendered layer as the later frame. A pump
// advances Flutter's clock but does not finish a native raster job.
Future<void> _waitForPaper(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 200));
  final caches = tester
      .widgetList<RetainedPaperPaint>(find.byType(RetainedPaperPaint))
      .map((paper) => paper.rasterCache!)
      .toSet();
  expect(caches, isNotEmpty);
  for (var i = 0; i < 100 && caches.any((r) => r.pendingCount > 0); i++) {
    await tester.pump(const Duration(milliseconds: 80));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
  }
  for (final rasters in caches) {
    expect(rasters.pendingCount, 0);
    expect(rasters.unfinishedVisibleCount, 0);
    expect(rasters.failures, 0);
  }
}

Future<List<int>> _captureCanvas(WidgetTester tester, _CanvasHarness h) async =>
    (await tester.runAsync(() async {
      final boundary =
          h.captureKey.currentContext!.findRenderObject()!
              as RenderRepaintBoundary;
      final image = await boundary.toImage(pixelRatio: 1);
      final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      final pixels = List<int>.of(data!.buffer.asUint8List());
      image.dispose();
      return pixels;
    }))!;

void _expectSameInk(List<int> a, List<int> b) {
  expect(a.length, b.length);
  var differences = 0;
  for (var i = 0; i < a.length; i++) {
    if ((a[i] - b[i]).abs() > 2) differences++;
  }
  expect(differences, 0);
}

Future<void> _saveSelectionRender(
  WidgetTester tester,
  _CanvasHarness h,
  String name, {
  String directory =
      'artifacts/reports/verification/library-reference/deselect',
}) async {
  await tester.pump();
  await tester.runAsync(() async {
    final boundary =
        h.captureKey.currentContext!.findRenderObject()
            as RenderRepaintBoundary;
    final image = await boundary.toImage();
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    final decoded = img.Image.fromBytes(
      width: image.width,
      height: image.height,
      bytes: Uint8List.fromList(data!.buffer.asUint8List()).buffer,
      numChannels: 4,
      order: img.ChannelOrder.rgba,
    );
    final dir = Directory(directory);
    await dir.create(recursive: true);
    await File('${dir.path}/$name.jpg')
        .writeAsBytes(img.encodeJpg(decoded, quality: 85));
    image.dispose();
  });
}

Future<(TestGesture, TestGesture)> _startNavigationPair(
  WidgetTester tester, {
  Offset center = const Offset(200, 200),
  int pointer = 1,
}) async => (
  await tester.startGesture(center - const Offset(60, 0), pointer: pointer),
  await tester.startGesture(center + const Offset(60, 0), pointer: pointer + 1),
);

Future<void> _moveNavigationPair(
  (TestGesture, TestGesture) pair, {
  Offset center = const Offset(200, 200),
  double degrees = 0,
  double radius = 60,
  int milliseconds = 40,
}) async {
  final angle = degrees * math.pi / 180;
  final delta = Offset(math.cos(angle), math.sin(angle)) * radius;
  final time = Duration(milliseconds: milliseconds);
  await pair.$1.moveTo(center - delta, timeStamp: time);
  await pair.$2.moveTo(center + delta, timeStamp: time);
}

Future<void> _releaseNavigationPair(
  (TestGesture, TestGesture) pair, {
  int milliseconds = 100,
}) async {
  await pair.$1.up(timeStamp: Duration(milliseconds: milliseconds));
  await pair.$2.up(timeStamp: Duration(milliseconds: milliseconds + 1));
}

NoteObject _rectangle({bool locked = false}) => NoteObject(
  id: 'rectangle',
  type: ObjectType.shape,
  position: const Offset(100, 100),
  width: 100,
  height: 100,
  shape: ShapeKind.rectangle,
  fillColor: 0xffc9dcd4,
  locked: locked,
);
Notebook _withObject(NoteObject object) => Notebook(
  id: 'test-note',
  title: '画布测试',
  pages: [
    NotePage(id: 'page', width: 400, height: 400, objects: [object]),
  ],
);

Future<void> _draw(
  WidgetTester tester,
  List<Offset> points, {
  int pointer = 10,
  PointerDeviceKind kind = PointerDeviceKind.stylus,
  int holdMs = 0,
}) async {
  final gesture = await tester.startGesture(
    points.first,
    pointer: pointer,
    kind: kind,
  );
  var time = 0;
  for (final point in points.skip(1)) {
    time += 40;
    await gesture.moveTo(point, timeStamp: Duration(milliseconds: time));
  }
  await gesture.up(timeStamp: Duration(milliseconds: time + holdMs + 10));
  await tester.pump();
}

void main() {
  for (final device in [
    PointerDeviceKind.touch,
    PointerDeviceKind.stylus,
    PointerDeviceKind.mouse,
  ]) {
    for (final enabled in [true, false]) {
      testWidgets('smart erase admits $device writing with enabled=$enabled', (
        tester,
      ) async {
        final original = createInkStroke(const [
          InkPoint(110, 160),
          InkPoint(110, 180),
        ], const BrushPreset(width: 2));
        final h = await _CanvasHarness.create(
          notebook: _withObject(original),
          fingerTool: InputTool.pen,
        );
        final model = _RecordingRecognizer(erase: true);
        await h.pump(
          tester,
          recognizer: model,
          settings: {'smartErase': enabled, 'shapeAssist': false},
        );
        await _draw(
          tester,
          List.generate(18, (i) => Offset(i.isEven ? 60 : 160, 80 + i * 10.0)),
          kind: device,
        );
        final erases = enabled && device != PointerDeviceKind.mouse;
        expect(h.editor.page.objects, hasLength(erases ? 0 : 2));
        expect(model.paths, hasLength(erases ? 1 : 0));
        expect(h.editor.undoCount, 1);
        h.editor.undo();
        expect(h.editor.page.objects, [original]);
        await h.close(tester);
      });
    }
  }

  testWidgets('touch smart erase preserves locked and non-contact ink', (
    tester,
  ) async {
    final original = createInkStroke(const [
      InkPoint(110, 160),
      InkPoint(110, 180),
    ], const BrushPreset(width: 2)).copyWith(locked: true);
    final h = await _CanvasHarness.create(
      notebook: _withObject(original),
      fingerTool: InputTool.pen,
    );
    final model = _RecordingRecognizer(erase: true);
    await h.pump(
      tester,
      recognizer: model,
      settings: {'smartErase': true, 'shapeAssist': false},
    );
    await _draw(tester, const [
      Offset(70, 100),
      Offset(190, 100),
      Offset(190, 200),
      Offset(70, 200),
      Offset(70, 100),
    ], kind: PointerDeviceKind.touch);
    expect(h.editor.page.objects.first, original);
    expect(h.editor.page.objects, hasLength(2));
    h.editor.undo();
    await _draw(
      tester,
      List.generate(18, (i) => Offset(i.isEven ? 60 : 160, 80 + i * 10.0)),
      kind: PointerDeviceKind.touch,
    );
    expect(h.editor.page.objects.first, original);
    expect(h.editor.page.objects, hasLength(2));
    await h.close(tester);
  });

  testWidgets(
    'compatibility wheel cannot take over collapsed touch navigation',
    (tester) async {
      final h = await _CanvasHarness.create();
      await h.pump(tester);
      final a = await tester.startGesture(const Offset(160, 200), pointer: 31);
      final b = await tester.startGesture(const Offset(240, 200), pointer: 32);
      await a.moveTo(const Offset(196, 200));
      await b.moveTo(const Offset(200, 200));
      await tester.pumpAndSettle();
      final scale = h.viewport.scale, rotation = h.viewport.rotation;
      final translation = h.viewport.translation;
      await tester.sendEventToBinding(
        const PointerScrollEvent(
          position: Offset(200, 200),
          scrollDelta: Offset(0, 120),
        ),
      );
      await tester.pump();
      expect(h.viewport.scale, scale);
      expect(h.viewport.rotation, rotation);
      expect(h.viewport.translation, translation);
      await a.moveTo(const Offset(198, 203));
      await b.moveTo(const Offset(202, 203));
      expect(h.viewport.translation.dx, closeTo(translation.dx + 2, .01));
      expect(h.viewport.translation.dy, closeTo(translation.dy + 3, .01));
      await a.up();
      final afterLift = h.viewport.scale;
      final afterLiftTranslation = h.viewport.translation;
      await tester.sendEventToBinding(
        const PointerScrollEvent(
          position: Offset(200, 200),
          scrollDelta: Offset(0, 120),
        ),
      );
      await tester.pump();
      expect(h.viewport.scale, afterLift);
      await b.up();
      await tester.sendEventToBinding(
        const PointerScrollEvent(
          position: Offset(200, 200),
          scrollDelta: Offset(0, 120),
        ),
      );
      await tester.pumpAndSettle();
      expect(h.viewport.translation, isNot(afterLiftTranslation));
      expect(h.editor.page.objects, isEmpty);
      expect(h.editor.undoCount, 0);
      await h.close(tester);
    },
  );

  testWidgets('compatibility wheel does not cancel an in-flight pen stroke', (
    tester,
  ) async {
    final h = await _CanvasHarness.create();
    await h.pump(tester);
    final pen = await tester.startGesture(
      const Offset(100, 100),
      kind: PointerDeviceKind.stylus,
    );
    await pen.moveTo(const Offset(150, 150));
    await tester.sendEventToBinding(
      const PointerScrollEvent(
        position: Offset(150, 150),
        scrollDelta: Offset(0, 120),
      ),
    );
    await pen.moveTo(const Offset(200, 200));
    await pen.up();
    await tester.pump();
    expect(h.viewport.scale, 1);
    expect(h.editor.page.objects, hasLength(1));
    final points = h.editor.page.objects.single.points;
    expect(points.last.x - points.first.x, closeTo(100, 1));
    expect(h.editor.undoCount, 1);
    await h.close(tester);
  });

  testWidgets('page deletion fades paper and moves survivors', (tester) async {
    final h = await _CanvasHarness.create(
      notebook: Notebook.blank().copyWith(
        pages: [
          for (final id in ['first', 'middle', 'last'])
            NotePage(
              id: id,
              width: 250,
              height: 100,
              objects: [
                NoteObject(
                  id: 'ink-$id',
                  type: ObjectType.ink,
                  points: const [InkPoint(20, 30), InkPoint(180, 70)],
                ),
              ],
            ),
        ],
      ),
    );
    await h.pump(tester);
    h.viewport.setTransform(
      scale: 1,
      rotation: .12,
      translation: const Offset(100, 150),
    );
    await tester.pumpAndSettle();
    Offset paper(String id) =>
        tester.getTopLeft(find.byKey(ValueKey('page-visibility-$id')));
    final before = paper('last');
    final target = paper('middle');
    final first = paper('first');

    await _saveSelectionRender(
      tester,
      h,
      'page-delete-before',
      directory: 'artifacts/reports/verification/note-snapshots-ui',
    );

    expect(h.editor.deletePages({'middle'}), isTrue);
    await tester.pump();
    expect(h.editor.notebook.pages.map((p) => p.id), ['first', 'last']);
    final ghost = find.byKey(const ValueKey('departing-page-opacity-middle'));

    expect(tester.widget<Opacity>(ghost).opacity, 1);
    expect(paper('last'), before);
    await tester.pump(const Duration(milliseconds: 90));
    expect(tester.widget<Opacity>(ghost).opacity, inExclusiveRange(0, 1));
    expect(paper('last').dy, inExclusiveRange(target.dy, before.dy));
    await _saveSelectionRender(
      tester,
      h,
      'page-delete-middle',
      directory: 'artifacts/reports/verification/note-snapshots-ui',
    );
    await tester.pumpAndSettle();
    expect(ghost, findsNothing);
    expect((paper('last') - target).distance, lessThan(.01));

    await _saveSelectionRender(
      tester,
      h,
      'page-delete-after',
      directory: 'artifacts/reports/verification/note-snapshots-ui',
    );

    expect(paper('first'), first);
    expect(h.viewport.scale, 1);
    expect(h.viewport.rotation, .12);
    h.editor.undo();
    await tester.pumpAndSettle();
    expect(h.editor.notebook.pages.length, 3);
    expect((paper('last') - before).distance, lessThan(.01));
    await h.close(tester);
  });

  for (final focus in [0, 1, 2]) {
    testWidgets('page deletion of focused page $focus preserves the view', (
      tester,
    ) async {
      final h = await _CanvasHarness.create(
        notebook: Notebook.blank().copyWith(
          pages: [
            for (final id in ['first', 'middle', 'last'])
              NotePage(id: id, width: 250, height: 100),
          ],
        ),
      );
      await h.pump(tester);
      h.editor.setPage(focus);
      await tester.pumpAndSettle();
      h.viewport.setTransform(
        scale: .9,
        rotation: .08,
        translation: Offset(100, 200 - focus * 124 * .9),
      );
      await tester.pumpAndSettle();
      final id = h.editor.page.id;
      final before = tester.getTopLeft(
        find.byKey(ValueKey('page-visibility-$id')),
      );
      final translation = h.viewport.translation;
      h.editor.deletePages({id});
      await tester.pump();
      final ghost = find.byKey(ValueKey('departing-page-opacity-$id'));
      expect(ghost, findsOneWidget);
      expect(tester.getTopLeft(ghost), before);
      expect(h.viewport.translation, translation);
      await tester.pump(const Duration(milliseconds: 110));
      expect(tester.widget<Opacity>(ghost).opacity, inExclusiveRange(0, 1));
      expect(h.viewport.scale, .9);
      expect(h.viewport.rotation, .08);
      await tester.pumpAndSettle();
      expect(ghost, findsNothing);
      expect(h.editor.notebook.pages.length, 2);
      await h.close(tester);
    });
  }

  testWidgets(
    'page deletion retargets rapid deletes and undo without jumping',
    (tester) async {
      final h = await _CanvasHarness.create(
        notebook: Notebook.blank().copyWith(
          pages: [
            for (final id in ['first', 'second', 'third', 'fourth'])
              NotePage(id: id, width: 250, height: 80),
          ],
        ),
      );
      await h.pump(tester);
      Offset paper(String id) =>
          tester.getTopLeft(find.byKey(ValueKey('page-visibility-$id')));
      h.editor.deletePages({'second'});
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 70));
      final previous = paper('fourth');
      final alpha = tester
          .widget<Opacity>(
            find.byKey(const ValueKey('departing-page-opacity-second')),
          )
          .opacity;
      h.editor.deletePages({'third'});
      await tester.pump();
      expect(paper('fourth'), previous);
      expect(
        tester
            .widget<Opacity>(
              find.byKey(const ValueKey('departing-page-opacity-second')),
            )
            .opacity,
        closeTo(alpha, .001),
      );
      await tester.pump(const Duration(milliseconds: 40));
      final mid = paper('fourth');
      final returning = find.byKey(
        const ValueKey('departing-page-opacity-third'),
      );
      final returnPosition = tester.getTopLeft(returning);
      final returnAlpha = tester.widget<Opacity>(returning).opacity;
      h.editor.undo();
      await tester.pump();
      expect((paper('fourth') - mid).distance, lessThan(.01));
      expect((paper('third') - returnPosition).distance, lessThan(.01));
      expect(returning, findsNothing);
      double shownAlpha() => tester
          .widgetList<Opacity>(
            find.descendant(
              of: find.byKey(const ValueKey('page-view-third')),
              matching: find.byType(Opacity),
            ),
          )
          .last
          .opacity;
      expect(shownAlpha(), closeTo(returnAlpha, .001));
      await tester.pump(const Duration(milliseconds: 40));
      expect(shownAlpha(), greaterThan(returnAlpha));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('departing-page-opacity-third')),
        findsNothing,
      );
      expect(h.editor.notebook.pages.map((p) => p.id), [
        'first',
        'third',
        'fourth',
      ]);
      h.editor.deletePages({'first', 'third'});
      await tester.pump();
      expect(h.editor.page.id, 'fourth');
      await tester.pump(const Duration(milliseconds: 80));
      await h.close(tester);
      await tester.pump(const Duration(seconds: 1));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('page deletion captures a paper still travelling out of view', (
    tester,
  ) async {
    final h = await _CanvasHarness.create(
      notebook: Notebook.blank().copyWith(
        pages: [
          for (final id in [
            'first',
            'second',
            'third',
            'fourth',
            'fifth',
            'sixth',
          ])
            NotePage(id: id, width: 250, height: 250),
        ],
      ),
    );
    await h.pump(tester);
    h.editor.reorderPage(1, 5);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    final before = tester.getRect(
      find.byKey(const ValueKey('page-visibility-second')),
    );
    expect(before.overlaps(const Rect.fromLTWH(0, 0, 600, 500)), isTrue);
    h.editor.deletePages({'second'});
    await tester.pump();
    final ghost = find.byKey(const ValueKey('departing-page-opacity-second'));
    expect(ghost, findsOneWidget);
    expect(tester.getRect(ghost), before);
    await tester.pump(const Duration(milliseconds: 110));
    expect(tester.widget<Opacity>(ghost).opacity, inExclusiveRange(0, 1));
    await tester.pumpAndSettle();
    expect(ghost, findsNothing);
    await h.close(tester);
  });

  testWidgets('page reorder keeps focus and interpolates paper positions', (
    tester,
  ) async {
    final h = await _CanvasHarness.create(
      notebook: Notebook.blank().copyWith(
        pages: [
          for (final (id, color) in [
            ('anchor', 0xfffffefa),
            ('blue', 0xffd9e7ff),
            ('orange', 0xffffd7bd),
          ])
            NotePage(
              id: id,
              width: 250,
              height: 100,
              background: PageBackground(color: color),
              objects: [
                NoteObject(
                  id: 'ink-$id',
                  type: ObjectType.ink,
                  color: 0xff243044,
                  width: 3,
                  points: id == 'blue'
                      ? const [InkPoint(25, 20), InkPoint(160, 45)]
                      : const [
                          InkPoint(20, 78),
                          InkPoint(110, 58),
                          InkPoint(210, 78),
                        ],
                ),
              ],
            ),
        ],
      ),
    );
    await h.pump(tester);
    h.viewport.setTransform(
      scale: 1,
      rotation: .12,
      translation: const Offset(150, 150),
    );
    await tester.pumpAndSettle();
    Offset paper(String id) =>
        tester.getTopLeft(find.byKey(ValueKey('page-visibility-$id')));
    final anchor = paper('anchor');
    final blue = paper('blue');
    final orange = paper('orange');
    Future<void> capture(String frame) => _saveSelectionRender(
      tester,
      h,
      'reorder-$frame',
      directory: 'artifacts/reports/verification/library-ui-feedback',
    );
    await capture('before');
    h.editor.reorderPage(2, 1);
    await tester.pump();
    expect(h.editor.notebook.pages[1].id, 'orange');
    expect(paper('anchor'), anchor);

    expect(paper('orange'), orange);
    expect(paper('blue'), blue);
    await tester.pump(const Duration(milliseconds: 90));
    final crossing = paper('orange');
    expect(crossing.dy, inExclusiveRange(blue.dy, orange.dy));
    await capture('moving');
    // Retarget before the first reorder settles; no jump back to a slot.
    // Page navigation cancels active gestures before submitting each move.
    h.key.currentState!.cancel();
    h.editor.reorderPage(1, 2);
    await tester.pump();
    expect((paper('orange') - crossing).distance, lessThan(.01));
    await tester.pump(const Duration(milliseconds: 90));
    expect(paper('orange').dy, inExclusiveRange(crossing.dy, orange.dy));
    await tester.pumpAndSettle();
    expect((paper('orange') - orange).distance, lessThan(.01));
    expect(paper('anchor'), anchor);
    h.editor.reorderPage(2, 1);
    await tester.pumpAndSettle();
    expect((paper('orange') - blue).distance, lessThan(.01));
    await capture('settled');

    // Reordering the focused page changes document coordinates, but must
    // keep its screen position and existing rotation/scale.
    h.editor.reorderPage(0, 1);
    await tester.pumpAndSettle();
    expect(h.editor.page.id, 'anchor');
    expect((paper('anchor') - anchor).distance, lessThan(.01));
    expect(h.viewport.scale, 1);
    expect(h.viewport.rotation, .12);
    await h.close(tester);
  });

  testWidgets('page reorder animates while automatic tail grows', (
    tester,
  ) async {
    final h = await _CanvasHarness.create(
      notebook: Notebook.blank().copyWith(
        pages: [
          NotePage(id: 'written', width: 250, height: 100),
          NotePage(id: 'auto-1', width: 250, height: 100, automaticBlank: true),
          NotePage(id: 'auto-2', width: 250, height: 100, automaticBlank: true),
        ],
      ),
      automaticBlankPages: 2,
    );
    await h.pump(tester);
    Offset paper(String id) =>
        tester.getTopLeft(find.byKey(ValueKey('page-visibility-$id')));
    final focused = paper('written');
    final auto = paper('auto-1');
    h.editor.reorderPage(0, 1);
    await tester.pump();
    expect(h.editor.notebook.pages.length, 4);
    expect(paper('auto-1'), auto);
    await tester.pump(const Duration(milliseconds: 90));
    expect(paper('auto-1').dy, inExclusiveRange(focused.dy - 124, auto.dy));
    await tester.pumpAndSettle();
    expect(paper('auto-1').dy, closeTo(focused.dy - 124, .01));
    expect(paper('written'), focused);
    await h.close(tester);
  });

  testWidgets('non-contact recognized gesture remains ordinary canvas ink', (
    tester,
  ) async {
    const brush = BrushPreset(
      kind: BrushKind.ballpoint,
      width: 2,
      smoothing: 0,
      pressureEnabled: false,
      speedEnabled: false,
      tiltEnabled: false,
    );
    final target = createInkStroke(
      const [InkPoint(110, 140), InkPoint(150, 160)],
      brush,
      id: 'untouched',
    );
    final h = await _CanvasHarness.create(notebook: _withObject(target));
    final model = _RecordingRecognizer(erase: true);
    await h.pump(
      tester,
      brush: brush,
      recognizer: model,
      settings: const {'shapeAssist': false},
    );
    await _draw(tester, const [
      Offset(70, 100),
      Offset(190, 100),
      Offset(190, 200),
      Offset(70, 200),
      Offset(70, 100),
    ]);
    expect(model.paths, hasLength(1));
    expect(h.editor.page.objects, hasLength(2));
    expect(h.editor.page.objects.first, same(target));
    expect(h.editor.page.objects.last.type, ObjectType.ink);
    expect(h.editor.undoCount, 1);
    expect(
      find.byWidgetPredicate(
        (w) => w is CustomPaint && w.painter is ScribbleFadePaint,
      ),
      findsNothing,
    );
    h.editor.undo();
    expect(h.editor.page.objects, [same(target)]);
    await h.close(tester);
  });

  testWidgets('moving sweep over previous ink erases with one undo', (
    tester,
  ) async {
    final path = List.generate(
      18,
      (i) => Offset(i.isEven ? 60 : 160, 80 + i * 10.0),
    );
    final before = createInkStroke(const [
      InkPoint(110, 160),
      InkPoint(110, 180),
    ], const BrushPreset(width: 2));
    final recognizer = ScribbleEraseRecognizer.load(
      File('assets/models/model_config.json').readAsStringSync(),
    );
    expect(recognizer.classify(path).isErase, isFalse);
    final h = await _CanvasHarness.create(
      notebook: Notebook(
        id: 'sweep',
        title: 'sweep',
        pages: [
          NotePage(id: 'a', width: 400, height: 400, objects: [before]),
        ],
      ),
    );
    await h.pump(tester, recognizer: recognizer);
    await _draw(tester, path);
    expect(h.editor.page.objects, isEmpty);
    expect(h.editor.undoCount, 1);
    h.editor.undo();
    expect(h.editor.page.objects, [before]);
    await h.close(tester);
  });

  testWidgets('undo and editor disposal release unfinished scribble pictures', (
    tester,
  ) async {
    final f = retainedPunctuationFixture();
    final original = [...f.row, ...f.marks, f.upper];
    final h = await _CanvasHarness.create(
      notebook: Notebook(
        id: 'fade-lifetime',
        title: 'fade-lifetime',
        pages: [NotePage(id: 'p', width: 440, height: 220, objects: original)],
      ),
    );
    final model = ScribbleEraseRecognizer.load(
      File('assets/models/model_config.json').readAsStringSync(),
    );
    await h.pump(tester, recognizer: model);
    final fade = find.byWidgetPredicate(
      (w) => w is CustomPaint && w.painter is ScribbleFadePaint,
    );
    ui.Picture picture() =>
        (tester.widget<CustomPaint>(fade).painter as ScribbleFadePaint)
            .beforePicture!;
    await _draw(tester, f.sweep);
    final cancelled = picture();
    await tester.pump(const Duration(milliseconds: 50));
    h.editor.undo();
    await tester.pump();
    expect(h.editor.page.objects, original);
    expect(fade, findsNothing);
    expect(cancelled.debugDisposed, true);
    await _draw(tester, f.sweep, pointer: 11);
    final leaving = picture();
    expect(leaving.debugDisposed, false);
    await h.close(tester);
    expect(leaving.debugDisposed, true);
    expect(tester.takeException(), isNull);
  });

  for (final (theme, size, zoom) in [
    (PaperTheme.light, const Size(600, 500), 1.0),
    (PaperTheme.dark, const Size(320, 420), 1.0),
    (PaperTheme.light, const Size(600, 500), 1.37),
    (PaperTheme.dark, const Size(320, 420), 1.37),
  ]) {
    testWidgets(
      'wide row leaves retained punctuation stable through fade on ${theme.name}'
      '${zoom == 1 ? '' : ' after zoom-in'}',
      (tester) async {
        final f = retainedPunctuationFixture();
        final original = [...f.row, ...f.marks, f.upper];
        final h = await _CanvasHarness.create(
          notebook: Notebook(
            id: 'punctuation',
            title: 'punctuation',
            pages: [
              NotePage(
                id: 'page',
                width: 440,
                height: 220,
                background: PageBackground(theme: theme),
                objects: original,
              ),
            ],
          ),
        );
        final model = ScribbleEraseRecognizer.load(
          File('assets/models/model_config.json').readAsStringSync(),
        );
        expect(model.classify(f.sweep).isErase, true);
        await h.pump(
          tester,
          recognizer: model,
          size: size,
          brush: const BrushPreset(
            kind: BrushKind.ballpoint,
            smoothing: 0,
            width: 2,
            color: 0xffef8a46,
            pressureEnabled: false,
            speedEnabled: false,
            tiltEnabled: false,
          ),
        );
        final scale = math.min(1.0, size.width / 440) * zoom;
        h.viewport.setTransform(
          scale: scale,
          rotation: 0,
          translation: Offset.zero,
        );
        await tester.pump();
        await _waitForPaper(tester);
        final markPoints = [
          for (final mark in f.marks)
            h.viewport.documentToScreen(objectBounds(mark).center),
        ];
        final before = [
          for (final point in markPoints) await h.pixel(tester, point),
        ];
        await _draw(tester, f.sweep.map(h.viewport.documentToScreen).toList());
        expect(h.editor.undoCount, 1);
        expect(h.editor.page.objects, [...f.marks, f.upper]);
        final fade = find.byWidgetPredicate(
          (w) => w is CustomPaint && w.painter is ScribbleFadePaint,
        );
        expect(fade, findsOneWidget);
        final picture =
            (tester.widget<CustomPaint>(fade).painter as ScribbleFadePaint)
                .beforePicture!;
        expect(picture.debugDisposed, false);
        for (var i = 0; i < markPoints.length; i++) {
          expect(await h.pixel(tester, markPoints[i]), before[i]);
        }
        await _saveSelectionRender(
          tester,
          h,
          '${theme.name}${zoom == 1 ? '' : '-zoom'}-start',
          directory: 'artifacts/reports/verification/retained-punctuation',
        );
        await tester.pump(const Duration(milliseconds: 110));
        for (var i = 0; i < markPoints.length; i++) {
          expect(await h.pixel(tester, markPoints[i]), before[i]);
        }
        await _saveSelectionRender(
          tester,
          h,
          '${theme.name}${zoom == 1 ? '' : '-zoom'}-middle',
          directory: 'artifacts/reports/verification/retained-punctuation',
        );
        await tester.pump(const Duration(milliseconds: 111));
        expect(fade, findsNothing);
        expect(picture.debugDisposed, true);
        for (var i = 0; i < markPoints.length; i++) {
          expect(await h.pixel(tester, markPoints[i]), before[i]);
        }
        await _saveSelectionRender(
          tester,
          h,
          '${theme.name}${zoom == 1 ? '' : '-zoom'}-end',
          directory: 'artifacts/reports/verification/retained-punctuation',
        );
        h.editor.undo();
        await tester.pump();
        expect(h.editor.page.objects, original);
        h.editor.redo();
        expect(h.editor.page.objects, [...f.marks, f.upper]);
        await h.close(tester);
      },
    );
  }

  for (final (theme, size) in [
    (PaperTheme.light, const Size(600, 500)),
    (PaperTheme.dark, const Size(320, 420)),
  ]) {
    testWidgets('clipped-loop completion fades its outside tail on '
        '${theme.name}', (tester) async {
      final f = clippedLoopFixture();
      final color = theme == PaperTheme.dark ? 0xffb4d4ff : 0xff243346;
      final original = [
        f.loop.copyWith(color: color),
        f.anchor.copyWith(color: color),
        f.protected.copyWith(color: color),
      ];
      final model = ScribbleEraseRecognizer.load(
        File('assets/models/scribble_intent_v2.json').readAsStringSync(),
      );
      expect(model.modelKind, 'unified_forest');
      expect(
        model
            .classify(
              f.sweep,
              repeatedBodyContext: () => [
                ScribbleRepeatPage(
                  clip: const Rect.fromLTWH(0, 0, 240, 220),
                  objects: original,
                ),
              ],
            )
            .isErase,
        true,
      );
      final h = await _CanvasHarness.create(
        notebook: Notebook(
          id: 'clipped-loop',
          title: 'clipped-loop',
          pages: [
            NotePage(
              id: 'page',
              width: 240,
              height: 220,
              background: PageBackground(theme: theme),
              objects: original,
            ),
          ],
        ),
      );
      await h.pump(
        tester,
        recognizer: model,
        size: size,
        brush: const BrushPreset(
          kind: BrushKind.ballpoint,
          width: 2,
          color: 0xffe26a93,
          smoothing: 0,
          pressureEnabled: false,
          speedEnabled: false,
          tiltEnabled: false,
        ),
      );
      const tailPoint = Offset(108, 100), keepPoint = Offset(188, 100);
      final gesturePoint = Offset.lerp(f.sweep[0], f.sweep[1], .5)!;
      await _waitForPaper(tester);
      final before = await h.pixel(tester, tailPoint);
      final paper = await h.pixel(tester, gesturePoint);
      final keep = await h.pixel(tester, keepPoint);
      await _draw(tester, f.sweep);
      expect(h.editor.page.objects, [same(original.last)]);
      expect(h.editor.undoCount, 1);
      final fade = find.byWidgetPredicate(
        (w) => w is CustomPaint && w.painter is ScribbleFadePaint,
      );

      expect(fade, findsOneWidget);
      final start = await h.pixel(tester, tailPoint);
      final startGesture = await h.pixel(tester, gesturePoint);
      expect(start, before);
      expect(startGesture, isNot(paper));
      Future<void> capture(String frame) => _saveSelectionRender(
        tester,
        h,
        '${theme.name}-$frame',
        directory: 'artifacts/reports/verification/unified-clipped-completion',
      );
      await capture('start');
      await tester.pump(const Duration(milliseconds: 110));
      final sharedOpacity = tester
          .element(fade)
          .findAncestorWidgetOfExactType<FadeTransition>()!;
      expect(sharedOpacity.opacity.value, closeTo(.5, 1e-8));
      final middle = await h.pixel(tester, tailPoint);
      final middleGesture = await h.pixel(tester, gesturePoint);
      expect(await h.pixel(tester, keepPoint), keep);
      await capture('middle');
      await tester.pump(const Duration(milliseconds: 111));
      final end = await h.pixel(tester, tailPoint);
      final endGesture = await h.pixel(tester, gesturePoint);
      expect(fade, findsNothing);
      expect(end, isNot(before));
      for (var channel = 0; channel < 3; channel++) {
        expect(
          middle[channel],
          closeTo((start[channel] + end[channel]) / 2, 2),
        );
        expect(
          middleGesture[channel],
          closeTo((startGesture[channel] + endGesture[channel]) / 2, 2),
        );
      }
      await capture('end');

      expect(await h.pixel(tester, keepPoint), keep);
      h.editor.undo();
      await tester.pump();
      expect(h.editor.page.objects, original);
      await _waitForPaper(tester);
      expect(await h.pixel(tester, tailPoint), before);
      h.editor.redo();
      expect(h.editor.page.objects, [same(original.last)]);
      await h.close(tester);
    });
  }

  for (final scene in [
    'pass-envelope',
    'inherited-graze',
    'row-band-shared',
    'bounded-return',
  ]) {
    for (final (theme, size) in [
      (PaperTheme.light, const Size(600, 500)),
      (PaperTheme.dark, const Size(320, 420)),
    ]) {
      testWidgets(
        '${switch (scene) {
          'inherited-graze' => 'inherited nib support keeps the neighbor stable',
          'row-band-shared' => 'shared row band keeps the unrelated mark stable',
          'bounded-return' => 'bounded body return and gesture fade together',
          _ => 'pass envelope keeps the notch formula stable',
        }} during fade on ${theme.name}',
        (tester) async {
          final graze = inheritedGrazeFixture();
          final f = switch (scene) {
            'inherited-graze' => (
              targets: [graze.target],
              neighbors: [graze.neighbor],
              path: graze.path,
            ),
            'row-band-shared' => rowBandSharedFixture(),
            'bounded-return' => boundedReturnFixture(),
            _ => passEnvelopeFixture(),
          };
          final captureDirectory = 'artifacts/reports/verification/$scene';
          final original = [...f.targets, ...f.neighbors];
          final model = acceptedPassEnvelopeIntent();
          final h = await _CanvasHarness.create(
            notebook: Notebook(
              id: 'pass-envelope',
              title: 'pass-envelope',
              pages: [
                NotePage(
                  id: 'page',
                  width: 400,
                  height: 400,
                  background: PageBackground(theme: theme),
                  objects: original,
                ),
              ],
            ),
          );
          await h.pump(
            tester,
            size: size,
            recognizer: model,
            brush: const BrushPreset(
              kind: BrushKind.ballpoint,
              color: 0xffef8a46,
              width: 3,
              smoothing: 0,
              pressureEnabled: false,
              speedEnabled: false,
              tiltEnabled: false,
            ),
          );
          final (targetPoint, gesturePoint, keepPoint) = switch (scene) {
            'inherited-graze' => (
              const Offset(140, 115),
              const Offset(90, 130),
              const Offset(250, 190),
            ),
            'row-band-shared' => (
              const Offset(115, 92),
              const Offset(250, 80),
              const Offset(145.5, 65.5),
            ),
            'bounded-return' => (
              const Offset(135, 115),
              const Offset(110, 100),
              const Offset(190, 125),
            ),
            _ => (
              const Offset(67, 99),
              const Offset(100, 70),
              const Offset(215, 154),
            ),
          };
          await _waitForPaper(tester);
          final before = await h.pixel(tester, targetPoint);
          final paper = await h.pixel(tester, gesturePoint);
          final keep = await h.pixel(tester, keepPoint);
          await _draw(tester, f.path);
          expect(h.editor.page.objects, f.neighbors);
          expect(h.editor.undoCount, 1);
          final after = h.editor.page;
          final fade = find.byWidgetPredicate(
            (w) => w is CustomPaint && w.painter is ScribbleFadePaint,
          );
          expect(fade, findsOneWidget);
          final start = await h.pixel(tester, targetPoint);
          final startGesture = await h.pixel(tester, gesturePoint);
          expect(start, before);
          expect(startGesture, isNot(paper));
          expect(await h.pixel(tester, keepPoint), keep);
          await _saveSelectionRender(
            tester,
            h,
            '${theme.name}-start',
            directory: captureDirectory,
          );
          await tester.pump(const Duration(milliseconds: 110));
          final middle = await h.pixel(tester, targetPoint);
          final middleGesture = await h.pixel(tester, gesturePoint);
          expect(await h.pixel(tester, keepPoint), keep);
          await _saveSelectionRender(
            tester,
            h,
            '${theme.name}-middle',
            directory: captureDirectory,
          );
          await tester.pump(const Duration(milliseconds: 111));
          final end = await h.pixel(tester, targetPoint);
          expect(fade, findsNothing);
          expect(end, isNot(before));
          for (var channel = 0; channel < 3; channel++) {
            expect(
              middle[channel],
              closeTo((start[channel] + end[channel]) / 2, 2),
            );
            expect(
              middleGesture[channel],
              closeTo((startGesture[channel] + paper[channel]) / 2, 2),
            );
          }
          expect(await h.pixel(tester, keepPoint), keep);
          await _saveSelectionRender(
            tester,
            h,
            '${theme.name}-end',
            directory: captureDirectory,
          );
          h.editor.undo();
          await tester.pump();
          expect(h.editor.page.objects, original);
          await _waitForPaper(tester);
          expect(await h.pixel(tester, targetPoint), before);
          h.editor.redo();
          await tester.pump();
          expect(h.editor.page, same(after));
          await _waitForPaper(tester);
          expect(await h.pixel(tester, keepPoint), keep);
          expect(tester.takeException(), isNull);
          await h.close(tester);
        },
      );
    }
  }

  testWidgets('unified intent shares the real cross-page frame and one undo', (
    tester,
  ) async {
    const brush = BrushPreset(
      kind: BrushKind.ballpoint,
      smoothing: 0,
      color: 0xff4e89e4,
      pressureEnabled: false,
      speedEnabled: false,
      tiltEnabled: false,
    );
    final a = createInkStroke(
      const [InkPoint(60, 110), InkPoint(240, 110)],
      brush,
      id: 'a',
    );
    final b = createInkStroke(
      const [InkPoint(60, 14), InkPoint(240, 14)],
      brush,
      id: 'b',
    );
    final path = [
      for (var i = 0; i < 7; i++)
        Offset(80 + i * 16.0, 140 + (i.isEven ? -48 : 48)),
    ];
    final model = ScribbleEraseRecognizer.load(
      File('assets/models/scribble_intent_v2.json').readAsStringSync(),
    );
    expect(model.classify(path).isErase, false);
    final h = await _CanvasHarness.create(
      notebook: Notebook(
        id: 'two',
        title: 'two',
        pages: [
          NotePage(id: 'a', width: 400, height: 128, objects: [a]),
          NotePage(id: 'b', width: 400, height: 248, objects: [b]),
        ],
      ),
    );
    await h.pump(tester, brush: brush, recognizer: model);
    await _draw(tester, path);
    expect(h.editor.undoCount, 1);
    expect(h.editor.notebook.pages[0].objects, isNot(contains(same(a))));
    expect(h.editor.notebook.pages[1].objects, isNot(contains(same(b))));
    final fade = find.byWidgetPredicate(
      (w) => w is CustomPaint && w.painter is ScribbleFadePaint,
    );
    expect(fade, findsNWidgets(2));
    await _saveSelectionRender(
      tester,
      h,
      'cross-start',
      directory: 'artifacts/reports/verification/unified-intent',
    );
    await tester.pump(const Duration(milliseconds: 110));
    await _saveSelectionRender(
      tester,
      h,
      'cross-middle',
      directory: 'artifacts/reports/verification/unified-intent',
    );
    await tester.pump(const Duration(milliseconds: 111));
    expect(fade, findsNothing);
    await _saveSelectionRender(
      tester,
      h,
      'cross-end',
      directory: 'artifacts/reports/verification/unified-intent',
    );
    h.editor.undo();
    await tester.pump();
    expect(h.editor.notebook.pages[0].objects, [a]);
    expect(h.editor.notebook.pages[1].objects, [b]);
    await h.close(tester);
  });

  for (final (theme, size) in [
    (PaperTheme.light, const Size(600, 500)),
    (PaperTheme.dark, const Size(320, 420)),
  ]) {
    testWidgets('unified intent uses existing fade and undo on ${theme.name}', (
      tester,
    ) async {
      const brush = BrushPreset(
        kind: BrushKind.ballpoint,
        width: 3,
        color: 0xffef8a46,
        smoothing: 0,
        pressureEnabled: false,
        speedEnabled: false,
        tiltEnabled: false,
      );
      final path = [
        for (var i = 0; i < 7; i++)
          Offset(80 + i * 16.0, 140 + (i.isEven ? -48 : 48)),
      ];
      final target = createInkStroke(
        const [InkPoint(60, 140), InkPoint(240, 140)],
        brush.copyWith(color: 0xff4e89e4),
        id: 'target',
      );
      final neighbor = createInkStroke(
        const [InkPoint(265, 105), InkPoint(265, 180)],
        brush.copyWith(color: 0xffa274d1),
        id: 'neighbor',
      );
      final model = ScribbleEraseRecognizer.load(
        File('assets/models/scribble_intent_v2.json').readAsStringSync(),
      );
      expect(model.classify(path).isErase, false);
      expect(model.modelKind, 'unified_forest');
      final decision = model.classify(
        path,
        repeatedBodyContext: () => [
          ScribbleRepeatPage(
            clip: const Rect.fromLTWH(0, 0, 400, 400),
            objects: [target, neighbor],
          ),
        ],
      );
      expect(decision.reason, 'unified_intent');
      final h = await _CanvasHarness.create(
        notebook: Notebook(
          id: 'repeat-fade',
          title: 'repeat-fade',
          pages: [
            NotePage(
              id: 'page',
              width: 400,
              height: 400,
              background: PageBackground(theme: theme),
              objects: [target, neighbor],
            ),
          ],
        ),
      );
      await h.pump(tester, brush: brush, recognizer: model, size: size);
      const targetPoint = Offset(128, 140),
          gesturePoint = Offset(84, 116),
          keepPoint = Offset(265, 140);
      final before = await h.pixel(tester, targetPoint);
      final paper = await h.pixel(tester, gesturePoint);
      final keep = await h.pixel(tester, keepPoint);
      await _draw(tester, path);
      expect(h.editor.undoCount, 1);
      expect(h.editor.page.objects, isNot(contains(same(target))));
      expect(h.editor.page.objects, contains(same(neighbor)));
      final fade = find.byWidgetPredicate(
        (w) => w is CustomPaint && w.painter is ScribbleFadePaint,
      );

      expect(fade, findsOneWidget);
      final start = await h.pixel(tester, targetPoint);
      final startGesture = await h.pixel(tester, gesturePoint);
      expect(start, before);
      expect(startGesture, isNot(paper));
      await _saveSelectionRender(
        tester,
        h,
        '${theme.name}-start',
        directory: 'artifacts/reports/verification/unified-intent',
      );
      await tester.pump(const Duration(milliseconds: 110));
      final mid = await h.pixel(tester, targetPoint);
      final midGesture = await h.pixel(tester, gesturePoint);
      await _saveSelectionRender(
        tester,
        h,
        '${theme.name}-middle',
        directory: 'artifacts/reports/verification/unified-intent',
      );
      await tester.pump(const Duration(milliseconds: 111));
      final end = await h.pixel(tester, targetPoint);
      expect(fade, findsNothing);
      for (var c = 0; c < 3; c++) {
        expect(mid[c], closeTo((start[c] + end[c]) / 2, 2));
        expect(midGesture[c], closeTo((startGesture[c] + paper[c]) / 2, 2));
      }
      await _saveSelectionRender(
        tester,
        h,
        '${theme.name}-end',
        directory: 'artifacts/reports/verification/unified-intent',
      );

      expect(await h.pixel(tester, keepPoint), keep);
      final after = h.editor.page;
      h.editor.undo();
      await tester.pump();
      expect(h.editor.page.objects, [target, neighbor]);
      expect(await h.pixel(tester, targetPoint), before);
      h.editor.redo();
      expect(h.editor.page, same(after));
      await h.close(tester);
    });
  }

  for (final (theme, size) in [
    (PaperTheme.light, const Size(600, 500)),
    (PaperTheme.dark, const Size(320, 420)),

    (PaperTheme.original, const Size(320, 420)),
  ]) {
    testWidgets('smart erase shares alpha across gesture and target '
        'on ${theme.name} paper', (tester) async {
      const brush = BrushPreset(
        kind: BrushKind.ballpoint,
        color: 0xffef8a46,
        width: 3,
        smoothing: 0,
        pressureEnabled: false,
        speedEnabled: false,
        tiltEnabled: false,
      );
      final path = List.generate(
        18,
        (i) => Offset(i.isEven ? 60 : 160, 80 + i * 10.0),
      );
      const targetPoint = Offset(110, 169);
      const gesturePoint = Offset(80, 82);
      const keepPoint = Offset(180, 170);
      const blankInPatch = Offset(80, 90);
      final target = createInkStroke(
        const [InkPoint(110, 152), InkPoint(110, 186)],
        brush.copyWith(color: 0xff4e89e4),
        id: 'target',
      );
      final neighbor = createInkStroke(
        const [InkPoint(180, 144), InkPoint(180, 192)],
        brush.copyWith(color: 0xffa274d1),
        id: 'neighbor',
      );
      final h = await _CanvasHarness.create(
        notebook: Notebook(
          id: 'scribble-fade',
          title: '划删动画',
          pages: [
            NotePage(
              id: 'page',
              width: 400,
              height: 400,
              background: PageBackground(
                kind: BackgroundKind.ruled,
                theme: theme,
                color: theme == PaperTheme.original ? 0x80fffefa : 0xfffffefa,
              ),
              objects: [target, neighbor],
            ),
          ],
        ),
      );
      final recognizer = ScribbleEraseRecognizer.load(
        File('assets/models/model_config.json').readAsStringSync(),
      );
      await h.pump(tester, brush: brush, recognizer: recognizer, size: size);
      final beforeTarget = await h.pixel(tester, targetPoint);
      final paperAtGesture = await h.pixel(tester, gesturePoint);
      final neighborPixel = await h.pixel(tester, keepPoint);
      final blankPixel = await h.pixel(tester, blankInPatch);
      await _draw(tester, path);
      expect(h.editor.page.objects, [neighbor]);
      expect(h.editor.undoCount, 1);
      final fade = find.byWidgetPredicate(
        (w) => w is CustomPaint && w.painter is ScribbleFadePaint,
      );

      const keepFrames = bool.fromEnvironment('NOTE_TEST_SCRIBBLE_FADE_JPEG');
      final startTarget = await h.pixel(tester, targetPoint);
      final startGesture = await h.pixel(tester, gesturePoint);
      expect(fade, findsOneWidget);
      expect(startTarget, beforeTarget);
      expect(startGesture, isNot(paperAtGesture));
      expect(await h.pixel(tester, blankInPatch), blankPixel);
      Future<void> render(String frame) async {
        if (keepFrames) {
          await _saveSelectionRender(
            tester,
            h,
            '${theme.name}-$frame',
            directory: 'artifacts/reports/verification/scribble-fade',
          );
        }
      }

      await render('start');
      await tester.pump(const Duration(milliseconds: 110));
      final midTarget = await h.pixel(tester, targetPoint);
      final midGesture = await h.pixel(tester, gesturePoint);
      expect(await h.pixel(tester, keepPoint), neighborPixel);
      expect(await h.pixel(tester, blankInPatch), blankPixel);
      await render('middle');
      await tester.pump(const Duration(milliseconds: 111));
      expect(fade, findsNothing);
      final endTarget = await h.pixel(tester, targetPoint);
      expect(await h.pixel(tester, gesturePoint), paperAtGesture);
      expect(await h.pixel(tester, keepPoint), neighborPixel);
      for (var channel = 0; channel < 3; channel++) {
        expect(
          midTarget[channel],
          closeTo((startTarget[channel] + endTarget[channel]) / 2, 2),
        );
        expect(
          midGesture[channel],
          closeTo((startGesture[channel] + paperAtGesture[channel]) / 2, 2),
        );
      }
      await render('end');

      h.editor.undo();
      await tester.pump();
      expect(h.editor.page.objects, [target, neighbor]);
      expect(await h.pixel(tester, targetPoint), beforeTarget);
      await h.close(tester);
    });
  }

  testWidgets('one page fragment clips storage but not observed intent', (
    tester,
  ) async {
    final h = await _CanvasHarness.create(
      notebook: Notebook(
        id: 'boundary',
        title: 'boundary',
        pages: [NotePage(id: 'p', width: 400, height: 400)],
      ),
    );
    final recognizer = _RecordingRecognizer();
    await h.pump(tester, recognizer: recognizer);
    await _draw(tester, const [
      Offset(290, 200),
      Offset(375, 200),
      Offset(430, 210),
      Offset(410, 220),
      Offset(470, 235),
    ]);
    expect(recognizer.paths.single.last.dx, closeTo(470, .01));
    final obj = h.editor.page.objects.single;
    expect(objectToPage(obj, obj.points.last.offset).dx, closeTo(400, .01));
    await h.close(tester);
  });
  testWidgets(
    'undo and redo gestures preserve a different visible page and viewport',
    (tester) async {
      final h = await _CanvasHarness.create(
        notebook: Notebook(
          id: 'history-view',
          title: 'history view',
          pages: [
            NotePage(id: 'first', width: 400, height: 400),
            NotePage(id: 'second', width: 400, height: 400),
          ],
        ),
      );
      await h.pump(tester);
      h.editor.addInk(const [
        InkPoint(40, 40),
        InkPoint(180, 80),
      ], const BrushPreset());
      h.editor.setPage(1);
      await tester.pumpAndSettle();
      final offset = ContinuousPageLayout(h.editor.notebook.pages).offsetOf(1);
      h.viewport.setTransform(
        scale: 1.37,
        translation: const Offset(31, 40) - offset * 1.37,
      );
      await tester.pumpAndSettle();
      expect(h.editor.page.id, 'second');
      final before = h.viewport.snapshot;
      Future<void> tap(int fingers, int baseMs) async {
        final contacts = <TestGesture>[];
        for (var i = 0; i < fingers; i++) {
          final contact = await tester.createGesture(pointer: 80 + i);
          await contact.down(
            Offset(180 + i * 35, 220),
            timeStamp: Duration(milliseconds: baseMs + i * 5),
          );
          contacts.add(contact);
        }
        for (var i = 0; i < contacts.length; i++) {
          await contacts[i].up(
            timeStamp: Duration(milliseconds: baseMs + 80 + i * 5),
          );
        }
        await tester.pumpAndSettle();
      }

      await tap(2, 100);
      expect(h.editor.notebook.pages.first.objects, isEmpty);
      expect(h.editor.page.id, 'second');
      expect(h.viewport.scale, before.scale);
      expect(h.viewport.translation, before.translation);
      expect(h.viewport.rotation, before.rotation);
      await tap(3, 400);
      expect(h.editor.notebook.pages.first.objects, hasLength(1));
      expect(h.editor.page.id, 'second');
      expect(h.viewport.scale, before.scale);
      expect(h.viewport.translation, before.translation);
      expect(h.viewport.rotation, before.rotation);
      expect(tester.takeException(), isNull);
      await h.close(tester);
    },
  );
  for (final kind in [
    PointerDeviceKind.touch,
    PointerDeviceKind.stylus,
    PointerDeviceKind.mouse,
  ]) {
    for (final tool in InputTool.values) {
      testWidgets('blank click deselects without changing tool: $kind $tool', (
        tester,
      ) async {
        final h = await _CanvasHarness.create(
          notebook: _withObject(_rectangle()),
          fingerTool: tool,
        );
        h.coordinator.selectPencilTool(tool);
        await h.pump(tester);
        h.editor.selectIds(['rectangle']);
        final gesture = await tester.startGesture(
          const Offset(320, 90),
          kind: kind,
          pointer: 801,
        );
        await gesture.up(timeStamp: const Duration(milliseconds: 50));
        await tester.pump();
        expect(h.editor.selection, isEmpty);
        expect(h.coordinator.fingerTool, tool);
        expect(h.coordinator.pencilTool, tool);
        expect(h.editor.page.objects.length, tool == InputTool.pen ? 2 : 1);
        await h.close(tester);
      });
    }
  }

  for (final tool in [InputTool.pen, InputTool.eraser, InputTool.lasso]) {
    testWidgets(
      'blank stroke starts deselection immediately and cancel restores it: $tool',
      (tester) async {
        final h = await _CanvasHarness.create(
          notebook: _withObject(_rectangle()),
          fingerTool: tool,
        );
        await h.pump(tester);
        h.editor.selectIds(['rectangle']);
        if (tool == InputTool.pen) {
          await _saveSelectionRender(tester, h, 'before');
        }
        final gesture = await tester.startGesture(
          const Offset(320, 90),
          pointer: 811,
        );
        await gesture.moveTo(
          const Offset(335, 110),
          timeStamp: const Duration(milliseconds: 30),
        );
        expect(h.editor.selection, isEmpty);
        if (tool == InputTool.pen) {
          await _saveSelectionRender(tester, h, 'writing');
        }
        await gesture.cancel(timeStamp: const Duration(milliseconds: 50));
        expect(h.editor.selection, {'rectangle'});
        if (tool == InputTool.pen) {
          await _saveSelectionRender(tester, h, 'cancelled');
        }
        expect(h.editor.page.objects.length, 1);
        expect(h.editor.undoCount, 0);
        await h.close(tester);
      },
    );

    testWidgets(
      'second finger restores blank-stroke selection before navigating: $tool',
      (tester) async {
        final h = await _CanvasHarness.create(
          notebook: _withObject(_rectangle()),
          fingerTool: tool,
        );
        h.coordinator.twoFingerUndoEnabled = false;
        await h.pump(tester);
        h.editor.selectIds(['rectangle']);
        final first = await tester.startGesture(
          const Offset(320, 90),
          pointer: 821,
        );
        await first.moveTo(
          const Offset(335, 110),
          timeStamp: const Duration(milliseconds: 30),
        );
        expect(h.editor.selection, isEmpty);
        final second = await tester.startGesture(
          const Offset(270, 200),
          pointer: 822,
        );
        expect(h.editor.selection, {'rectangle'});
        await first.moveTo(
          const Offset(350, 120),
          timeStamp: const Duration(milliseconds: 70),
        );
        await second.moveTo(
          const Offset(290, 220),
          timeStamp: const Duration(milliseconds: 80),
        );
        await first.up(timeStamp: const Duration(milliseconds: 110));
        await second.up(timeStamp: const Duration(milliseconds: 120));
        expect(h.editor.selection, {'rectangle'});
        expect(h.editor.page.objects.length, 1);
        expect(h.editor.undoCount, 0);
        await h.close(tester);
      },
    );
  }

  testWidgets(
    'blank pen stroke keeps its very first sample and does not restore old selection after commit',
    (tester) async {
      final h = await _CanvasHarness.create(
        notebook: _withObject(_rectangle()),
        fingerTool: InputTool.pen,
      );
      await h.pump(tester, settings: {'shapeAssist': false});
      h.editor.selectIds(['rectangle']);
      await _draw(tester, const [
        Offset(320, 90),
        Offset(335, 110),
        Offset(350, 120),
      ]);
      expect(h.editor.selection, isEmpty);
      final ink = h.editor.page.objects.last;
      final samples = ink.points.map((p) => objectToPage(ink, p.offset));
      expect(samples.first, const Offset(320, 90));
      expect(samples.last, const Offset(350, 120));
      expect(h.editor.undoCount, 1);
      h.key.currentState!.cancel();
      expect(h.editor.selection, isEmpty);
      await h.close(tester);
    },
  );

  testWidgets(
    'desk click dismisses without drawing and desk cancellation restores selection',
    (tester) async {
      final h = await _CanvasHarness.create(
        notebook: _withObject(_rectangle()),
        fingerTool: InputTool.pen,
      );
      await h.pump(tester);
      h.editor.selectIds(['rectangle']);
      final first = await tester.startGesture(
        const Offset(500, 100),
        kind: PointerDeviceKind.stylus,
        pointer: 851,
      );
      expect(h.editor.selection, isEmpty);
      await first.cancel();
      expect(h.editor.selection, {'rectangle'});
      final second = await tester.startGesture(
        const Offset(500, 100),
        kind: PointerDeviceKind.stylus,
        pointer: 852,
      );
      await second.up();
      expect(h.editor.selection, isEmpty);
      expect(h.editor.page.objects.length, 1);
      expect(h.editor.undoCount, 0);
      await h.close(tester);
    },
  );

  for (final takeover in [false, true]) {
    testWidgets(
      'explicit new selection survives cancelled eraser snapshot, secondFinger=$takeover',
      (tester) async {
        final original = _rectangle();
        final other = original.copyWith(
          id: 'other',
          position: const Offset(20, 20),
          width: 30,
          height: 30,
        );
        final h = await _CanvasHarness.create(
          notebook: Notebook(
            id: 'note',
            title: 'Selection',
            pages: [
              NotePage(
                id: 'page',
                width: 400,
                height: 400,
                objects: [original, other],
              ),
            ],
          ),
          fingerTool: InputTool.eraser,
        );
        h.coordinator.twoFingerUndoEnabled = false;
        await h.pump(tester);
        h.editor.selectIds(['rectangle']);
        final first = await tester.startGesture(
          const Offset(320, 90),
          pointer: 861,
        );
        expect(h.editor.selection, isEmpty);
        expect(h.editor.hasTransaction, isTrue);
        h.editor.selectIds(['other']);
        if (takeover) {
          final second = await tester.startGesture(
            const Offset(250, 250),
            pointer: 862,
          );
          expect(h.editor.selection, {'other'});
          await first.up();
          await second.up();
        } else {
          await first.cancel();
        }
        expect(h.editor.selection, {'other'});
        expect(h.editor.hasTransaction, isFalse);
        expect(h.editor.undoCount, 0);
        await h.close(tester);
      },
    );
  }

  for (final tool in [
    InputTool.move,
    InputTool.magnifier,
    InputTool.disabled,
  ]) {
    testWidgets('blank navigation drag keeps selection: $tool', (tester) async {
      final h = await _CanvasHarness.create(
        notebook: _withObject(_rectangle()),
        fingerTool: tool,
      );
      h.coordinator.selectPencilTool(tool);
      await h.pump(tester);
      h.editor.selectIds(['rectangle']);
      for (final kind in [PointerDeviceKind.touch, PointerDeviceKind.mouse]) {
        final gesture = await tester.startGesture(
          const Offset(320, 90),
          pointer: 831,
          kind: kind,
        );
        await gesture.moveTo(
          const Offset(350, 130),
          timeStamp: const Duration(milliseconds: 30),
        );
        await gesture.moveTo(
          const Offset(320, 90),
          timeStamp: const Duration(milliseconds: 60),
        );
        await gesture.up(timeStamp: const Duration(milliseconds: 90));
        expect(h.editor.selection, {'rectangle'});
      }
      await h.close(tester);
    });
  }

  testWidgets(
    'palm contact is inert and explicit new selection wins after cancelled blank pen',
    (tester) async {
      final h = await _CanvasHarness.create(
        notebook: _withObject(_rectangle()),
      );
      await h.pump(tester);
      h.editor.selectIds(['rectangle']);
      await tester.sendEventToBinding(
        const PointerDownEvent(
          pointer: 841,
          position: Offset(320, 90),
          radiusMajor: 40,
        ),
      );
      await tester.sendEventToBinding(
        const PointerUpEvent(pointer: 841, position: Offset(320, 90)),
      );
      expect(h.editor.selection, {'rectangle'});
      final pen = await tester.startGesture(
        const Offset(320, 90),
        kind: PointerDeviceKind.stylus,
        pointer: 842,
      );
      expect(h.editor.selection, isEmpty);
      h.editor.clearSelection(); // Explicit decision while preview is alive.
      await pen.cancel();
      expect(h.editor.selection, isEmpty);
      await h.close(tester);
    },
  );

  testWidgets(
    'canvas ignores old terminal events after a reused pointer down',
    (tester) async {
      final h = await _CanvasHarness.create(fingerTool: InputTool.pen);
      await h.pump(tester);
      final listener = tester
          .widgetList<Listener>(
            find.descendant(
              of: find.byType(NoteCanvas),
              matching: find.byType(Listener),
            ),
          )
          .firstWhere((w) => w.onPointerDown != null && w.onPointerUp != null);
      PointerDownEvent down(int t, Offset p) => PointerDownEvent(
        pointer: 100,
        kind: PointerDeviceKind.stylus,
        position: p,
        timeStamp: Duration(microseconds: t),
      );
      PointerMoveEvent move(int t, Offset p) => PointerMoveEvent(
        pointer: 100,
        kind: PointerDeviceKind.stylus,
        position: p,
        timeStamp: Duration(microseconds: t),
      );
      PointerUpEvent up(int t, Offset p) => PointerUpEvent(
        pointer: 100,
        kind: PointerDeviceKind.stylus,
        position: p,
        timeStamp: Duration(microseconds: t),
      );
      // Call the installed Listener handlers to simulate a reordered browser
      // lifecycle without TestGesture sanitizing/rejecting the duplicate down.
      listener.onPointerDown!(down(0, const Offset(50, 100)));
      listener.onPointerMove!(move(10, const Offset(150, 100)));
      listener.onPointerDown!(down(20, const Offset(100, 50)));
      listener.onPointerUp!(up(15, const Offset(150, 100)));
      listener.onPointerCancel!(
        const PointerCancelEvent(
          pointer: 100,
          kind: PointerDeviceKind.stylus,
          timeStamp: Duration(microseconds: 16),
        ),
      );
      expect(h.coordinator.isPencilDown, isTrue);
      expect(h.editor.page.objects, isEmpty);
      listener.onPointerMove!(move(30, const Offset(100, 150)));
      listener.onPointerUp!(up(40, const Offset(100, 150)));
      expect(h.coordinator.isPencilDown, isFalse);
      expect(h.editor.page.objects, hasLength(1));
      final saved = h.editor.page.objects.single;
      expect(saved.points.every((p) => p.x == 0), isTrue);
      listener.onPointerDown!(down(50, const Offset(50, 180)));
      listener.onPointerMove!(move(60, const Offset(150, 180)));
      listener.onPointerUp!(up(70, const Offset(150, 180)));
      expect(h.editor.page.objects, hasLength(2));
      expect(h.editor.page.objects.first, same(saved));
      await tester.pump();
      await h.close(tester);
    },
  );
  for (final kind in [
    PointerDeviceKind.stylus,
    PointerDeviceKind.touch,
    PointerDeviceKind.mouse,
  ]) {
    testWidgets('rapid crossing horizontal/vertical strokes survive: $kind', (
      tester,
    ) async {
      final h = await _CanvasHarness.create(fingerTool: InputTool.pen);
      await h.pump(
        tester,
        settings: {'smartErase': true, 'shapeAssist': true},
        recognizer: ScribbleEraseRecognizer.fromJson(
          File('assets/models/model_config.json').readAsStringSync(),
        ),
      );
      final audit = GestureAudit.instance;
      audit.setEnabled(true);
      audit.clear();
      for (var i = 0; i < 20; i++) {
        Offset point(int j) =>
            i.isEven ? Offset(50 + j * 10.0, 100) : Offset(100, 50 + j * 10.0);
        if (i == 10) {
          final interrupted = await tester.createGesture(
            pointer: 100,
            kind: kind,
          );
          await interrupted.down(
            point(0),
            timeStamp: Duration(milliseconds: i * 20 - 3),
          );
          await interrupted.moveTo(
            point(1),
            timeStamp: Duration(milliseconds: i * 20 - 2),
          );
          await interrupted.cancel(
            timeStamp: Duration(milliseconds: i * 20 - 1),
          );
          expect(h.editor.page.objects.length, i);
        }
        final gesture = await tester.createGesture(pointer: 100, kind: kind);
        await gesture.down(point(0), timeStamp: Duration(milliseconds: i * 20));
        for (var j = 1; j <= 10; j++) {
          await gesture.moveTo(
            point(j),
            timeStamp: Duration(milliseconds: i * 20 + j),
          );
        }
        await gesture.up(timeStamp: Duration(milliseconds: i * 20 + 11));
        // No frame wait between strokes: commit ownership must not block a new down.
        expect(h.editor.page.objects.length, i + 1);
        expect(h.coordinator.hasActiveTransaction, isFalse);
      }
      await tester.pump();
      expect(h.editor.page.objects, hasLength(20));
      final events =
          (jsonDecode(utf8.decode(audit.exportBytes())) as Map)['events']
              as List;
      final commits = events
          .where((e) => e['phase'] == 'action-commit')
          .toList();
      expect(commits, hasLength(20));
      expect(
        commits.every(
          (e) =>
              e['pointer'] == 100 &&
              e['event_us'] is int &&
              e['handler_completed'] == true &&
              e['objects_after'] == e['objects_before'] + 1,
        ),
        isTrue,
      );
      expect(events.where((e) => e['phase'] == 'cancel'), hasLength(1));
      expect(events.where((e) => e['phase'] == 'action-rejected'), isEmpty);
      await h.close(tester);
      audit.clear();
    });
  }
  for (final kind in [
    PointerDeviceKind.touch,
    PointerDeviceKind.stylus,
    PointerDeviceKind.invertedStylus,
  ]) {
    testWidgets('adaptive eraser enabled trajectory, preview, reset: $kind', (
      tester,
    ) async {
      final h = await _CanvasHarness.create(fingerTool: InputTool.eraser);
      final near = createInkStroke([
        const InkPoint(160, 197),
        const InkPoint(230, 197),
      ], const BrushPreset());
      final far = createInkStroke([
        const InkPoint(160, 215),
        const InkPoint(230, 215),
      ], const BrushPreset());
      h.editor.addObject(near);
      h.editor.addObject(far);
      await h.pump(
        tester,
        settings: {
          'adaptiveEraser': true,
          'eraserMode': 'whole',
          'eraserRadius': 9,
        },
      );
      h.coordinator.selectPencilTool(InputTool.eraser);
      final baseline = h.editor.undoCount;
      final input = await tester.startGesture(
        const Offset(170, 180),
        pointer: 40,
        kind: kind,
      );
      await input.moveTo(
        const Offset(194, 180),
        timeStamp: const Duration(milliseconds: 50),
      );
      await tester.pump();
      final before = await h.pixel(tester, const Offset(194, 165));
      for (var i = 2; i <= 13; i++) {
        await input.moveTo(
          Offset(i.isEven ? 170 : 194, 180),
          timeStamp: Duration(milliseconds: i * 50),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tester.pump();
      final enlarged = await h.pixel(tester, const Offset(194, 165));
      expect(h.editor.page.objects.contains(far), isTrue);
      expect(h.editor.page.objects.contains(near), isFalse);
      expect(enlarged, isNot(before));
      // Same position is filtered by preview.add: radius decay must repaint anyway.
      await input.moveTo(
        const Offset(194, 180),
        timeStamp: const Duration(milliseconds: 1000),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 160));
      expect(await h.pixel(tester, const Offset(194, 165)), before);
      await input.up(timeStamp: const Duration(milliseconds: 1050));
      expect(h.editor.undoCount, baseline + 1);
      h.editor.undo();
      expect(h.editor.page.objects.contains(near), isTrue);
      final next = await tester.startGesture(
        const Offset(194, 180),
        pointer: 41,
        kind: kind,
      );
      await tester.pump();
      expect(await h.pixel(tester, const Offset(194, 165)), before);
      expect(h.editor.page.objects.contains(near), isTrue);
      await next.up();
      await h.close(tester);
    });
  }
  for (final kind in [
    PointerDeviceKind.stylus,
    PointerDeviceKind.invertedStylus,
    PointerDeviceKind.mouse,
  ]) {
    for (final enabled in [false, true]) {
      if (enabled && kind != PointerDeviceKind.mouse) continue;
      testWidgets('adaptive stays at base radius: $kind enabled=$enabled', (
        tester,
      ) async {
        final h = await _CanvasHarness.create();
        final near = createInkStroke([
          const InkPoint(160, 197),
          const InkPoint(230, 197),
        ], const BrushPreset());
        h.editor.addObject(near);
        await h.pump(
          tester,
          settings: {
            'adaptiveEraser': enabled,
            'eraserMode': 'whole',
            'eraserRadius': 9,
          },
        );
        h.coordinator.selectPencilTool(InputTool.eraser);
        final baseline = h.editor.undoCount;
        final input = await tester.startGesture(
          const Offset(170, 180),
          pointer: 40,
          kind: kind,
        );
        for (var i = 1; i <= 13; i++) {
          await input.moveTo(
            Offset(i.isEven ? 170 : 194, 180),
            timeStamp: Duration(milliseconds: i * 50),
          );
          await tester.pump(const Duration(milliseconds: 50));
        }
        expect(h.editor.page.objects.single, near);
        await input.up(timeStamp: const Duration(milliseconds: 700));
        expect(h.editor.undoCount, baseline);
        await h.close(tester);
      });
    }
  }
  for (final kind in [
    PointerDeviceKind.touch,
    PointerDeviceKind.stylus,
    PointerDeviceKind.invertedStylus,
  ]) {
    for (final undo in [false, true]) {
      testWidgets('adaptive expanded erase rolls back: $kind undo=$undo', (
        tester,
      ) async {
        final h = await _CanvasHarness.create(fingerTool: InputTool.eraser);
        final near = createInkStroke([
          const InkPoint(160, 197),
          const InkPoint(230, 197),
        ], const BrushPreset());
        h.editor.addObject(near);
        await h.pump(
          tester,
          settings: {
            'adaptiveEraser': true,
            'eraserMode': 'whole',
            'eraserRadius': 9,
          },
        );
        h.coordinator.selectPencilTool(InputTool.eraser);
        final baseline = h.editor.undoCount;
        final input = await tester.startGesture(
          const Offset(170, 180),
          pointer: 40,
          kind: kind,
        );
        for (var i = 1; i <= 13; i++) {
          await input.moveTo(
            Offset(i.isEven ? 170 : 194, 180),
            timeStamp: Duration(milliseconds: i * 50),
          );
          await tester.pump(const Duration(milliseconds: 50));
        }
        expect(h.editor.page.objects, isEmpty);
        if (undo) {
          await input.up(timeStamp: const Duration(milliseconds: 700));
          expect(h.editor.undoCount, baseline + 1);
          h.coordinator.requestUndo();
        } else {
          await input.cancel();
        }
        expect(h.editor.page.objects.single, near);
        expect(h.editor.undoCount, baseline);
        expect(h.coordinator.pencilTool, InputTool.eraser);
        await h.close(tester);
      });
    }
  }
  testWidgets('adaptive expanded erase rolls back on second finger', (
    tester,
  ) async {
    final h = await _CanvasHarness.create(fingerTool: InputTool.eraser);
    final near = createInkStroke([
      const InkPoint(160, 197),
      const InkPoint(230, 197),
    ], const BrushPreset());
    h.editor.addObject(near);
    await h.pump(
      tester,
      settings: {
        'adaptiveEraser': true,
        'eraserMode': 'whole',
        'eraserRadius': 9,
      },
    );
    final baseline = h.editor.undoCount;
    final first = await tester.startGesture(
      const Offset(170, 180),
      pointer: 51,
    );
    for (var i = 1; i <= 13; i++) {
      await first.moveTo(
        Offset(i.isEven ? 170 : 194, 180),
        timeStamp: Duration(milliseconds: i * 50),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(h.editor.page.objects, isEmpty);
    final second = await tester.startGesture(
      const Offset(260, 260),
      pointer: 52,
    );
    expect(h.editor.page.objects.single, near);
    await first.up();
    await second.up();
    expect(h.editor.undoCount, baseline);
    await h.close(tester);
  });

  for (final kind in [PointerDeviceKind.touch, PointerDeviceKind.stylus]) {
    for (final mode in ['partial', 'whole']) {
      testWidgets(
        'eraser contact immediately erases and commits once: $kind $mode',
        (tester) async {
          final h = await _CanvasHarness.create(fingerTool: InputTool.eraser);
          final ink = createInkStroke([
            const InkPoint(60, 180),
            const InkPoint(280, 180),
          ], const BrushPreset());
          h.editor.addObject(ink);
          await h.pump(tester, settings: {'eraserMode': mode});
          h.coordinator.selectPencilTool(InputTool.eraser);
          final baseline = h.editor.undoCount;
          final input = await tester.startGesture(
            const Offset(170, 180),
            pointer: 10,
            kind: kind,
          );
          expect(h.editor.page.objects.contains(ink), isFalse);
          if (mode == 'whole') {
            expect(h.editor.page.objects, isEmpty);
          } else {
            expect(h.editor.page.objects.length, 2);
          }
          // Down is reversible preview; a long stationary hold must still commit.
          expect(h.editor.undoCount, baseline);
          await tester.pump(const Duration(milliseconds: 700));
          await input.up(timeStamp: const Duration(milliseconds: 700));
          expect(h.editor.undoCount, baseline + 1);
          h.editor.undo();
          expect(h.editor.page.objects.single, ink);
          await h.close(tester);
        },
      );
      testWidgets(
        'eraser contact cancellation restores original: $kind $mode',
        (tester) async {
          final h = await _CanvasHarness.create(fingerTool: InputTool.eraser);
          final ink = createInkStroke([
            const InkPoint(60, 180),
            const InkPoint(280, 180),
          ], const BrushPreset());
          h.editor.addObject(ink);
          await h.pump(tester, settings: {'eraserMode': mode});
          h.coordinator.selectPencilTool(InputTool.eraser);
          final baseline = h.editor.undoCount;
          final input = await tester.startGesture(
            const Offset(170, 180),
            pointer: 10,
            kind: kind,
          );
          await input.cancel();
          expect(h.editor.page.objects.single, ink);
          expect(h.editor.undoCount, baseline);
          await h.close(tester);
        },
      );
    }
  }
  testWidgets(
    'eraser contact rolls back before two-finger undo and three-finger redo',
    (tester) async {
      final h = await _CanvasHarness.create(fingerTool: InputTool.eraser);
      final ink = createInkStroke([
        const InkPoint(60, 180),
        const InkPoint(280, 180),
      ], const BrushPreset());
      h.editor.addObject(ink);
      await h.pump(tester, settings: {'eraserMode': 'whole'});
      final baseline = h.editor.undoCount;
      final first = await tester.startGesture(
        const Offset(170, 180),
        pointer: 1,
      );
      expect(h.editor.page.objects, isEmpty);
      final second = await tester.startGesture(
        const Offset(220, 220),
        pointer: 2,
      );
      expect(h.editor.page.objects.single, ink);
      await first.up();
      expect(h.editor.page.objects.single, ink);
      await second.up();
      expect(h.editor.page.objects, isEmpty);
      expect(h.editor.undoCount, baseline - 1);
      final a = await tester.startGesture(const Offset(170, 180), pointer: 3);
      final b = await tester.startGesture(const Offset(220, 220), pointer: 4);
      final c = await tester.startGesture(const Offset(300, 220), pointer: 5);
      await a.up();
      await c.up();
      expect(h.editor.page.objects, isEmpty);
      await b.up();
      expect(h.editor.page.objects.single, ink);
      expect(h.editor.undoCount, baseline);
      await h.close(tester);
    },
  );

  Future<void> trackpad(WidgetTester tester, PointerEvent event) async {
    await tester.sendEventToBinding(event);
    await tester.pump();
  }

  testWidgets('trackpad cumulative pan and pinch preserve anchor and content', (
    tester,
  ) async {
    final h = await _CanvasHarness.create();
    await h.pump(tester);
    await trackpad(
      tester,
      const PointerPanZoomStartEvent(pointer: 71, position: Offset(200, 200)),
    );
    for (final factor in [1.5, 2.0]) {
      await trackpad(
        tester,
        PointerPanZoomUpdateEvent(
          pointer: 71,
          position: const Offset(200, 200),
          pan: const Offset(40, 30),
          scale: factor,
        ),
      );
      expect(h.viewport.scale, factor);
      expect(
        h.viewport.documentToScreen(const Offset(200, 200)),
        const Offset(240, 230),
      );
    }
    await trackpad(
      tester,
      const PointerPanZoomEndEvent(pointer: 71, position: Offset(200, 200)),
    );
    await trackpad(
      tester,
      const PointerPanZoomStartEvent(pointer: 72, position: Offset(240, 230)),
    );
    await trackpad(
      tester,
      const PointerPanZoomUpdateEvent(
        pointer: 72,
        position: Offset(240, 230),
        pan: Offset(-20, -10),
      ),
    );
    expect(h.viewport.scale, 2);
    expect(
      h.viewport.documentToScreen(const Offset(200, 200)),
      const Offset(220, 220),
    );
    await trackpad(
      tester,
      const PointerPanZoomEndEvent(pointer: 72, position: Offset(240, 230)),
    );
    expect(h.editor.undoCount, 0);
    expect(h.editor.hasTransaction, isFalse);
    expect(h.editor.page.objects, isEmpty);
    await h.close(tester);
  });

  testWidgets('trackpad uses local displacement in an offset canvas', (
    tester,
  ) async {
    final h = await _CanvasHarness.create();
    await h.pump(tester, origin: const Offset(112, 64));
    await trackpad(
      tester,
      const PointerPanZoomStartEvent(pointer: 71, position: Offset(312, 264)),
    );
    await trackpad(
      tester,
      const PointerPanZoomUpdateEvent(
        pointer: 71,
        position: Offset(312, 264),
        pan: Offset(30, 20),
        scale: 1.5,
      ),
    );
    expect(
      h.viewport.documentToScreen(const Offset(200, 200)),
      const Offset(230, 220),
    );
    await trackpad(
      tester,
      const PointerPanZoomEndEvent(pointer: 71, position: Offset(312, 264)),
    );
    await h.close(tester);
  });

  testWidgets(
    'trackpad renders transformed ink and fine-writing accepts pinch',
    (tester) async {
      final h = await _CanvasHarness.create();
      await h.pump(tester);
      await _draw(tester, const [Offset(160, 200), Offset(240, 200)]);
      await trackpad(
        tester,
        const PointerPanZoomStartEvent(pointer: 71, position: Offset(200, 200)),
      );
      await trackpad(
        tester,
        const PointerPanZoomUpdateEvent(
          pointer: 71,
          position: Offset(200, 200),
          pan: Offset(30, 20),
          scale: 1.5,
        ),
      );
      await trackpad(
        tester,
        const PointerPanZoomEndEvent(pointer: 71, position: Offset(200, 200)),
      );
      final pixel = await h.pixel(tester, const Offset(230, 220));
      expect(pixel.take(3).every((channel) => channel < 100), isTrue);
      await tester.runAsync(() async {
        final boundary =
            h.captureKey.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        final image = await boundary.toImage(pixelRatio: 1);
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        final file = File('build/trackpad/ink-after-pan-pinch.png');
        await file.parent.create(recursive: true);
        await file.writeAsBytes(data!.buffer.asUint8List());
        image.dispose();
      });
      expect(h.editor.undoCount, 1);
      expect(
        objectToPage(
          h.editor.page.objects.single,
          h.editor.page.objects.single.points.first.offset,
        ),
        const Offset(160, 200),
      );
      await h.pump(
        tester,
        focusDocument: const Offset(200, 200),
        resetViewport: false,
      );
      final scale = h.viewport.scale;
      final anchor = h.viewport.screenToDocument(const Offset(300, 250));
      await trackpad(
        tester,
        const PointerPanZoomStartEvent(pointer: 72, position: Offset(300, 250)),
      );
      await trackpad(
        tester,
        const PointerPanZoomUpdateEvent(
          pointer: 72,
          position: Offset(300, 250),
          pan: Offset(20, 30),
          scale: 1.2,
        ),
      );
      expect(h.viewport.scale, closeTo(scale * 1.2, 1e-8));
      expect(
        (h.viewport.documentToScreen(anchor) - const Offset(320, 280)).distance,
        lessThan(1e-8),
      );
      await trackpad(
        tester,
        const PointerPanZoomEndEvent(pointer: 72, position: Offset(300, 250)),
      );
      await h.close(tester);
    },
  );

  testWidgets(
    'trackpad scale clamps and rotation settles around moving anchor',
    (tester) async {
      final h = await _CanvasHarness.create();
      await h.pump(tester);
      await trackpad(
        tester,
        const PointerPanZoomStartEvent(pointer: 71, position: Offset(200, 200)),
      );
      await trackpad(
        tester,
        const PointerPanZoomUpdateEvent(
          pointer: 71,
          position: Offset(200, 200),
          pan: Offset(30, 20),
          scale: 1000,
          rotation: math.pi / 2,
        ),
      );
      await trackpad(
        tester,
        const PointerPanZoomEndEvent(pointer: 71, position: Offset(200, 200)),
      );
      await tester.pumpAndSettle();
      expect(h.viewport.scale, h.viewport.maxScale);
      expect(h.viewport.rotation, closeTo(math.pi / 2, 1e-8));
      expect(
        (h.viewport.documentToScreen(const Offset(200, 200)) -
                const Offset(230, 220))
            .distance,
        lessThan(1e-8),
      );
      await h.close(tester);
    },
  );

  testWidgets('new pen freezes trackpad and ignores its late updates', (
    tester,
  ) async {
    final h = await _CanvasHarness.create();
    await h.pump(tester);
    await trackpad(
      tester,
      const PointerPanZoomStartEvent(pointer: 71, position: Offset(200, 200)),
    );
    await trackpad(
      tester,
      const PointerPanZoomUpdateEvent(
        pointer: 71,
        position: Offset(200, 200),
        scale: 1.5,
      ),
    );
    final pen = await tester.startGesture(
      const Offset(200, 200),
      pointer: 1,
      kind: PointerDeviceKind.stylus,
    );
    final frozen = h.viewport.snapshot;
    await trackpad(
      tester,
      const PointerPanZoomUpdateEvent(
        pointer: 71,
        position: Offset(200, 200),
        scale: 3,
      ),
    );
    await trackpad(
      tester,
      const PointerPanZoomEndEvent(pointer: 71, position: Offset(200, 200)),
    );
    expect(h.viewport.scale, frozen.scale);
    expect(h.viewport.translation, frozen.translation);
    await pen.moveTo(const Offset(240, 200));
    await pen.up();
    expect(h.editor.page.objects.length, 1);
    await h.close(tester);
  });

  testWidgets(
    'trackpad does not interrupt pen and fit cancels its stale events',
    (tester) async {
      final h = await _CanvasHarness.create();
      await h.pump(tester);
      final pen = await tester.startGesture(
        const Offset(80, 80),
        pointer: 1,
        kind: PointerDeviceKind.stylus,
      );
      await pen.moveTo(const Offset(120, 120));
      await trackpad(
        tester,
        const PointerPanZoomStartEvent(pointer: 71, position: Offset(200, 200)),
      );
      await trackpad(
        tester,
        const PointerPanZoomUpdateEvent(
          pointer: 71,
          position: Offset(200, 200),
          scale: 2,
        ),
      );
      expect(h.viewport.scale, 1);
      await trackpad(
        tester,
        const PointerPanZoomEndEvent(pointer: 71, position: Offset(200, 200)),
      );
      await pen.up();
      expect(h.editor.page.objects.length, 1);
      await trackpad(
        tester,
        const PointerPanZoomStartEvent(pointer: 72, position: Offset(200, 200)),
      );
      h.key.currentState!.fit();
      await tester.pumpAndSettle();
      final fitted = h.viewport.snapshot;
      await trackpad(
        tester,
        const PointerPanZoomUpdateEvent(
          pointer: 72,
          position: Offset(200, 200),
          scale: 3,
        ),
      );
      expect(h.viewport.scale, fitted.scale);
      expect(h.viewport.translation, fitted.translation);
      await trackpad(
        tester,
        const PointerPanZoomEndEvent(pointer: 72, position: Offset(200, 200)),
      );
      await h.close(tester);
    },
  );

  testWidgets(
    'Pencil writes while independent finger tool selects the same real canvas',
    (tester) async {
      final h = await _CanvasHarness.create();
      await h.pump(tester);
      await _draw(tester, const [Offset(80, 100), Offset(240, 100)]);
      expect(h.editor.page.objects, hasLength(1));
      expect(h.editor.page.objects.single.type, ObjectType.ink);
      await _draw(
        tester,
        const [
          Offset(65, 80),
          Offset(255, 80),
          Offset(255, 120),
          Offset(65, 120),
          Offset(65, 80),
        ],
        kind: PointerDeviceKind.touch,
        pointer: 20,
      );
      expect(h.editor.page.objects, hasLength(1));
      expect(h.editor.selection, {h.editor.page.objects.single.id});
      expect(h.coordinator.pencilTool, InputTool.pen);
      expect(h.coordinator.fingerTool, InputTool.lasso);
      expect(tester.takeException(), isNull);
      await h.close(tester);
    },
  );

  testWidgets(
    'second finger cancels partial erase then navigates without a content command',
    (tester) async {
      final h = await _CanvasHarness.create(fingerTool: InputTool.eraser);
      await h.pump(tester);
      await _draw(tester, const [Offset(80, 100), Offset(260, 100)]);
      final original = h.editor.page.objects.single;
      final history = h.editor.undoCount;
      final first = await tester.startGesture(
        const Offset(140, 100),
        pointer: 1,
      );
      await first.moveTo(
        const Offset(170, 100),
        timeStamp: const Duration(milliseconds: 40),
      );
      expect(h.editor.hasTransaction, isTrue);
      expect(h.editor.page.objects, hasLength(2));
      final second = await tester.createGesture(pointer: 2);
      await second.down(
        const Offset(320, 200),
        timeStamp: const Duration(milliseconds: 50),
      );
      await tester.pump();
      expect(h.editor.hasTransaction, isFalse);
      expect(identical(h.editor.page.objects.single, original), isTrue);
      final before = h.viewport.snapshot;
      await first.moveTo(
        const Offset(190, 135),
        timeStamp: const Duration(milliseconds: 80),
      );
      await second.moveTo(
        const Offset(355, 235),
        timeStamp: const Duration(milliseconds: 100),
      );
      await first.up(timeStamp: const Duration(milliseconds: 130));
      await second.up(timeStamp: const Duration(milliseconds: 140));
      expect(h.viewport.translation, isNot(before.translation));
      expect(h.editor.undoCount, history);
      expect(h.editor.page.objects.single, original);
      await h.close(tester);
    },
  );

  testWidgets(
    'outer corner rotation works for Pencil and undo restores geometry',
    (tester) async {
      final h = await _CanvasHarness.create(
        notebook: _withObject(_rectangle()),
      );
      await h.pump(tester);
      h.editor.selectAll();
      await tester.pump();
      final gesture = await tester.startGesture(
        const Offset(65, 100),
        kind: PointerDeviceKind.stylus,
        pointer: 37,
      );
      await gesture.moveTo(
        const Offset(200, 65),
        timeStamp: const Duration(milliseconds: 40),
      );
      await gesture.up(timeStamp: const Duration(milliseconds: 60));
      await tester.pump();
      expect(h.editor.page.objects.single.rotation, closeTo(math.pi / 2, 1e-6));
      expect(h.editor.page.objects.single.scaleX, 1);
      expect(h.editor.undoCount, 1);
      h.editor.undo();
      expect(h.editor.page.objects.single.rotation, 0);
      await h.close(tester);
    },
  );

  testWidgets(
    'rotated shape edge resizes local width and keeps mirrored sign',
    (tester) async {
      final h = await _CanvasHarness.create(
        notebook: _withObject(
          _rectangle().copyWith(rotation: math.pi / 2, scaleX: -1),
        ),
      );
      await h.pump(tester);
      h.editor.selectAll();
      await tester.pump();
      final gesture = await tester.startGesture(
        const Offset(150, 200),
        kind: PointerDeviceKind.stylus,
        pointer: 41,
      );
      await gesture.moveTo(
        const Offset(150, 250),
        timeStamp: const Duration(milliseconds: 40),
      );
      await gesture.up(timeStamp: const Duration(milliseconds: 60));
      await tester.pump();
      expect(h.editor.page.objects.single.scaleX, -1.5);
      expect(h.editor.page.objects.single.scaleY, 1);
      expect(h.editor.page.objects.single.rotation, math.pi / 2);
      expect(
        (objectToPage(h.editor.page.objects.single, const Offset(100, 50)) -
                const Offset(150, 100))
            .distance,
        lessThan(1e-8),
      );
      expect(
        (objectToPage(h.editor.page.objects.single, const Offset(0, 50)) -
                const Offset(150, 250))
            .distance,
        lessThan(1e-8),
      );
      expect(h.editor.undoCount, 1);
      h.editor.undo();
      expect(h.editor.page.objects.single.scaleX, -1);
      await h.close(tester);
    },
  );

  for (var edge = 0; edge < 4; edge++) {
    testWidgets(
      'shape edge $edge follows the pointer and fixes its opposite edge',
      (tester) async {
        final original = _rectangle();
        final h = await _CanvasHarness.create(notebook: _withObject(original));
        await h.pump(tester);
        h.editor.selectAll();
        await tester.pump();
        final start = [
          const Offset(150, 100),
          const Offset(200, 150),
          const Offset(150, 200),
          const Offset(100, 150),
        ][edge];
        final delta = [
          const Offset(0, -40),
          const Offset(40, 0),
          const Offset(0, 40),
          const Offset(-40, 0),
        ][edge];
        final oppositeLocal = [
          const Offset(50, 100),
          const Offset(0, 50),
          const Offset(50, 0),
          const Offset(100, 50),
        ][edge];
        final movingLocal = const Offset(100, 100) - oppositeLocal;
        final fixed = objectToPage(original, oppositeLocal);
        final gesture = await tester.startGesture(
          start,
          kind: PointerDeviceKind.stylus,
        );
        await gesture.moveTo(
          start + delta,
          timeStamp: const Duration(milliseconds: 40),
        );
        await gesture.up(timeStamp: const Duration(milliseconds: 60));
        await tester.pump();
        final resized = h.editor.page.objects.single;
        expect(
          (objectToPage(resized, oppositeLocal) - fixed).distance,
          lessThan(1e-8),
        );
        expect(
          (objectToPage(resized, movingLocal) - start - delta).distance,
          lessThan(1e-8),
        );
        expect(h.editor.undoCount, 1);
        if (edge == 1) {
          await tester.runAsync(() async {
            final boundary =
                h.captureKey.currentContext!.findRenderObject()!
                    as RenderRepaintBoundary;
            final image = await boundary.toImage();
            final bytes = await image.toByteData(
              format: ui.ImageByteFormat.png,
            );
            image.dispose();
            final file = File(
              'artifacts/reports/verification/library-reference/resize/right-edge.png',
            );
            await file.parent.create(recursive: true);
            await file.writeAsBytes(bytes!.buffer.asUint8List());
          });
        }
        h.editor.undo();
        expect(h.editor.page.objects.single, original);
        await h.close(tester);
      },
    );
  }

  for (var corner = 0; corner < 4; corner++) {
    testWidgets(
      'selection corner $corner keeps the opposite corner stationary',
      (tester) async {
        final h = await _CanvasHarness.create(
          notebook: _withObject(_rectangle()),
        );
        await h.pump(tester);
        h.editor.selectAll();
        await tester.pump();
        final before = h.editor.selectionBounds!;
        List<Offset> corners(Rect rect) => [
          rect.topLeft,
          rect.topRight,
          rect.bottomRight,
          rect.bottomLeft,
        ];
        final start = corners(before)[corner];
        final fixed = corners(before)[(corner + 2) % 4];
        final delta = (start - before.center) * .5;
        final gesture = await tester.startGesture(
          start,
          kind: PointerDeviceKind.stylus,
        );
        await gesture.moveTo(
          start + delta,
          timeStamp: const Duration(milliseconds: 40),
        );
        await gesture.up(timeStamp: const Duration(milliseconds: 60));
        await tester.pump();
        final after = h.editor.selectionBounds!;
        expect(
          (corners(after)[(corner + 2) % 4] - fixed).distance,
          lessThan(1e-8),
        );
        expect(
          (corners(after)[corner] - start - delta).distance,
          lessThan(1e-8),
        );
        await h.close(tester);
      },
    );
  }

  testWidgets('edge dragged past center clamps without flipping shape', (
    tester,
  ) async {
    final h = await _CanvasHarness.create(notebook: _withObject(_rectangle()));
    await h.pump(tester);
    h.editor.selectAll();
    await tester.pump();
    final gesture = await tester.startGesture(
      const Offset(200, 150),
      pointer: 42,
    );
    await gesture.moveTo(
      const Offset(100, 150),
      timeStamp: const Duration(milliseconds: 40),
    );
    await gesture.up(timeStamp: const Duration(milliseconds: 60));
    expect(h.editor.page.objects.single.scaleX, 0.05);
    expect(h.editor.page.objects.single.scaleY, 1);
    await h.close(tester);
  });

  testWidgets(
    'same IDs reselected reset frame and semantic actions refresh with selection',
    (tester) async {
      final h = await _CanvasHarness.create(
        notebook: _withObject(_rectangle()),
      );
      await h.pump(tester);
      bool hasActions() => tester
          .widgetList<Semantics>(find.byType(Semantics))
          .any((w) => w.properties.customSemanticsActions?.isNotEmpty ?? false);
      dynamic frame() =>
          (tester
                      .widgetList<CustomPaint>(find.byType(CustomPaint))
                      .firstWhere(
                        (w) =>
                            w.painter.runtimeType.toString() ==
                            '_OverlayPainter',
                      )
                      .painter
                  as dynamic)
              .selection;
      expect(hasActions(), isFalse);
      h.editor.selectAll();
      await tester.pump();
      expect(hasActions(), isTrue);
      final gesture = await tester.startGesture(
        const Offset(65, 100),
        kind: PointerDeviceKind.stylus,
        pointer: 43,
      );
      await gesture.moveTo(
        const Offset(200, 65),
        timeStamp: const Duration(milliseconds: 40),
      );
      await gesture.up(timeStamp: const Duration(milliseconds: 60));
      await tester.pump();
      expect(frame().angle, closeTo(math.pi / 2, 1e-6));
      h.editor.selectAll();
      await tester.pump();
      expect(frame().angle, 0);
      h.editor.clearSelection();
      await tester.pump();
      expect(hasActions(), isFalse);
      await h.close(tester);
    },
  );

  testWidgets('mixed locked selection hides transform actions', (tester) async {
    final notebook = _withObject(_rectangle());
    final h = await _CanvasHarness.create(
      notebook: notebook.copyWith(
        pages: [
          notebook.pages.single.copyWith(
            objects: [
              _rectangle(),
              _rectangle(locked: true)
                  .copyWith(id: 'locked', position: const Offset(240, 100)),
            ],
          ),
        ],
      ),
    );
    await h.pump(tester);
    h.editor.selectAll();
    await tester.pump();
    expect(
      tester
          .widgetList<Semantics>(find.byType(Semantics))
          .any((w) => w.properties.customSemanticsActions?.isNotEmpty ?? false),
      isFalse,
    );
    final painter =
        tester
                .widgetList<CustomPaint>(find.byType(CustomPaint))
                .firstWhere(
                  (w) => w.painter.runtimeType.toString() == '_OverlayPainter',
                )
                .painter
            as dynamic;
    expect(painter.locked, isTrue);
    await h.close(tester);
  });

  testWidgets(
    'bounded semantic scale keeps frame equal to actual object at limit',
    (tester) async {
      final h = await _CanvasHarness.create(
        notebook: _withObject(_rectangle().copyWith(scaleX: 99, scaleY: 99)),
      );
      await h.pump(tester);
      h.editor.selectAll();
      await tester.pump();
      final actions = tester
          .widgetList<Semantics>(find.byType(Semantics))
          .firstWhere(
            (w) => w.properties.customSemanticsActions?.isNotEmpty ?? false,
          )
          .properties
          .customSemanticsActions!;
      actions.entries
          .firstWhere((entry) => entry.key.label == '放大选中内容')
          .value();
      await tester.pump();
      expect(h.editor.page.objects.single.scaleX, 100);
      final painter =
          tester
                  .widgetList<CustomPaint>(find.byType(CustomPaint))
                  .firstWhere(
                    (w) =>
                        w.painter.runtimeType.toString() == '_OverlayPainter',
                  )
                  .painter
              as dynamic;
      expect(
        painter.selection.rect.width,
        closeTo(h.editor.selectionBounds!.width, 1e-6),
      );
      expect(h.editor.undoCount, 1);
      await h.close(tester);
    },
  );

  for (final device in [PointerDeviceKind.touch, PointerDeviceKind.stylus]) {
    for (final tool in [InputTool.pen, InputTool.eraser]) {
      testWidgets(
        'selected body intercepts $device $tool without touching lower content',
        (tester) async {
          final original = _rectangle();
          final underneath = _rectangle().copyWith(
            id: 'underneath',
            position: const Offset(80, 80),
            width: 150,
            height: 150,
          );
          final notebook = _withObject(original);
          final h = await _CanvasHarness.create(
            notebook: notebook.copyWith(
              pages: [
                notebook.pages.single.copyWith(objects: [underneath, original]),
              ],
            ),
            fingerTool: tool,
          );
          await h.pump(tester, settings: {'objectSnap': false});
          h.coordinator.selectPencilTool(tool);
          h.editor.selectIds(['rectangle']);
          await tester.pump();
          final gesture = await tester.startGesture(
            const Offset(150, 150),
            kind: device,
            pointer: 61,
          );
          await gesture.moveTo(
            const Offset(170, 150),
            timeStamp: const Duration(milliseconds: 60),
          );
          await gesture.up(timeStamp: const Duration(milliseconds: 90));
          await tester.pump();
          expect(h.editor.page.objects.length, 2);
          expect(h.editor.page.objects.first.toJson(), underneath.toJson());
          expect(h.editor.page.objects.last.position.dx, greaterThan(100));
          expect(h.editor.undoCount, 1);
          expect(h.coordinator.fingerTool, tool);
          expect(h.coordinator.pencilTool, tool);
          if (tool == InputTool.pen) {
            final outside = await tester.startGesture(
              const Offset(300, 300),
              kind: device,
              pointer: 62,
            );
            await outside.moveTo(
              const Offset(340, 300),
              timeStamp: const Duration(milliseconds: 160),
            );
            await outside.up(timeStamp: const Duration(milliseconds: 190));
            expect(h.editor.page.objects.length, 3);
            expect(h.editor.page.objects.last.type, ObjectType.ink);
          }
          await h.close(tester);
        },
      );
    }
  }

  for (final theme in [PaperTheme.light, PaperTheme.dark]) {
    for (final narrow in [false, true]) {
      final variant =
          '${theme.name}-${narrow ? 'narrow-safe-large' : 'tablet'}';
      testWidgets(
        'locked44 tapped image yields to foreground lasso and first stylus ink $variant',
        (tester) async {
          final size = narrow ? const Size(360, 640) : const Size(900, 700);
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          final prepared = (await tester.runAsync(() async {
            await (FontLoader('Locked44NotoSansSC')..addFont(
                  loadFontFixture('assets/fonts/NotoSansSC-Regular.ttf'),
                ))
                .load();
            final h = await _CanvasHarness.create(
              notebook: Notebook(
                id: 'locked44',
                title: '固定底图',
                pages: [
                  NotePage(
                    id: 'page',
                    width: 400,
                    height: 400,
                    background: PageBackground(theme: theme),
                  ),
                ],
              ),
            );
            final source = img.Image(width: 320, height: 360);
            img.fill(source, color: img.ColorRgb8(216, 225, 230));
            img.drawRect(
              source,
              x1: 12,
              y1: 12,
              x2: 307,
              y2: 347,
              color: img.ColorRgb8(130, 151, 166),
              thickness: 2,
            );
            final imported = await h.media.importImage(
              Uint8List.fromList(img.encodePng(source)),
              'locked44.png',
            );
            await h.media.loadImage(imported.assetId!);
            return (h, imported);
          }))!;
          final (h, imported) = prepared;
          final background = imported.copyWith(
            id: 'background',
            position: const Offset(10, 10),
            width: 320,
            height: 360,
            locked: true,
          );
          final foreground = NoteObject(
            id: 'foreground',
            type: ObjectType.text,
            position: const Offset(90, 100),
            width: 130,
            height: 36,
            text: '前景文字',
            fontFamily: 'Locked44NotoSansSC',
            fontSize: 20,
            color: 0xff243346,
          );
          h.editor.addObjects([background, foreground], select: false);
          final baselineUndo = h.editor.undoCount;
          await h.pump(
            tester,
            size: size,
            safePadding: narrow
                ? const EdgeInsets.only(top: 32, bottom: 24)
                : EdgeInsets.zero,
            textScale: narrow ? 1.8 : 1,
            brightness: theme == PaperTheme.dark
                ? Brightness.dark
                : Brightness.light,
            settings: {'objectSnap': false},
          );
          await tester.pump();
          final origin = tester.getTopLeft(find.byKey(h.key));
          Offset screen(Offset local) =>
              origin + h.viewport.documentToScreen(local);
          await tester.tapAt(screen(const Offset(45, 55)));
          await tester.pump();
          expect(h.editor.selection, {'background'});
          await _saveSelectionRender(
            tester,
            h,
            '$variant-tapped',
            directory: 'artifacts/reports/verification/locked44',
          );
          // Start inside the selected image, outside the foreground text.
          await _draw(
            tester,
            [
              const Offset(70, 80),
              const Offset(240, 80),
              const Offset(240, 150),
              const Offset(70, 150),
              const Offset(70, 80),
            ].map(screen).toList(),
            kind: PointerDeviceKind.touch,
          );
          expect(h.editor.selection, {'foreground'});
          expect(h.editor.selectionBounds!.width, lessThan(180));
          expect(h.editor.selectionBounds!.height, lessThan(70));
          await _saveSelectionRender(
            tester,
            h,
            '$variant-lasso',
            directory: 'artifacts/reports/verification/locked44',
          );
          // At 50% the two vertical resize targets overlap the whole line.
          final zoomOut = narrow && theme == PaperTheme.dark;
          if (zoomOut) {
            h.viewport.setTransform(scale: .5);
            await tester.pump();
          }
          await _draw(
            tester,
            [
              const Offset(150, 120),
              const Offset(180, 140),
            ].map(screen).toList(),
            kind: PointerDeviceKind.touch,
          );
          NoteObject textBox() =>
              h.editor.page.objects.singleWhere((o) => o.id == 'foreground');
          expect(
            textBox().position,
            foreground.position + const Offset(30, 20),
          );
          expect(textBox().width, foreground.width);
          expect(textBox().height, foreground.height);
          expect(h.editor.page.objects.first.toJson(), background.toJson());
          expect(h.editor.hasTransaction, isFalse);
          if (zoomOut) {
            expect(h.viewport.scale, .5);
            await _saveSelectionRender(
              tester,
              h,
              '$variant-moved-half',
              directory: 'artifacts/reports/verification/locked44',
            );
            h.viewport.setTransform(scale: 1);
            await tester.pump();
          }
          if (!narrow && theme == PaperTheme.light) {
            final moved = textBox();
            final bottom = moved.center + Offset(0, moved.height / 2);
            await _draw(
              tester,
              [bottom, bottom + const Offset(0, 20)].map(screen).toList(),
              kind: PointerDeviceKind.touch,
            );
            expect(textBox().height, moved.height + 20);
            expect(textBox().position, moved.position);
            h.editor.undo();
          }
          h.editor.undo();
          expect(h.editor.undoCount, baselineUndo);
          await tester.pump();
          await tester.tapAt(screen(const Offset(45, 55)));
          await tester.pump();
          expect(h.editor.selection, {'background'});
          final beforeInk = await h.pixel(
            tester,
            h.viewport.documentToScreen(const Offset(100, 240)),
          );
          await _draw(
            tester,
            [
              const Offset(60, 240),
              const Offset(140, 240),
            ].map(screen).toList(),
          );
          expect(h.editor.page.objects, hasLength(3));
          final ink = h.editor.page.objects.last;
          expect(ink.type, ObjectType.ink);
          expect(
            objectToPage(ink, ink.points.first.offset),
            const Offset(60, 240),
          );
          expect(h.editor.page.objects.first.toJson(), background.toJson());
          expect(
            await h.pixel(
              tester,
              h.viewport.documentToScreen(const Offset(100, 240)),
            ),
            isNot(beforeInk),
          );
          expect(h.editor.undoCount, baselineUndo + 1);
          expect(h.editor.hasTransaction, isFalse);
          await _saveSelectionRender(
            tester,
            h,
            '$variant-first-ink',
            directory: 'artifacts/reports/verification/locked44',
          );
          h.editor.undo();
          await tester.pump();
          expect(h.editor.page.objects.map((o) => o.toJson()).toList(), [
            background.toJson(),
            foreground.toJson(),
          ]);
          expect(h.coordinator.fingerState, FingerState.idle);
          expect(tester.takeException(), isNull);
          h.key.currentState?.cancel();
          await tester.pumpWidget(const SizedBox());
          await tester.runAsync(() async {
            h.coordinator.dispose();
            h.viewport.dispose();
            h.editor.dispose();
            h.media.dispose();
            await h.repository.close();
          });
        },
      );
    }
  }

  for (final device in [PointerDeviceKind.touch, PointerDeviceKind.stylus]) {
    for (final tool in [InputTool.pen, InputTool.eraser]) {
      testWidgets(
        'locked selection admits first $device $tool and preserves locked object',
        (tester) async {
          final locked = _rectangle(locked: true);
          final underneath = createInkStroke([
            const InkPoint(100, 150),
            const InkPoint(200, 150),
          ], const BrushPreset()).copyWith(id: 'underneath');
          final notebook = _withObject(locked);
          final h = await _CanvasHarness.create(
            notebook: notebook.copyWith(
              pages: [
                notebook.pages.single.copyWith(objects: [underneath, locked]),
              ],
            ),
            fingerTool: tool,
          );
          await h.pump(tester, settings: {'eraserMode': 'whole'});
          h.coordinator.selectPencilTool(tool);
          h.editor.selectIds(['rectangle']);
          await tester.pump();
          final gesture = await tester.startGesture(
            const Offset(150, 150),
            kind: device,
            pointer: 71,
          );
          await gesture.moveTo(
            const Offset(180, 160),
            timeStamp: const Duration(milliseconds: 60),
          );
          await gesture.up(timeStamp: const Duration(milliseconds: 90));
          expect(
            h.editor.page.objects
                .singleWhere((o) => o.id == locked.id)
                .toJson(),
            locked.toJson(),
          );
          if (tool == InputTool.pen) {
            expect(h.editor.page.objects, hasLength(3));
            expect(h.editor.page.objects.last.type, ObjectType.ink);
            expect(h.editor.page.objects.first.toJson(), underneath.toJson());
          } else {
            expect(h.editor.page.objects, [locked]);
          }
          expect(h.editor.undoCount, 1);
          h.editor.undo();
          expect(h.editor.page.objects.map((o) => o.toJson()).toList(), [
            underneath.toJson(),
            locked.toJson(),
          ]);
          expect(h.editor.hasTransaction, isFalse);
          expect(h.coordinator.fingerState, FingerState.idle);
          expect(h.coordinator.fingerTool, tool);
          expect(h.coordinator.pencilTool, tool);
          await h.close(tester);
        },
      );
    }

    testWidgets(
      'eraser restores after selected move and erases outside selection: $device',
      (tester) async {
        final selected = _rectangle();
        final outside = createInkStroke([
          const InkPoint(290, 310),
          const InkPoint(330, 310),
        ], const BrushPreset()).copyWith(id: 'outside');
        final notebook = _withObject(selected);
        final h = await _CanvasHarness.create(
          notebook: notebook.copyWith(
            pages: [
              notebook.pages.single.copyWith(objects: [selected, outside]),
            ],
          ),
          fingerTool: InputTool.eraser,
        );
        await h.pump(
          tester,
          settings: {'eraserMode': 'whole', 'objectSnap': false},
        );
        h.coordinator.selectPencilTool(InputTool.eraser);
        h.editor.selectIds(['rectangle']);
        await tester.pump();
        final move = await tester.startGesture(
          const Offset(150, 150),
          kind: device,
          pointer: 72,
        );
        await move.moveTo(
          const Offset(170, 150),
          timeStamp: const Duration(milliseconds: 50),
        );
        await move.up(timeStamp: const Duration(milliseconds: 80));
        expect(h.editor.page.objects.length, 2);
        expect(h.editor.page.objects.first.position.dx, 120);
        expect(h.coordinator.pencilTool, InputTool.eraser);
        expect(h.coordinator.fingerTool, InputTool.eraser);
        final erase = await tester.startGesture(
          const Offset(310, 310),
          kind: device,
          pointer: 73,
        );
        await erase.moveTo(
          const Offset(315, 310),
          timeStamp: const Duration(milliseconds: 150),
        );
        await erase.up(timeStamp: const Duration(milliseconds: 180));
        expect(h.editor.page.objects.map((o) => o.id).toList(), ['rectangle']);
        expect(h.editor.undoCount, 2);
        h.editor.undo();
        expect(h.editor.page.objects.any((o) => o.id == 'outside'), isTrue);
        await h.close(tester);
      },
    );
  }

  testWidgets(
    'temporary Pencil eraser erases inside a selection and restores after 400 ms',
    (tester) async {
      final frame = _rectangle();
      final ink = createInkStroke([
        const InkPoint(130, 150),
        const InkPoint(180, 150),
      ], const BrushPreset()).copyWith(id: 'underneath');
      final notebook = _withObject(frame);
      final h = await _CanvasHarness.create(
        notebook: notebook.copyWith(
          pages: [
            notebook.pages.single.copyWith(objects: [frame, ink]),
          ],
        ),
      );
      await h.pump(tester, settings: {'eraserMode': 'whole'});
      h.coordinator.selectPencilTool(InputTool.lasso);
      h.editor.selectIds([frame.id]);
      final switches = <InputTool>[];
      h.coordinator.temporaryEraser.onDoubleTapSwitch = switches.add;
      h.coordinator.pencilDoubleTap();
      await tester.pump();
      final erase = await tester.startGesture(
        const Offset(150, 150),
        kind: PointerDeviceKind.stylus,
      );
      await erase.moveTo(
        const Offset(175, 150),
        timeStamp: const Duration(milliseconds: 50),
      );
      expect(h.coordinator.pencilTool, InputTool.eraser);
      await erase.up(timeStamp: const Duration(milliseconds: 90));
      expect(h.editor.page.objects.map((o) => o.toJson()), [frame.toJson()]);
      expect(h.coordinator.pencilTool, InputTool.eraser);
      await tester.pump(const Duration(milliseconds: 399));
      expect(h.coordinator.pencilTool, InputTool.eraser);
      await tester.pump(const Duration(milliseconds: 1));
      expect(h.coordinator.pencilTool, InputTool.lasso);
      expect(switches, [InputTool.eraser, InputTool.lasso]);
      expect(h.editor.undoCount, 1);
      h.editor.undo();
      expect(h.editor.page.objects.map((o) => o.id), [frame.id, ink.id]);
      await h.close(tester);
    },
  );

  testWidgets(
    'Pencil double tap during selection drag arms one erase without changing the drag',
    (tester) async {
      final frame = _rectangle();
      final h = await _CanvasHarness.create(notebook: _withObject(frame));
      await h.pump(tester, settings: {'objectSnap': false});
      h.coordinator.selectPencilTool(InputTool.lasso);
      h.editor.selectIds([frame.id]);
      await tester.pump();
      final move = await tester.startGesture(
        const Offset(150, 150),
        kind: PointerDeviceKind.stylus,
      );
      h.coordinator.pencilDoubleTap();
      await move.moveTo(
        const Offset(170, 150),
        timeStamp: const Duration(milliseconds: 50),
      );
      await move.up(timeStamp: const Duration(milliseconds: 90));
      expect(h.editor.page.objects.single.position.dx, 120);
      expect(h.coordinator.pencilTool, InputTool.eraser);
      final erase = await tester.startGesture(
        const Offset(300, 300),
        kind: PointerDeviceKind.stylus,
      );
      await erase.up(timeStamp: const Duration(milliseconds: 150));
      expect(h.coordinator.pencilTool, InputTool.eraser);
      await tester.pump(const Duration(milliseconds: 600));
      expect(h.coordinator.pencilTool, InputTool.lasso);
      await h.close(tester);
    },
  );

  testWidgets(
    'Pencil takeover cancels finger scale and moves selection without ink',
    (tester) async {
      final h = await _CanvasHarness.create(
        notebook: _withObject(_rectangle()),
        fingerTool: InputTool.eraser,
      );
      await h.pump(tester, settings: {'objectSnap': false});
      h.editor.selectAll();
      await tester.pump();
      final finger = await tester.startGesture(
        h.editor.selectionBounds!.bottomRight,
        pointer: 63,
      );
      await finger.moveTo(
        const Offset(230, 230),
        timeStamp: const Duration(milliseconds: 40),
      );
      expect(h.editor.page.objects.single.scaleX, greaterThan(1));
      final pencil = await tester.startGesture(
        const Offset(150, 150),
        kind: PointerDeviceKind.stylus,
        pointer: 64,
      );
      await pencil.moveTo(
        const Offset(175, 150),
        timeStamp: const Duration(milliseconds: 80),
      );
      await finger.moveTo(
        const Offset(350, 350),
        timeStamp: const Duration(milliseconds: 90),
      );
      await finger.up(timeStamp: const Duration(milliseconds: 100));
      await pencil.up(timeStamp: const Duration(milliseconds: 120));
      expect(h.editor.page.objects.length, 1);
      expect(h.editor.page.objects.single.scaleX, 1);
      expect(h.editor.page.objects.single.position.dx, 125);
      expect(h.editor.undoCount, 1);
      expect(h.coordinator.fingerTool, InputTool.eraser);
      expect(h.coordinator.pencilTool, InputTool.pen);
      await h.close(tester);
    },
  );

  testWidgets(
    'second finger takes over a scale handle and restored lasso does not cancel navigation',
    (tester) async {
      final h = await _CanvasHarness.create(
        notebook: _withObject(_rectangle()),
      );
      await h.pump(tester);
      h.editor.selectAll();
      await tester.pump();
      final corner = h.editor.selectionBounds!.bottomRight;
      final first = await tester.startGesture(corner, pointer: 1);
      await first.moveTo(
        corner + const Offset(35, 35),
        timeStamp: const Duration(milliseconds: 40),
      );
      expect(h.editor.page.objects.single.scaleX, greaterThan(1));
      final second = await tester.createGesture(pointer: 2);
      await second.down(
        const Offset(330, 250),
        timeStamp: const Duration(milliseconds: 50),
      );
      await tester.pump();
      expect(h.editor.page.objects.single.scaleX, 1);
      expect(h.coordinator.fingerTool, InputTool.lasso);
      final translation = h.viewport.translation;
      await first.moveTo(
        corner + const Offset(55, 65),
        timeStamp: const Duration(milliseconds: 90),
      );
      await second.moveTo(
        const Offset(360, 275),
        timeStamp: const Duration(milliseconds: 110),
      );
      await tester.pump();
      expect(h.viewport.translation, isNot(translation));
      expect(h.coordinator.fingerState, FingerState.navigating);
      await first.up(timeStamp: const Duration(milliseconds: 150));
      await second.up(timeStamp: const Duration(milliseconds: 160));
      expect(h.editor.undoCount, 0);
      expect(h.editor.page.objects.single.scaleX, 1);
      await h.close(tester);
    },
  );

  testWidgets(
    'locked selection cannot be dragged by handles and move tool pans instead',
    (tester) async {
      final original = _rectangle(locked: true);
      final h = await _CanvasHarness.create(
        notebook: _withObject(original),
        fingerTool: InputTool.move,
      );
      await h.pump(tester);
      h.editor.selectAll();
      await tester.pump();
      final first = await tester.startGesture(
        const Offset(200, 200),
        pointer: 1,
      );
      await first.moveTo(
        const Offset(245, 225),
        timeStamp: const Duration(milliseconds: 40),
      );
      await first.up(timeStamp: const Duration(milliseconds: 80));
      expect(h.editor.page.objects.single, original);
      expect(h.editor.undoCount, 0);
      expect(h.viewport.translation, const Offset(45, 25));
      await h.close(tester);
    },
  );

  for (final kind in [PointerDeviceKind.touch, PointerDeviceKind.stylus]) {
    testWidgets('hold previews before release and restores raw ink: $kind', (
      tester,
    ) async {
      final h = await _CanvasHarness.create(fingerTool: InputTool.pen);
      await h.pump(tester); // Default enabled, no explicit setting needed.
      dynamic overlay() => tester
          .widgetList<CustomPaint>(find.byType(CustomPaint))
          .map((w) => w.painter)
          .firstWhere((p) => p.runtimeType.toString() == '_OverlayPainter');
      final input = await tester.startGesture(
        const Offset(80, 180),
        pointer: 10,
        kind: kind,
      );
      await input.moveTo(
        const Offset(240, 180),
        timeStamp: const Duration(milliseconds: 50),
      );
      await tester.pump(const Duration(milliseconds: 399));
      expect(overlay().preview.shape, isNull);
      await tester.pump(const Duration(milliseconds: 1));
      expect(overlay().preview.shape, isNotNull);
      expect(h.editor.page.objects, isEmpty); // Preview does not persist early.
      await input.up(timeStamp: const Duration(milliseconds: 460));
      expect(h.editor.page.objects.single.type, ObjectType.shape);
      h.editor.undo();
      expect(h.editor.page.objects.single.type, ObjectType.ink);
      h.editor.redo();
      expect(h.editor.page.objects.single.type, ObjectType.shape);
      // A following stroke is accepted immediately.
      final next = await tester.startGesture(
        const Offset(90, 220),
        pointer: 11,
        kind: kind,
      );
      await next.moveTo(
        const Offset(220, 220),
        timeStamp: const Duration(milliseconds: 500),
      );
      await next.up(timeStamp: const Duration(milliseconds: 510));
      expect(h.editor.page.objects.length, 2);
      await h.close(tester);
    });
  }

  testWidgets('hold preview resets on movement and cancels on multitouch', (
    tester,
  ) async {
    final h = await _CanvasHarness.create(fingerTool: InputTool.pen);
    await h.pump(tester);
    dynamic overlay() => tester
        .widgetList<CustomPaint>(find.byType(CustomPaint))
        .map((w) => w.painter)
        .firstWhere((p) => p.runtimeType.toString() == '_OverlayPainter');
    final input = await tester.startGesture(const Offset(80, 180), pointer: 1);
    await input.moveTo(
      const Offset(240, 180),
      timeStamp: const Duration(milliseconds: 50),
    );
    await tester.pump(const Duration(milliseconds: 400));
    expect(overlay().preview.shape, isNotNull);
    await input.moveTo(
      const Offset(270, 180),
      timeStamp: const Duration(milliseconds: 460),
    );
    expect(overlay().preview.shape, isNull);
    await tester.pump(const Duration(milliseconds: 400));
    expect(overlay().preview.shape, isNotNull);
    final second = await tester.startGesture(
      const Offset(200, 220),
      pointer: 2,
    );
    expect(overlay().preview.shape, isNull);
    await tester.pump(const Duration(milliseconds: 500));
    expect(overlay().preview.shape, isNull);
    await input.up();
    await second.up();
    expect(h.editor.page.objects, isEmpty);
    await h.close(tester);
  });

  testWidgets(
    'hold tolerance is screen-space at zoom and jitter does not reset',
    (tester) async {
      final h = await _CanvasHarness.create();
      await h.pump(tester);
      h.viewport.setTransform(scale: 2);
      dynamic overlay() => tester
          .widgetList<CustomPaint>(find.byType(CustomPaint))
          .map((w) => w.painter)
          .firstWhere((p) => p.runtimeType.toString() == '_OverlayPainter');
      final input = await tester.startGesture(
        const Offset(80, 180),
        pointer: 10,
        kind: PointerDeviceKind.stylus,
      );
      await input.moveTo(
        const Offset(240, 180),
        timeStamp: const Duration(milliseconds: 50),
      );
      await tester.pump(const Duration(milliseconds: 300));
      await input.moveTo(
        const Offset(259, 180),
        timeStamp: const Duration(milliseconds: 350),
      );
      await tester.pump(const Duration(milliseconds: 100));
      expect(overlay().preview.shape, isNotNull);
      await input.moveTo(
        const Offset(260, 180),
        timeStamp: const Duration(milliseconds: 450),
      );
      expect(overlay().preview.shape, isNotNull);
      await input.moveTo(
        const Offset(261, 180),
        timeStamp: const Duration(milliseconds: 460),
      );
      expect(overlay().preview.shape, isNull);
      await tester.pump(const Duration(milliseconds: 399));
      expect(overlay().preview.shape, isNull);
      await tester.pump(const Duration(milliseconds: 1));
      expect(overlay().preview.shape, isNotNull);
      await input.cancel();
      await tester.pump(const Duration(milliseconds: 500));
      expect(overlay().preview.shape, isNull);
      expect(h.editor.page.objects, isEmpty);
      await h.close(tester);
    },
  );

  testWidgets('disabled hold leaves raw ink even after pause', (tester) async {
    final h = await _CanvasHarness.create();
    await h.pump(tester, settings: {'shapeAssist': false});
    await _draw(tester, const [Offset(80, 180), Offset(240, 180)], holdMs: 500);
    expect(h.editor.page.objects.single.type, ObjectType.ink);
    await h.close(tester);
  });

  testWidgets(
    'stationary 400 ms hold shapes a line, quick release preserves ink',
    (tester) async {
      final h = await _CanvasHarness.create();
      await h.pump(
        tester,
        settings: {'shapeAssist': true},
        brush: const BrushPreset(color: 0xff123456, width: 4, opacity: 0.6),
      );
      await _draw(tester, const [
        Offset(80, 180),
        Offset(240, 180),
      ], holdMs: 500);
      expect(h.editor.page.objects.single.type, ObjectType.shape);
      expect(h.editor.page.objects.single.shape, ShapeKind.line);
      expect(h.editor.page.objects.single.color, 0xff123456);
      expect(h.editor.page.objects.single.opacity, 0.6);
      await _draw(tester, const [
        Offset(80, 230),
        Offset(240, 230),
      ], pointer: 11);
      expect(h.editor.page.objects.last.type, ObjectType.ink);
      await h.close(tester);
    },
  );

  testWidgets(
    'page switch cancels in-flight Pencil samples before they can enter another page',
    (tester) async {
      final note = Notebook(
        id: 'n',
        title: '跨页',
        pages: [
          NotePage(id: 'a', width: 400, height: 400),
          NotePage(id: 'b', width: 400, height: 400),
        ],
      );
      final h = await _CanvasHarness.create(notebook: note);
      await h.pump(tester);
      final pencil = await tester.startGesture(
        const Offset(80, 80),
        pointer: 10,
        kind: PointerDeviceKind.stylus,
      );
      await pencil.moveTo(
        const Offset(200, 150),
        timeStamp: const Duration(milliseconds: 50),
      );
      h.editor.setPage(1);
      await tester.pump();
      await pencil.up(timeStamp: const Duration(milliseconds: 100));
      expect(h.editor.notebook.pages.every((p) => p.objects.isEmpty), isTrue);
      expect(h.editor.undoCount, 0);
      expect(h.coordinator.isPencilDown, isFalse);
      await h.close(tester);
    },
  );

  testWidgets('rotated viewport input commits exact document geometry', (
    tester,
  ) async {
    final h = await _CanvasHarness.create();
    await h.pump(tester);
    h.viewport.setTransform(
      scale: 1.4,
      rotation: 0.35,
      translation: const Offset(120, 35),
    );
    await tester.pump();
    const start = Offset(80, 90), end = Offset(160, 130);
    await _draw(tester, [
      h.viewport.documentToScreen(start),
      h.viewport.documentToScreen(end),
    ]);
    final stroke = h.editor.page.objects.single;
    expect(
      (objectToPage(stroke, stroke.points.first.offset) - start).distance,
      lessThan(1e-8),
    );
    expect(
      (objectToPage(stroke, stroke.points.last.offset) - end).distance,
      lessThan(1e-8),
    );
    expect(h.editor.undoCount, 1);
    await h.close(tester);
  });

  testWidgets('mid-stroke toolbar brush change applies to next stroke only', (
    tester,
  ) async {
    final h = await _CanvasHarness.create();
    await h.pump(tester, brush: const BrushPreset(color: 0xff113355, width: 2));
    final pencil = await tester.startGesture(
      const Offset(80, 80),
      pointer: 10,
      kind: PointerDeviceKind.stylus,
    );
    await pencil.moveTo(
      const Offset(180, 80),
      timeStamp: const Duration(milliseconds: 40),
    );
    await h.pump(
      tester,
      brush: const BrushPreset(color: 0xffff0000, width: 10),
      resetViewport: false,
    );
    await pencil.up(timeStamp: const Duration(milliseconds: 80));
    expect(h.editor.page.objects.single.color, 0xff113355);
    expect(h.editor.page.objects.single.strokeWidth, 2);
    await _draw(tester, const [Offset(80, 120), Offset(180, 120)], pointer: 11);
    expect(h.editor.page.objects.last.color, 0xffff0000);
    await h.close(tester);
  });

  testWidgets(
    'highlighter preview and committed render have equal crossing color',
    (tester) async {
      final h = await _CanvasHarness.create();
      await h.pump(
        tester,
        brush: const BrushPreset(
          kind: BrushKind.highlighter,
          color: 0xffffcc00,
          width: 12,
        ),
      );
      final pencil = await tester.startGesture(
        const Offset(80, 220),
        pointer: 10,
        kind: PointerDeviceKind.stylus,
      );
      await pencil.moveTo(
        const Offset(200, 220),
        timeStamp: const Duration(milliseconds: 40),
      );
      await pencil.moveTo(
        const Offset(140, 220),
        timeStamp: const Duration(milliseconds: 80),
      );
      await pencil.moveTo(
        const Offset(140, 180),
        timeStamp: const Duration(milliseconds: 120),
      );
      await pencil.moveTo(
        const Offset(140, 260),
        timeStamp: const Duration(milliseconds: 160),
      );
      await tester.pump();
      final crossing = await h.pixel(tester, const Offset(140, 220));
      final straight = await h.pixel(tester, const Offset(100, 220));
      expect(crossing, straight);
      await pencil.up(timeStamp: const Duration(milliseconds: 180));
      await tester.pump();
      final committed = await h.pixel(tester, const Offset(140, 220));
      for (var i = 0; i < 4; i++) {
        expect(committed[i], closeTo(crossing[i], 1));
      }
      await h.close(tester);
    },
  );

  testWidgets(
    'fine writing focuses its own viewport while storing document coordinates',
    (tester) async {
      final h = await _CanvasHarness.create();
      await h.pump(tester, focusDocument: const Offset(200, 200));
      expect(h.viewport.scale, 2.5);
      expect(
        h.viewport.documentToScreen(const Offset(200, 200)),
        const Offset(300, 250),
      );
      await _draw(tester, const [Offset(280, 250), Offset(340, 250)]);
      final stroke = h.editor.page.objects.single;
      expect(
        objectToPage(stroke, stroke.points.first.offset),
        const Offset(192, 200),
      );
      expect(
        objectToPage(stroke, stroke.points.last.offset),
        const Offset(216, 200),
      );
      await h.close(tester);
    },
  );

  testWidgets(
    'second-page drawing stores local points without moving viewport',
    (tester) async {
      final h = await _CanvasHarness.create(
        notebook: Notebook(
          id: 'n',
          title: '连续',
          pages: [
            NotePage(id: 'a', width: 400, height: 400),
            NotePage(id: 'b', width: 400, height: 400),
          ],
        ),
      );
      await h.pump(tester);
      await _draw(tester, const [Offset(80, 440), Offset(240, 470)]);
      expect(h.editor.pageIndex, 1);
      expect(h.editor.notebook.pages.first.objects, isEmpty);
      final stroke = h.editor.notebook.pages[1].objects.single;
      expect(
        objectToPage(stroke, stroke.points.first.offset),
        const Offset(80, 16),
      );
      expect(
        objectToPage(stroke, stroke.points.last.offset),
        const Offset(240, 46),
      );
      expect(h.viewport.translation, Offset.zero);
      expect(
        h.key.currentState!.screenToPage(const Offset(100, 450)),
        const Offset(100, 26),
      );
      await h.close(tester);
    },
  );

  testWidgets('a cross-page gesture clips gaps and undoes as one command', (
    tester,
  ) async {
    final h = await _CanvasHarness.create(
      notebook: Notebook(
        id: 'n',
        title: '连续',
        pages: [
          NotePage(id: 'a', width: 400, height: 400),
          NotePage(id: 'b', width: 400, height: 400),
        ],
      ),
    );
    await h.pump(tester);
    await _draw(tester, const [Offset(100, 380), Offset(100, 470)]);
    expect(h.editor.notebook.pages.every((p) => p.objects.length == 1), isTrue);
    final first = h.editor.notebook.pages[0].objects.single;
    final second = h.editor.notebook.pages[1].objects.single;
    expect(
      objectToPage(first, first.points.last.offset),
      const Offset(100, 400),
    );
    expect(
      objectToPage(second, second.points.first.offset),
      const Offset(100, 0),
    );
    expect(h.editor.undoCount, 1);
    h.editor.undo();
    expect(h.editor.notebook.pages.every((p) => p.objects.isEmpty), isTrue);
    await h.close(tester);
  });

  testWidgets(
    'paper gap rejects pen marks and ordinary wheel scroll keeps scale',
    (tester) async {
      final h = await _CanvasHarness.create(
        notebook: Notebook(
          id: 'n',
          title: '连续',
          pages: [
            NotePage(id: 'a', width: 400, height: 400),
            NotePage(id: 'b', width: 400, height: 400),
          ],
        ),
      );
      await h.pump(tester);
      await _draw(tester, const [Offset(80, 412), Offset(240, 412)]);
      expect(h.editor.notebook.pages.every((p) => p.objects.isEmpty), isTrue);
      expect(h.editor.undoCount, 0);
      await tester.sendEventToBinding(
        const PointerScrollEvent(
          position: Offset(250, 250),
          scrollDelta: Offset(0, 120),
        ),
      );
      await tester.pump();
      expect(h.viewport.scale, 1);
      expect(h.viewport.translation, const Offset(0, -120));
      await h.close(tester);
    },
  );

  testWidgets(
    'cross-page erase commits once and a second finger rolls it back',
    (tester) async {
      final h = await _CanvasHarness.create(
        notebook: Notebook(
          id: 'n',
          title: '连续擦除',
          pages: [
            NotePage(id: 'a', width: 400, height: 400),
            NotePage(id: 'b', width: 400, height: 400),
          ],
        ),
        fingerTool: InputTool.eraser,
      );
      await h.pump(tester, settings: {'eraserMode': 'whole'});
      await _draw(tester, const [Offset(100, 380), Offset(100, 470)]);
      final original = h.editor.notebook;
      final finger = await tester.startGesture(
        const Offset(100, 380),
        pointer: 1,
      );
      await finger.moveTo(
        const Offset(100, 470),
        timeStamp: const Duration(milliseconds: 40),
      );
      expect(h.editor.notebook.pages.every((p) => p.objects.isEmpty), isTrue);
      final second = await tester.startGesture(
        const Offset(300, 350),
        pointer: 2,
      );
      expect(h.editor.notebook, same(original));
      await finger.up(timeStamp: const Duration(milliseconds: 70));
      await second.up(timeStamp: const Duration(milliseconds: 80));
      expect(h.editor.undoCount, 1);
      await _draw(
        tester,
        const [Offset(100, 380), Offset(100, 470)],
        kind: PointerDeviceKind.touch,
        pointer: 3,
      );
      expect(h.editor.notebook.pages.every((p) => p.objects.isEmpty), isTrue);
      expect(h.editor.undoCount, 2);
      h.editor.undo();
      expect(h.editor.notebook, same(original));
      await h.close(tester);
    },
  );

  testWidgets('second page input keeps coordinates through rotated zoom', (
    tester,
  ) async {
    final h = await _CanvasHarness.create(
      notebook: Notebook(
        id: 'n',
        title: '旋转连续',
        pages: [
          NotePage(id: 'a', width: 250, height: 150),
          NotePage(id: 'b', width: 400, height: 200),
        ],
      ),
    );
    await h.pump(tester);
    h.viewport.setTransform(
      scale: 1.2,
      rotation: .18,
      translation: const Offset(80, 0),
    );
    await tester.pump();
    await _draw(tester, [
      h.viewport.documentToScreen(const Offset(60, 200)),
      h.viewport.documentToScreen(const Offset(180, 240)),
    ]);
    final stroke = h.editor.notebook.pages[1].objects.single;
    expect(
      (objectToPage(stroke, stroke.points.first.offset) - const Offset(60, 26))
          .distance,
      lessThan(1e-8),
    );
    expect(
      (objectToPage(stroke, stroke.points.last.offset) - const Offset(180, 66))
          .distance,
      lessThan(1e-8),
    );
    expect(h.editor.notebook.pages.first.objects, isEmpty);
    await h.close(tester);
  });

  testWidgets(
    'drag inside selected rectangle whitespace moves selected objects',
    (tester) async {
      final left = _rectangle().copyWith(
        id: 'left',
        position: const Offset(80, 100),
        width: 30,
      );
      final right = _rectangle().copyWith(
        id: 'right',
        position: const Offset(240, 100),
        width: 30,
      );
      final h = await _CanvasHarness.create(
        notebook: Notebook(
          id: 'n',
          title: '选区',
          pages: [
            NotePage(id: 'a', width: 400, height: 400, objects: [left, right]),
          ],
        ),
      );
      await h.pump(tester, settings: {'objectSnap': false});
      h.editor.selectAll();
      await tester.pump();
      final before = h.viewport.snapshot;
      expect(h.editor.selectedHit(const Offset(180, 150)), isTrue);
      await _draw(
        tester,
        const [Offset(180, 150), Offset(215, 175)],
        kind: PointerDeviceKind.touch,
        pointer: 1,
      );
      expect(h.editor.page.objects[0].position, const Offset(115, 125));
      expect(h.editor.page.objects[1].position, const Offset(275, 125));
      expect(h.viewport.translation, before.translation);
      expect(h.viewport.scale, before.scale);
      expect(h.editor.undoCount, 1);
      await h.close(tester);
    },
  );

  testWidgets('selection and viewport resize preserve zoom and rotation', (
    tester,
  ) async {
    final h = await _CanvasHarness.create(notebook: _withObject(_rectangle()));
    await h.pump(tester);
    h.viewport.setTransform(
      scale: 1.8,
      rotation: .25,
      translation: const Offset(20, 30),
    );
    h.editor.selectAll();
    await tester.pump();
    expect(h.viewport.scale, 1.8);
    expect(h.viewport.rotation, .25);
    expect(h.viewport.translation, const Offset(20, 30));
    await h.pump(tester, resetViewport: false, size: const Size(500, 400));
    expect(h.viewport.scale, 1.8);
    expect(h.viewport.rotation, .25);
    expect(h.viewport.translation, const Offset(-30, -20));
    await h.close(tester);
  });

  testWidgets('cross-page preview rebuilds after page geometry changes', (
    tester,
  ) async {
    final h = await _CanvasHarness.create(
      notebook: Notebook(
        id: 'resize-preview',
        title: 'resize',
        pages: [
          NotePage(id: 'a', width: 400, height: 400),
          NotePage(id: 'b', width: 400, height: 400),
        ],
      ),
    );
    await h.pump(
      tester,
      brush: const BrushPreset(kind: BrushKind.pencil, width: 10),
    );
    final pen = await tester.startGesture(
      const Offset(80, 375),
      pointer: 10,
      kind: PointerDeviceKind.stylus,
    );
    await pen.moveTo(
      const Offset(140, 440),
      timeStamp: const Duration(milliseconds: 40),
    );
    await tester.pump();
    h.editor.resizePage(400, 360);
    await tester.pump();
    final before = await _captureCanvas(tester, h);
    await pen.up(timeStamp: const Duration(milliseconds: 50));
    await tester.pump();
    final after = await _captureCanvas(tester, h);
    _expectSameInk(before, after);
    expect(h.editor.notebook.pages[1].objects, hasLength(1));
    await _waitForPaper(tester);
    final committed = await _captureCanvas(tester, h);
    // A page identity/offset change while a second preview is active cancels
    // that preview. Returning to the original page must not resurrect it.
    final next = await tester.startGesture(
      const Offset(220, 330),
      pointer: 11,
      kind: PointerDeviceKind.stylus,
    );
    await next.moveTo(
      const Offset(280, 430),
      timeStamp: const Duration(milliseconds: 100),
    );
    await tester.pump();
    final objectCount = h.editor.notebook.pages.expand((p) => p.objects).length;
    h.editor.setPage(1);
    await tester.pumpAndSettle();
    await next.up();
    h.editor.setPage(0);
    await tester.pumpAndSettle();
    h.viewport.setTransform(scale: 1, rotation: 0, translation: Offset.zero);
    await tester.pump();
    expect(
      h.editor.notebook.pages.expand((p) => p.objects).length,
      objectCount,
    );
    await _waitForPaper(tester);
    final returned = await _captureCanvas(tester, h);
    _expectSameInk(committed, returned);
    await h.close(tester);
  });

  testWidgets('cross-page cache clears before a new brush gesture', (
    tester,
  ) async {
    final h = await _CanvasHarness.create(
      notebook: Notebook(
        id: 'brush-preview',
        title: 'brush',
        pages: [
          NotePage(id: 'a', width: 400, height: 400),
          NotePage(id: 'b', width: 400, height: 400),
        ],
      ),
    );
    await h.pump(
      tester,
      brush: const BrushPreset(
        kind: BrushKind.pencil,
        color: 0xffcc2200,
        width: 12,
      ),
    );
    final first = await tester.startGesture(
      const Offset(70, 375),
      pointer: 10,
      kind: PointerDeviceKind.stylus,
    );
    await first.moveTo(
      const Offset(120, 460),
      timeStamp: const Duration(milliseconds: 40),
    );
    await tester.pump();
    await first.up(timeStamp: const Duration(milliseconds: 50));
    await tester.pump();
    await h.pump(
      tester,
      resetViewport: false,
      brush: const BrushPreset(
        kind: BrushKind.highlighter,
        color: 0xff2244dd,
        width: 18,
      ),
    );
    final second = await tester.startGesture(
      const Offset(220, 375),
      pointer: 11,
      kind: PointerDeviceKind.stylus,
    );
    await second.moveTo(
      const Offset(280, 460),
      timeStamp: const Duration(milliseconds: 100),
    );
    await tester.pump();
    final before = await _captureCanvas(tester, h);
    await second.up(timeStamp: const Duration(milliseconds: 110));
    await tester.pump();
    _expectSameInk(before, await _captureCanvas(tester, h));
    for (final page in h.editor.notebook.pages) {
      expect(page.objects.map((o) => o.brush), [
        BrushKind.pencil,
        BrushKind.highlighter,
      ]);
      expect(page.objects.map((o) => o.color), [0xffcc2200, 0xff2244dd]);
    }
    expect(tester.takeException(), isNull);
    await h.close(tester);
  });

  for (final (kind, crossPage) in const [
    (BrushKind.highlighter, true),
    (BrushKind.pencil, true),
    (BrushKind.pencil, false),
  ]) {
    testWidgets(
      '${kind.name} ${crossPage ? 'cross-page' : 'single-page'} preview matches committed fragment geometry',
      (tester) async {
        final h = await _CanvasHarness.create(
          notebook: Notebook(
            id: 'n',
            title: '跨页平滑',
            pages: [
              NotePage(id: 'a', width: 400, height: 400),
              NotePage(id: 'b', width: 400, height: 400),
            ],
          ),
        );
        await h.pump(
          tester,
          brush: BrushPreset(
            kind: kind,
            color: 0xffddaa44,
            width: 10,
            speedEnabled: false,
          ),
        );
        final shift = crossPage ? 0.0 : 190.0;
        final pen = await tester.startGesture(
          Offset(80, 375 - shift),
          pointer: 10,
          kind: PointerDeviceKind.stylus,
        );
        await pen.moveTo(
          Offset(140, 398 - shift),
          timeStamp: const Duration(milliseconds: 40),
        );
        await pen.moveTo(
          Offset(160, 440 - shift),
          timeStamp: const Duration(milliseconds: 80),
        );
        await pen.moveTo(
          Offset(240, 470 - shift),
          timeStamp: const Duration(milliseconds: 120),
        );
        await tester.pump();
        Future<List<int>> capture() async => (await tester.runAsync(() async {
          final boundary =
              h.captureKey.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary;
          final image = await boundary.toImage(pixelRatio: 1);
          final data = await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          );
          final pixels = List<int>.of(data!.buffer.asUint8List());
          image.dispose();
          return pixels;
        }))!;
        final preview = await capture();
        await pen.up(timeStamp: const Duration(milliseconds: 130));
        await tester.pump();
        final committed = await capture();
        var significantDifferences = 0;
        for (var i = 0; i < preview.length; i++) {
          if ((preview[i] - committed[i]).abs() > 2) {
            significantDifferences++;
            debugPrint(
              'cross-page pixel ${i ~/ 4 % 600},${i ~/ 2400} channel ${i % 4}: ${preview[i]} -> ${committed[i]}',
            );
          }
        }
        expect(significantDifferences, 0);
        expect(h.editor.notebook.pages.first.objects, hasLength(1));
        expect(
          h.editor.notebook.pages[1].objects,
          hasLength(crossPage ? 1 : 0),
        );
        await h.close(tester);
      },
    );
  }

  for (final locked in [false, true]) {
    testWidgets(
      'cross-page smart scribble ${locked ? 'preserves locked targets as ink' : 'erases atomically'}',
      (tester) async {
        final recognizer = ScribbleEraseRecognizer.fromJson(
          File('assets/models/model_config.json').readAsStringSync(),
        );
        final path = List.generate(
          15,
          (i) => Offset(i.isEven ? 80 : 220, 385 + i * 4.0),
        );
        expect(recognizer.classify(path, durationMs: 560).isErase, isTrue);
        NoteObject target(String id, double y) => createInkStroke(
          [InkPoint(140, y), InkPoint(150, y, time: 20)],
          const BrushPreset(width: 1, speedEnabled: false),
          id: id,
        ).copyWith(locked: locked);
        final originalA = target('target-a', 394);
        final originalB = target('target-b', 7);
        final h = await _CanvasHarness.create(
          notebook: Notebook(
            id: 'cross-scribble',
            title: '跨页涂划',
            pages: [
              NotePage(id: 'a', width: 400, height: 400, objects: [originalA]),
              NotePage(id: 'b', width: 400, height: 400, objects: [originalB]),
            ],
          ),
        );
        await h.pump(
          tester,
          recognizer: recognizer,
          settings: {'smartErase': true},
        );
        await _draw(tester, path);
        if (locked) {
          expect(h.editor.notebook.pages[0].objects, hasLength(2));
          expect(h.editor.notebook.pages[1].objects, hasLength(2));
          expect(h.editor.notebook.pages[0].objects.first, same(originalA));
          expect(h.editor.notebook.pages[1].objects.first, same(originalB));
        } else {
          expect(h.editor.notebook.pages[0].objects, isEmpty);
          expect(h.editor.notebook.pages[1].objects, isEmpty);
        }
        final fade = find.byWidgetPredicate(
          (w) => w is CustomPaint && w.painter is ScribbleFadePaint,
        );
        expect(fade, findsNWidgets(locked ? 0 : 2));
        expect(h.editor.undoCount, 1);
        h.editor.undo();
        await tester.pump();
        expect(fade, findsNothing);
        expect(h.editor.notebook.pages[0].objects, [originalA]);
        expect(h.editor.notebook.pages[1].objects, [originalB]);
        h.editor.redo();
        expect(h.editor.notebook.pages[0].objects.length, locked ? 2 : 0);
        expect(h.editor.notebook.pages[1].objects.length, locked ? 2 : 0);
        await h.close(tester);
      },
    );
  }

  Notebook rotationNotebook() => Notebook(
    id: 'rotation',
    title: '旋转分页',
    pages: [
      for (final id in ['a', 'b', 'c'])
        NotePage(id: id, width: 400, height: 400),
    ],
  );
  double pageOpacity(WidgetTester tester, String id) => tester
      .widget<Opacity>(find.byKey(ValueKey('page-visibility-$id')))
      .opacity;

  testWidgets(
    'upright rotation intent leaves sub-15-degree pan and pinch immediate',
    (tester) async {
      final h = await _CanvasHarness.create(notebook: rotationNotebook());
      await h.pump(tester);
      final pair = await _startNavigationPair(tester);
      // Opposing motion establishes pinch before the combined pan/rotation.
      // The 120 px starting span consumes 8 px of intent slop: 192 / 128 = 1.5.
      await _moveNavigationPair(pair, radius: 70, milliseconds: 20);
      await _moveNavigationPair(
        pair,
        center: const Offset(280, 230),
        degrees: 14.9,
        radius: 96,
      );
      expect(h.viewport.scale, closeTo(1.5, 1e-10));
      expect(h.viewport.rotation, 0);
      expect(
        (h.viewport.documentToScreen(const Offset(200, 200)) -
                const Offset(280, 230))
            .distance,
        lessThan(1e-8),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(h.viewport.rotation, 0);
      await _releaseNavigationPair(pair);
      h.viewport.setTransform(scale: .35, translation: const Offset(100, 0));
      await tester.pump();
      expect(pageOpacity(tester, 'a'), 1);
      expect(pageOpacity(tester, 'b'), 1);
      expect(pageOpacity(tester, 'c'), 1);
      expect(h.editor.undoCount, 0);
      expect(h.editor.hasTransaction, isFalse);
      expect(h.editor.notebook.pages.every((p) => p.objects.isEmpty), isTrue);
      await h.close(tester);
    },
  );

  testWidgets(
    'same-frame diagonal pan does not latch an intermediate rotation',
    (tester) async {
      final h = await _CanvasHarness.create();
      await h.pump(tester);
      final pair = await _startNavigationPair(tester);
      // Moving only the first contact produces a temporary -37 degree vector.
      // Its partner then reports the same pan before the next display frame.
      await _moveNavigationPair(pair, center: const Offset(200, 290));
      expect(h.viewport.translation, const Offset(0, 90));
      expect(h.viewport.scale, 1);
      expect(h.viewport.rotation, 0);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(h.viewport.rotation, 0);
      await _moveNavigationPair(pair, degrees: 5, milliseconds: 60);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(h.viewport.rotation, 0);
      await _releaseNavigationPair(pair);
      expect(h.editor.undoCount, 0);
      await h.close(tester);
    },
  );

  testWidgets(
    'crossing rotation intent animates continuously and settles after lift',
    (tester) async {
      final h = await _CanvasHarness.create();
      await h.pump(tester);
      h.viewport.snap.enabled = false;
      final pair = await _startNavigationPair(tester);
      await _moveNavigationPair(pair, degrees: 14.9);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(h.viewport.rotation, 0);
      await _moveNavigationPair(pair, degrees: 16, milliseconds: 60);
      expect(h.viewport.rotation, 0);
      await tester.pump();
      expect(h.viewport.rotation, 0);
      await tester.pump(const Duration(milliseconds: 40));
      final target = 16 * math.pi / 180;
      expect(h.viewport.rotation, greaterThan(0));
      expect(h.viewport.rotation, lessThan(target));
      expect(
        (h.viewport.documentToScreen(const Offset(200, 200)) -
                const Offset(200, 200))
            .distance,
        lessThan(1e-8),
      );
      await _releaseNavigationPair(pair);
      await tester.pump(const Duration(milliseconds: 200));
      expect(h.viewport.rotation, closeTo(target, 1e-10));
      expect(h.editor.undoCount, 0);
      expect(h.editor.hasTransaction, isFalse);
      await h.close(tester);
    },
  );

  testWidgets(
    'rotation intent does not change snap step or hysteresis thresholds',
    (tester) async {
      final h = await _CanvasHarness.create();
      await h.pump(tester);
      expect(h.viewport.snap.step, math.pi / 12);
      expect(h.viewport.snap.enterThreshold, math.pi / 45);
      expect(h.viewport.snap.releaseThreshold, math.pi * 2 / 45);
      // A custom 90-degree grid must not become a 15-degree grid when intent wins.
      h.viewport.snap.step = math.pi / 2;
      final pair = await _startNavigationPair(tester);
      await _moveNavigationPair(pair, degrees: 20);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(h.viewport.rotation, closeTo(20 * math.pi / 180, 1e-10));
      await _moveNavigationPair(pair, degrees: 87, milliseconds: 60);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(h.viewport.rotation, math.pi / 2);
      expect(h.viewport.snap.step, math.pi / 2);
      expect(h.viewport.snap.enterThreshold, math.pi / 45);
      expect(h.viewport.snap.releaseThreshold, math.pi * 2 / 45);
      await _releaseNavigationPair(pair);
      await h.close(tester);
    },
  );

  testWidgets('rotation follows changing targets before the fingers lift', (
    tester,
  ) async {
    final h = await _CanvasHarness.create();
    await h.pump(tester);
    h.viewport.snap.enabled = false;
    final pair = await _startNavigationPair(tester);
    await _moveNavigationPair(pair, degrees: 16);
    await tester.pump();
    expect(h.viewport.rotation, 0);
    var previous = h.viewport.rotation;
    for (var frame = 1; frame <= 12; frame++) {
      final degrees = 16.0 + frame * 2;
      await _moveNavigationPair(
        pair,
        degrees: degrees,
        milliseconds: 40 + frame * 16,
      );
      await tester.pump(const Duration(milliseconds: 16));
      expect(h.coordinator.fingerState, FingerState.navigating);
      expect(h.viewport.rotation, greaterThan(previous));
      expect(h.viewport.rotation, lessThan(degrees * math.pi / 180));
      expect(
        (h.viewport.documentToScreen(const Offset(200, 200)) -
                const Offset(200, 200))
            .distance,
        lessThan(1e-8),
      );
      previous = h.viewport.rotation;
    }
    expect(h.viewport.rotation, greaterThan(25 * math.pi / 180));
    await _releaseNavigationPair(pair, milliseconds: 250);
    await tester.pump(const Duration(milliseconds: 180));
    expect(h.viewport.rotation, closeTo(40 * math.pi / 180, 1e-10));
    expect(h.editor.undoCount, 0);
    await h.close(tester);
  });

  testWidgets(
    'system cancel stops rotation tail and never saves a touch stroke',
    (tester) async {
      final h = await _CanvasHarness.create(fingerTool: InputTool.pen);
      await h.pump(tester);
      h.viewport.snap.enabled = false;
      final pair = await _startNavigationPair(tester);
      await _moveNavigationPair(pair, degrees: 30);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));
      final cancelled = h.viewport.snapshot;
      expect(cancelled.rotation, greaterThan(0));
      expect(cancelled.rotation, lessThan(math.pi / 6));
      await pair.$1.cancel();
      await pair.$2.moveTo(const Offset(330, 300));
      await pair.$2.up();
      await tester.pump(const Duration(milliseconds: 400));
      expect(h.viewport.rotation, cancelled.rotation);
      expect(h.viewport.translation, cancelled.translation);
      expect(h.viewport.scale, cancelled.scale);
      expect(h.editor.undoCount, 0);
      expect(h.editor.hasTransaction, isFalse);
      expect(h.editor.page.objects, isEmpty);
      await h.close(tester);
    },
  );

  testWidgets(
    'new pen freezes a released rotation at its displayed coordinates',
    (tester) async {
      final h = await _CanvasHarness.create();
      await h.pump(tester);
      h.viewport.snap.enabled = false;
      final pair = await _startNavigationPair(tester);
      await _moveNavigationPair(pair, degrees: 30);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));
      await _releaseNavigationPair(pair);
      final visible = h.viewport.snapshot;
      final pen = await tester.startGesture(
        const Offset(200, 200),
        pointer: 3,
        kind: PointerDeviceKind.stylus,
      );
      await tester.pump(const Duration(milliseconds: 250));
      expect(h.viewport.rotation, visible.rotation);
      expect(h.viewport.translation, visible.translation);
      await pen.moveTo(const Offset(220, 220));
      await pen.up();
      expect(h.editor.undoCount, 1);
      expect(h.editor.hasTransaction, isFalse);
      final ink = h.editor.page.objects.single;
      expect(
        (objectToPage(ink, ink.points.first.offset) -
                visible.screenToDocument(const Offset(200, 200)))
            .distance,
        lessThan(1e-8),
      );
      expect(
        (objectToPage(ink, ink.points.last.offset) -
                visible.screenToDocument(const Offset(220, 220)))
            .distance,
        lessThan(1e-8),
      );
      await tester.pump(const Duration(milliseconds: 250));
      expect(h.viewport.rotation, visible.rotation);
      await h.close(tester);
    },
  );

  testWidgets(
    'a new pan interrupts settling without snapping a non-grid angle',
    (tester) async {
      final h = await _CanvasHarness.create();
      await h.pump(tester);
      final first = await _startNavigationPair(tester);
      await _moveNavigationPair(first, degrees: 30);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));
      await _releaseNavigationPair(first);
      final visible = h.viewport.snapshot;
      expect(visible.rotation, greaterThan(0));
      expect(visible.rotation, lessThan(math.pi / 6));
      final second = await _startNavigationPair(tester, pointer: 3);
      final anchor = visible.screenToDocument(const Offset(200, 200));
      // Establish a separate opposing pinch, then translate its fixed anchor.
      // After the 8 px intent slop the effective span is 128 px.
      await _moveNavigationPair(second, radius: 70, milliseconds: 20);
      await _moveNavigationPair(
        second,
        center: const Offset(240, 250),
        radius: 96,
      );
      expect(h.viewport.rotation, visible.rotation);
      expect(h.viewport.scale, closeTo(visible.scale * 1.5, 1e-10));
      expect(
        (h.viewport.documentToScreen(anchor) - const Offset(240, 250)).distance,
        lessThan(1e-8),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(h.viewport.rotation, visible.rotation);
      await _releaseNavigationPair(second);
      expect(h.editor.undoCount, 0);
      await h.close(tester);
    },
  );

  testWidgets(
    'rotation keeps both initially visible pages and filters hidden cross-page input',
    (tester) async {
      final base = rotationNotebook();
      final hiddenInk = createInkStroke(
        const [InkPoint(160, 52), InkPoint(160, 112, time: 40)],
        const BrushPreset(width: 3, speedEnabled: false),
        id: 'hidden-ink',
      );
      final h = await _CanvasHarness.create(
        notebook: base.copyWith(
          pages: [
            ...base.pages.take(2),
            base.pages[2].copyWith(objects: [hiddenInk]),
          ],
        ),
      );
      await h.pump(tester);
      h.viewport.rotateAt(const Offset(200, 200), .3);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      // Zooming out now reveals page c's original geometry, not its paper.
      h.viewport.setTransform(scale: .45, translation: const Offset(150, 0));
      await tester.pump();
      expect(pageOpacity(tester, 'a'), 1);
      expect(pageOpacity(tester, 'b'), 1);
      expect(pageOpacity(tester, 'c'), 0);
      expect(
        await h.pixel(
          tester,
          h.viewport.documentToScreen(const Offset(160, 928)),
        ),
        [0xeb, 0xe9, 0xe6, 255],
      );
      final transform = h.viewport.snapshot;
      final documentPath = [
        const Offset(120, 380),
        const Offset(140, 460),
        const Offset(160, 920),
      ];
      final screenPath = documentPath.map(h.viewport.documentToScreen).toList();
      await _draw(tester, screenPath);
      expect(h.editor.notebook.pages[0].objects, hasLength(1));
      expect(h.editor.notebook.pages[1].objects, hasLength(1));
      expect(h.editor.notebook.pages[2].objects, [hiddenInk]);
      expect(h.editor.undoCount, 1);
      expect(h.viewport.translation, transform.translation);
      expect(h.viewport.rotation, transform.rotation);
      expect(h.viewport.scale, transform.scale);
      // Starting directly on hidden c is also inert.
      await _draw(tester, [
        h.viewport.documentToScreen(const Offset(200, 900)),
        h.viewport.documentToScreen(const Offset(220, 950)),
      ]);
      expect(h.editor.notebook.pages[2].objects, [hiddenInk]);
      expect(h.editor.undoCount, 1);
      h.editor.undo();
      expect(
        h.editor.notebook.pages.take(2).every((page) => page.objects.isEmpty),
        isTrue,
      );
      h.editor.redo();
      h.coordinator.selectPencilTool(InputTool.eraser);
      await h.pump(
        tester,
        resetViewport: false,
        settings: {'eraserMode': 'whole', 'eraserRadius': 12},
      );
      await _draw(tester, screenPath);
      expect(
        h.editor.notebook.pages.take(2).every((page) => page.objects.isEmpty),
        isTrue,
      );
      expect(h.editor.notebook.pages[2].objects, [hiddenInk]);
      expect(h.editor.undoCount, 2);
      h.editor.undo();
      expect(h.editor.notebook.pages[0].objects, hasLength(1));
      expect(h.editor.notebook.pages[1].objects, hasLength(1));
      await h.close(tester);
    },
  );

  testWidgets(
    'rotation fades other pages without changing their geometry and restores near zero',
    (tester) async {
      final h = await _CanvasHarness.create(notebook: rotationNotebook());
      await h.pump(tester, size: const Size(600, 380));
      h.viewport.rotateAt(const Offset(200, 180), -.3);
      final rotated = h.viewport.snapshot;
      await tester.pump();
      expect(pageOpacity(tester, 'a'), 1);
      expect(pageOpacity(tester, 'b'), 1);
      await tester.pump(const Duration(milliseconds: 110));
      expect(pageOpacity(tester, 'b'), greaterThan(0));
      expect(pageOpacity(tester, 'b'), lessThan(1));
      await tester.pump(const Duration(milliseconds: 150));
      expect(pageOpacity(tester, 'b'), 0);
      expect(h.viewport.translation, rotated.translation);
      expect(h.viewport.rotation, rotated.rotation);
      h.viewport.rotateAt(const Offset(200, 180), .01);
      final restored = h.viewport.snapshot;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 110));
      expect(pageOpacity(tester, 'b'), greaterThan(0));
      expect(pageOpacity(tester, 'b'), lessThan(1));
      await tester.pump(const Duration(milliseconds: 150));
      expect(pageOpacity(tester, 'b'), 1);
      expect(h.viewport.translation, restored.translation);
      expect(h.viewport.rotation, .01);
      expect(h.editor.undoCount, 0);
      await h.close(tester);
    },
  );

  for (final halfTurn in [-math.pi, math.pi]) {
    testWidgets('rotation restores continuous pages at $halfTurn radians', (
      tester,
    ) async {
      final h = await _CanvasHarness.create(notebook: rotationNotebook());
      await h.pump(tester, size: const Size(600, 380));
      h.viewport.rotateAt(const Offset(200, 180), .3);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      h.viewport.setTransform(
        rotation: halfTurn,
        translation: const Offset(400, 800),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(pageOpacity(tester, 'b'), 1);
      expect(h.viewport.rotation, halfTurn);
      expect(h.viewport.translation, const Offset(400, 800));
      await h.close(tester);
    });
  }

  testWidgets(
    'pan and pinch navigation do not isolate pages and two-finger rotation keeps the starting pair',
    (tester) async {
      final h = await _CanvasHarness.create(notebook: rotationNotebook());
      await h.pump(tester);
      h.viewport.snap.enabled = false;
      // A horizontal pair can pan and change scale without introducing rotation.
      final a = await tester.startGesture(const Offset(160, 200), pointer: 1);
      final b = await tester.startGesture(const Offset(260, 200), pointer: 2);
      await a.moveTo(
        const Offset(130, 200),
        timeStamp: const Duration(milliseconds: 40),
      );
      await b.moveTo(
        const Offset(300, 200),
        timeStamp: const Duration(milliseconds: 60),
      );
      await a.up(timeStamp: const Duration(milliseconds: 80));
      await b.up(timeStamp: const Duration(milliseconds: 90));
      h.viewport.setTransform(scale: .35, translation: const Offset(100, 0));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(pageOpacity(tester, 'a'), 1);
      expect(pageOpacity(tester, 'b'), 1);
      expect(pageOpacity(tester, 'c'), 1);
      // Restore the two-page view before a genuinely rotating gesture.
      h.viewport.setTransform(scale: 1, rotation: 0, translation: Offset.zero);
      await tester.pump();
      final c = await tester.startGesture(const Offset(140, 200), pointer: 3);
      final d = await tester.startGesture(const Offset(260, 200), pointer: 4);
      await c.moveTo(
        const Offset(145, 175),
        timeStamp: const Duration(milliseconds: 120),
      );
      await d.moveTo(
        const Offset(255, 225),
        timeStamp: const Duration(milliseconds: 140),
      );
      expect(h.coordinator.fingerState, FingerState.navigating);
      await c.up(timeStamp: const Duration(milliseconds: 170));
      await d.up(timeStamp: const Duration(milliseconds: 180));
      // A fast release still animates the intended rotation using the pages
      // captured before either finger moved. Wait before changing the viewport.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      await tester.pump(const Duration(milliseconds: 200));
      h.viewport.setTransform(scale: .4, translation: const Offset(180, 0));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(pageOpacity(tester, 'a'), 1);
      expect(pageOpacity(tester, 'b'), 1);
      expect(pageOpacity(tester, 'c'), 0);
      expect(h.editor.undoCount, 0);
      await h.close(tester);
    },
  );

  testWidgets(
    'animated return to upright restores hidden paper and cross-page ink',
    (tester) async {
      final h = await _CanvasHarness.create(notebook: rotationNotebook());
      await h.pump(tester, size: const Size(600, 380));
      h.viewport.snap.enabled = false;
      final pair = await _startNavigationPair(
        tester,
        center: const Offset(200, 180),
      );
      await _moveNavigationPair(
        pair,
        center: const Offset(200, 180),
        degrees: -30,
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      await tester.pump(const Duration(milliseconds: 250));
      expect(pageOpacity(tester, 'a'), 1);
      expect(pageOpacity(tester, 'b'), 0);
      // Shrink along the existing -30 degree axis to establish pure pinch.
      // Its 120 px span consumes 8 px of slop: final 56 / 112 = .5.
      await _moveNavigationPair(
        pair,
        center: const Offset(200, 180),
        degrees: -30,
        radius: 50,
        milliseconds: 50,
      );
      await _moveNavigationPair(
        pair,
        center: const Offset(200, 180),
        radius: 28,
        milliseconds: 60,
      );
      expect(h.viewport.scale, closeTo(.5, 1e-10));
      expect(pageOpacity(tester, 'b'), 0);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      await tester.pump(const Duration(milliseconds: 60));
      await tester.pump(const Duration(milliseconds: 110));
      expect(h.viewport.rotation, closeTo(0, 1e-10));
      expect(pageOpacity(tester, 'b'), greaterThan(0));
      expect(pageOpacity(tester, 'b'), lessThan(1));
      await _releaseNavigationPair(pair);
      await tester.pump(const Duration(milliseconds: 140));
      expect(pageOpacity(tester, 'b'), 1);
      expect(h.viewport.translation, const Offset(100, 90));
      await _draw(tester, [
        h.viewport.documentToScreen(const Offset(160, 380)),
        h.viewport.documentToScreen(const Offset(160, 470)),
      ]);
      expect(h.editor.notebook.pages[0].objects, hasLength(1));
      expect(h.editor.notebook.pages[1].objects, hasLength(1));
      expect(h.editor.notebook.pages[2].objects, isEmpty);
      expect(h.editor.undoCount, 1);
      await h.close(tester);
    },
  );

  for (final device in [PointerDeviceKind.stylus, PointerDeviceKind.touch]) {
    testWidgets(
      'fine-window $device blocks main-canvas touches until their complete release',
      (tester) async {
        final h = await _CanvasHarness.create(fingerTool: InputTool.pen);
        final fineKey = GlobalKey<NoteCanvasState>();
        final fineViewport = ViewportController();
        final fineCoordinator = InteractionCoordinator(
          viewport: fineViewport,
          fingerTool: InputTool.pen,
          onAction: (action) => fineKey.currentState?.handleAction(action),
          isSelectedHit: (point) =>
              fineKey.currentState?.selectedHit(point) ?? false,
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Column(
                children: [
                  SizedBox(
                    width: 600,
                    height: 250,
                    child: NoteCanvas(
                      key: h.key,
                      editor: h.editor,
                      media: h.media,
                      viewport: h.viewport,
                      coordinator: h.coordinator,
                      brush: const BrushPreset(),
                      settings: const {},
                      recognizer: null,
                    ),
                  ),
                  SizedBox(
                    width: 600,
                    height: 250,
                    child: NoteCanvas(
                      key: fineKey,
                      editor: h.editor,
                      media: h.media,
                      viewport: fineViewport,
                      coordinator: fineCoordinator,
                      brush: const BrushPreset(),
                      settings: const {},
                      recognizer: null,
                      focusDocument: const Offset(200, 200),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pump();
        final mainOrigin = tester.getTopLeft(find.byKey(h.key));
        final fineOrigin = tester.getTopLeft(find.byKey(fineKey));
        final pencil = await tester.startGesture(
          fineOrigin + const Offset(280, 125),
          pointer: 10,
          kind: device,
        );
        await pencil.moveTo(
          fineOrigin + const Offset(340, 125),
          timeStamp: const Duration(milliseconds: 40),
        );
        final beforeTrackpad = h.viewport.snapshot;
        await trackpad(
          tester,
          PointerPanZoomStartEvent(
            pointer: 71,
            position: mainOrigin + const Offset(200, 100),
          ),
        );
        await trackpad(
          tester,
          PointerPanZoomUpdateEvent(
            pointer: 71,
            position: mainOrigin + const Offset(200, 100),
            scale: 2,
            pan: const Offset(30, 20),
          ),
        );
        await trackpad(
          tester,
          PointerPanZoomEndEvent(
            pointer: 71,
            position: mainOrigin + const Offset(200, 100),
          ),
        );
        expect(h.viewport.scale, beforeTrackpad.scale);
        expect(h.viewport.translation, beforeTrackpad.translation);
        final palm = await tester.startGesture(
          mainOrigin + const Offset(100, 100),
          pointer: 1,
        );
        await palm.moveTo(
          mainOrigin + const Offset(140, 100),
          timeStamp: const Duration(milliseconds: 60),
        );
        await pencil.up(timeStamp: const Duration(milliseconds: 100));
        // A blocked contact must not start drawing when its peer releases.
        await palm.moveTo(
          mainOrigin + const Offset(160, 110),
          timeStamp: const Duration(milliseconds: 120),
        );
        await palm.up(timeStamp: const Duration(milliseconds: 160));
        expect(h.editor.page.objects, hasLength(1));
        expect(h.editor.undoCount, 1);
        final stroke = h.editor.page.objects.single;
        expect(
          objectToPage(stroke, stroke.points.first.offset),
          const Offset(192, 200),
        );
        await h.close(tester);
        fineCoordinator.dispose();
        fineViewport.dispose();
      },
    );
  }
}
