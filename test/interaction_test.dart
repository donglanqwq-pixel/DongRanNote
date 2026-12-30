import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/interaction.dart';
import 'package:lightweight_notes/core/viewport.dart';

PointerSample p(
  int id,
  double x,
  double y,
  int ms, {
  InputDevice device = InputDevice.touch,
  double radius = 0,
}) => PointerSample(
  pointer: id,
  position: Offset(x, y),
  timeStamp: Duration(milliseconds: ms),
  device: device,
  radius: radius,
);

void main() {
  late ViewportController view;
  late InteractionCoordinator input;
  late List<GestureAction> actions;
  setUp(() {
    view = ViewportController();
    view.snap.enabled = false;
    actions = [];
    input = InteractionCoordinator(viewport: view, onAction: actions.add);
  });
  tearDown(() {
    input.dispose();
    view.dispose();
  });

  test(
    'fast initial paired pan is not mistaken for a pinch between events',
    () {
      input.handleDown(p(1, 100, 100, 0));
      input.handleDown(p(2, 220, 100, 1));
      input.handleMove(p(1, 145, 100, 16));
      expect(view.scale, 1);
      input.handleMove(p(2, 265, 100, 18));
      expect(view.scale, 1);
      expect(view.translation, const Offset(45, 0));
    },
  );

  test('two-finger pan holds scale through staggered and jittery events', () {
    view.setTransform(scale: 1.7);
    input.handleDown(p(1, 100, 100, 0));
    input.handleDown(p(2, 220, 100, 1));
    for (var i = 1; i <= 60; i++) {
      final x = i * 3.0;
      input.handleMove(p(1, 100 + x, 100.0 + i, i * 16));
      expect(view.scale, 1.7, reason: 'first contact in frame $i');
      input.handleMove(
        p(2, 220 + x + (i.isEven ? 1 : -1), 100.0 + i, i * 16 + 2),
      );
      expect(view.scale, 1.7, reason: 'paired contact in frame $i');
    }
    // Established pan also tolerates large per-frame displacement.
    input.handleMove(p(1, 320, 160, 980));
    expect(view.scale, 1.7);
    input.handleMove(p(2, 440, 160, 982));
    expect(view.scale, 1.7);
    expect(view.translation.dx, greaterThan(200));
  });

  test(
    'a pan can become an intentional pinch without lifting either finger',
    () {
      input.handleDown(p(1, 100, 100, 0));
      input.handleDown(p(2, 220, 100, 1));
      input.handleMove(p(1, 106, 100, 16));
      input.handleMove(p(2, 226, 100, 18));
      expect(view.scale, 1);
      input.handleMove(p(1, 86, 100, 32));
      input.handleMove(p(2, 246, 100, 34));
      expect(view.scale, greaterThan(1));
      final zoom = view.scale;
      input.handleMove(p(2, 266, 100, 50));
      expect(view.scale, greaterThan(zoom));
    },
  );

  test('Pencil uses its tool, finger has independent tool and document coordinates', () {
    view.setTransform(translation: const Offset(10, 20), scale: 2);
    input.selectPencilTool(InputTool.pen);
    input.selectFingerTool(InputTool.eraser);
    input.handleDown(p(1, 20, 40, 0, device: InputDevice.stylus));
    input.handleMove(p(1, 30, 60, 10, device: InputDevice.stylus));
    input.handleUp(p(1, 30, 60, 20, device: InputDevice.stylus));
    expect(actions.map((a) => a.kind), [
      GestureActionKind.begin,
      GestureActionKind.update,
      GestureActionKind.commit,
    ]);
    expect(actions.last.tool, InputTool.pen);
    expect(actions.last.samples.first.position, const Offset(5, 10));
    expect(actions.last.samples.last.position, const Offset(10, 20));
    final committed = actions.last.samples;
    expect(committed.clear, throwsUnsupportedError);
    input.handleDown(p(2, 20, 40, 30));
    input.handleMove(p(2, 35, 40, 40));
    input.handleUp(p(2, 35, 40, 50));
    expect(actions.last.tool, InputTool.eraser);
    expect(committed.map((p) => p.timeStamp.inMilliseconds), [0, 10, 20]);
    expect(committed.every((p) => p.pointer == 1), isTrue);
  });
  test('collapsed and crossed navigation preserves scale and rotation', () {
    input.handleDown(p(1, 100, 100, 0));
    input.handleDown(p(2, 200, 100, 1));
    input.handleMove(p(2, 250, 150, 20));
    input.handleMove(p(2, 250, 150, 50));
    expect(view.scale, greaterThan(1));
    expect(view.rotation, greaterThan(0));
    input.handleMove(p(2, 110, 103, 70));
    final visible = view.snapshot;
    for (final sample in [
      p(2, 105, 100, 80),
      p(2, 100, 100, 90),
      p(2, 95, 100, 100),
      p(2, 90, 100, 110), // Still degenerate in the hysteresis band.
      p(2, 88, 100, 120), // Rebase at the recovery threshold.
      p(2, 88, 100, 150),
    ]) {
      input.handleMove(sample);
      expect(view.scale, visible.scale);
      expect(view.rotation, visible.rotation);
    }
    // A deliberate pinch after recovery uses the new span, not the old one.
    input.handleMove(p(2, 60, 100, 180));
    input.handleMove(p(2, 60, 100, 210));
    expect(view.scale, greaterThan(visible.scale));
    expect(view.rotation, visible.rotation);
    expect(actions, isEmpty);
  });

  test('degenerate navigation still follows the two-finger center', () {
    input.handleDown(p(1, 100, 100, 0));
    input.handleDown(p(2, 104, 100, 1));
    for (var step = 1; step <= 4; step++) {
      input.handleMove(p(1, 100 + step * 3, 100 + step * 2, step * 20));
      input.handleMove(p(2, 104 + step * 3, 100 + step * 2, step * 20 + 1));
      expect(view.scale, 1);
      expect(view.rotation, 0);
    }
    expect(view.translation, const Offset(12, 8));
    expect(input.fingerState, FingerState.navigating);
    expect(actions, isEmpty);
  });

  test('initially coincident contacts separate without a zoom jump', () {
    view.setTransform(scale: 1.7, rotation: .4);
    input.handleDown(p(1, 100, 100, 0));
    input.handleDown(p(2, 100, 100, 1));
    for (final x in [105.0, 109.0, 112.0, 113.0]) {
      input.handleMove(p(2, x, 100, x.toInt()));
      expect(view.scale, 1.7);
      expect(view.rotation, .4);
    }
    expect(actions, isEmpty);
  });

  test('degenerate presentation rebases from the displayed viewport', () {
    var starts = 0;
    final frames = <NavigationTransform>[];
    input.onNavigationStart = () => starts++;
    input.onNavigationUpdate = frames.add;
    input.handleDown(p(1, 100, 100, 0));
    input.handleDown(p(2, 200, 100, 1));
    input.handleMove(p(2, 250, 150, 20));
    view.setTransform(
      scale: 1.3,
      rotation: .12,
      translation: const Offset(4, 7),
    );
    input.handleMove(p(2, 104, 100, 30));
    expect(starts, 2);
    expect(frames.last.start.scale, 1.3);
    expect(frames.last.start.rotation, .12);
    expect(frames.last.scaleFactor, 1);
    expect(frames.last.rotationDelta, 0);
    input.handleMove(p(2, 88, 100, 40));
    expect(starts, 3);
    input.handleMove(p(2, 88, 100, 50));
    expect(frames.last.startFocalPoint, const Offset(94, 100));
    expect(frames.last.scaleFactor, 1);
    expect(frames.last.rotationDelta, 0);
  });

  for (final cancel in [false, true]) {
    test(
      'degenerate navigation resets after ${cancel ? 'cancel' : 'release'}',
      () {
        input.selectFingerTool(InputTool.pen);
        input.handleDown(p(1, 100, 100, 0));
        input.handleDown(p(2, 100, 100, 1));
        input.handleMove(p(2, 105, 100, 20));
        if (cancel) {
          input.handleCancel(2);
        } else {
          input.handleUp(p(2, 105, 100, 30));
        }
        input.handleMove(p(1, 150, 100, 40));
        input.handleUp(p(1, 150, 100, 50));
        expect(actions, isEmpty);
        input.handleDown(p(1, 100, 100, 100));
        input.handleDown(p(2, 200, 100, 101));
        input.handleMove(p(2, 250, 100, 120));
        input.handleMove(p(2, 250, 100, 150));
        expect(view.scale, greaterThan(1));
        input.handleUp(p(2, 250, 100, 160));
        input.handleUp(p(1, 100, 100, 170));
        input.handleDown(p(1, 20, 20, 200));
        input.handleMove(p(1, 40, 40, 220));
        input.handleUp(p(1, 40, 40, 230));
        expect(actions.map((a) => a.kind), [
          GestureActionKind.begin,
          GestureActionKind.update,
          GestureActionKind.commit,
        ]);
      },
    );
  }

  test('replacing a collapsed pair clears its degenerate geometry', () {
    input.handleDown(p(1, 100, 100, 0));
    input.handleDown(p(2, 100, 100, 1));
    input.handleDown(p(3, 200, 100, 2));
    input.handleUp(p(1, 100, 100, 10));
    input.handleMove(p(3, 250, 100, 30));
    input.handleMove(p(3, 250, 100, 60));
    expect(view.scale, greaterThan(1));
    expect(view.rotation, 0);
    expect(actions, isEmpty);
  });

  test('second finger rolls back an active object drag before navigating', () {
    input.selectFingerTool(InputTool.move);
    input.isSelectedHit = (_) => true;
    input.handleDown(p(1, 20, 20, 0));
    input.handleMove(p(1, 40, 20, 10));
    input.handleDown(p(2, 100, 20, 20));
    expect(actions.map((a) => a.kind), [
      GestureActionKind.begin,
      GestureActionKind.update,
      GestureActionKind.cancel,
    ]);
    input.handleMove(p(2, 140, 40, 30));
    expect(input.fingerState, FingerState.navigating);
    input.handleUp(p(2, 140, 40, 40));
    input.handleUp(p(1, 40, 20, 50));
    expect(actions.where((a) => a.kind == GestureActionKind.commit), isEmpty);
    expect(actions.where((a) => a.kind == GestureActionKind.undo), isEmpty);
  });
  test('second finger rolls back an active eraser preview', () {
    input.selectFingerTool(InputTool.eraser);
    input.handleDown(p(1, 20, 20, 0));
    input.handleMove(p(1, 40, 20, 10));
    input.handleDown(p(2, 100, 20, 20));
    expect(actions.last.kind, GestureActionKind.cancel);
    expect(actions.last.tool, InputTool.eraser);
    input.handleCancel(2);
    input.handleUp(p(1, 40, 20, 50));
    expect(actions.where((a) => a.kind == GestureActionKind.commit), isEmpty);
  });
  test('single move on unselected canvas pans without editing', () {
    input.selectFingerTool(InputTool.move);
    input.isSelectedHit = (_) => false;
    input.handleDown(p(1, 30, 30, 0));
    input.handleMove(p(1, 100, 90, 20));
    input.handleUp(p(1, 100, 90, 50));
    expect(view.translation, const Offset(70, 60));
    expect(actions, isEmpty);
  });
  test('two-finger tap undo triggers once after last release', () {
    input.handleDown(p(1, 30, 30, 0));
    input.handleDown(p(2, 100, 30, 20));
    input.handleUp(p(1, 31, 30, 90));
    expect(actions, isEmpty);
    input.handleUp(p(2, 100, 30, 110));
    expect(actions.single.kind, GestureActionKind.undo);
  });
  for (final fingers in [2, 3]) {
    test(
      'eraser contact rolls back before $fingers-finger history gesture',
      () {
        input.selectFingerTool(InputTool.eraser);
        input.handleDown(p(1, 30, 30, 0));
        input.handleMove(p(1, 31, 30, 5));
        input.handleDown(p(2, 100, 30, 20));
        if (fingers == 3) input.handleDown(p(3, 170, 30, 30));
        expect(actions.last.kind, GestureActionKind.cancel);
        input.handleUp(p(1, 31, 30, 90));
        input.handleUp(p(2, 100, 30, 100));
        if (fingers == 3) input.handleUp(p(3, 170, 30, 110));
        expect(actions.map((a) => a.kind), [
          GestureActionKind.begin,
          GestureActionKind.update,
          GestureActionKind.cancel,
          fingers == 2 ? GestureActionKind.undo : GestureActionKind.redo,
        ]);
      },
    );
  }
  test('eraser drag followed by another finger never becomes undo', () {
    input.selectFingerTool(InputTool.eraser);
    input.handleDown(p(1, 30, 30, 0));
    input.handleMove(p(1, 36, 30, 10));
    input.handleDown(p(2, 100, 30, 20));
    input.handleUp(p(1, 36, 30, 90));
    input.handleUp(p(2, 100, 30, 110));
    expect(actions.where((a) => a.kind == GestureActionKind.undo), isEmpty);
    expect(actions.where((a) => a.kind == GestureActionKind.commit), isEmpty);
  });
  test('three-finger tap stays redo as fingers leave and never undo', () {
    input.handleDown(p(1, 30, 30, 0));
    input.handleDown(p(2, 100, 30, 10));
    input.handleDown(p(3, 160, 30, 20));
    input.handleUp(p(3, 160, 30, 80));
    input.handleUp(p(1, 30, 30, 90));
    input.handleUp(p(2, 100, 30, 100));
    expect(actions.single.kind, GestureActionKind.redo);
  });
  test('third finger during navigation can never turn it into redo', () {
    input.handleDown(p(1, 30, 30, 0));
    input.handleDown(p(2, 100, 30, 10));
    input.handleMove(p(2, 170, 70, 30));
    input.handleMove(p(2, 170, 70, 55));
    input.handleDown(p(3, 210, 30, 56));
    input.handleUp(p(3, 210, 30, 60));
    input.handleUp(p(1, 30, 30, 70));
    input.handleUp(p(2, 170, 70, 80));
    expect(actions, isEmpty);
    expect(view.scale, greaterThan(1));
    expect(view.rotation, greaterThan(0));
  });
  test('global pinch works even when single finger is disabled', () {
    input.selectFingerTool(InputTool.disabled);
    input.handleDown(p(1, 0, 0, 0));
    input.handleDown(p(2, 100, 0, 10));
    input.handleMove(p(2, 200, 100, 30));
    input.handleMove(p(2, 200, 100, 55));
    expect(view.scale, greaterThan(2));
    expect(view.rotation, greaterThan(0));
    input.handleUp(p(1, 0, 0, 50));
    input.handleUp(p(2, 200, 100, 60));
    expect(actions, isEmpty);
  });

  test(
    'navigation presentation receives absolute frames and one normal end',
    () {
      var starts = 0;
      final frames = <NavigationTransform>[];
      final cancellations = <bool>[];
      input.onNavigationStart = () => starts++;
      input.onNavigationUpdate = frames.add;
      input.onNavigationEnd = cancellations.add;
      view.setTransform(scale: 2, translation: const Offset(10, 20));
      final initial = view.snapshot;
      input.handleDown(p(1, 100, 100, 0));
      input.handleDown(p(2, 200, 100, 10));
      expect(starts, 1);
      input.handleMove(p(2, 250, 150, 20));
      input.handleMove(p(2, 250, 150, 45));
      expect(frames, hasLength(2));
      expect(frames.first.scaleFactor, 1);
      expect(frames.last.start.rotation, initial.rotation);
      expect(frames.last.start.scale, initial.scale);
      expect(frames.last.start.translation, initial.translation);
      expect(frames.last.startFocalPoint, const Offset(150, 100));
      expect(frames.last.focalPoint, const Offset(175, 125));
      expect(frames.last.scaleFactor, closeTo(math.sqrt(2.5) / 1.08, 1e-10));
      expect(frames.last.rotationDelta, closeTo(math.atan2(50, 150), 1e-10));
      // Presentation owns the transform; the coordinator never applies a second
      // immediate angle before the view can animate the proposed frame.
      expect(view.rotation, initial.rotation);
      expect(view.scale, initial.scale);
      expect(view.translation, initial.translation);
      input.handleUp(p(1, 100, 100, 50));
      expect(cancellations, isEmpty);
      input.handleUp(p(2, 250, 150, 60));
      expect(cancellations, [false]);
      input.cancelAll();
      expect(cancellations, [false]);
      expect(actions, isEmpty);
    },
  );

  test('navigation pair replacement rebases from the displayed viewport', () {
    var starts = 0;
    final frames = <NavigationTransform>[];
    final cancellations = <bool>[];
    input.onNavigationStart = () => starts++;
    input.onNavigationUpdate = frames.add;
    input.onNavigationEnd = cancellations.add;
    input.handleDown(p(1, 100, 100, 0));
    input.handleDown(p(2, 200, 100, 10));
    input.handleMove(p(2, 250, 150, 20));
    input.handleDown(p(3, 300, 200, 30));
    view.setTransform(
      rotation: .1,
      scale: 1.2,
      translation: const Offset(4, 7),
    );
    final displayed = view.snapshot;
    input.handleUp(p(1, 100, 100, 40));
    expect(starts, 2);
    expect(cancellations, isEmpty);
    input.handleMove(p(3, 320, 220, 50));
    expect(frames.last.start.rotation, displayed.rotation);
    expect(frames.last.start.scale, displayed.scale);
    expect(frames.last.start.translation, displayed.translation);
    expect(frames.last.startFocalPoint, const Offset(275, 175));
    input.handleCancel(3);
    expect(cancellations, [true]);
    input.handleUp(p(2, 250, 150, 60));
    expect(cancellations, [true]);
    expect(actions, isEmpty);
  });

  test(
    'stylus takeover cancels pending navigation before document sampling',
    () {
      final cancellations = <bool>[];
      input.onNavigationUpdate = (_) {};
      input.onNavigationEnd = cancellations.add;
      input.handleDown(p(1, 100, 100, 0));
      input.handleDown(p(2, 200, 100, 10));
      input.handleMove(p(2, 250, 150, 20));
      view.setTransform(rotation: .2, scale: 1.2);
      final point = view.screenToDocument(const Offset(200, 200));
      input.handleDown(p(3, 200, 200, 30, device: InputDevice.stylus));
      expect(cancellations, [true]);
      expect(actions.single.kind, GestureActionKind.begin);
      expect(actions.single.samples.single.position, point);
      input.handleUp(p(3, 220, 220, 40, device: InputDevice.stylus));
      input.handleUp(p(1, 100, 100, 50));
      input.handleUp(p(2, 250, 150, 60));
      expect(cancellations, [true]);
      expect(
        actions.where((action) => action.kind == GestureActionKind.commit),
        hasLength(1),
      );
    },
  );
  test('long two-finger press is not undo', () {
    input.handleDown(p(1, 0, 0, 0));
    input.handleDown(p(2, 100, 0, 10));
    input.handleUp(p(1, 0, 0, 800));
    input.handleUp(p(2, 100, 0, 900));
    expect(actions, isEmpty);
  });
  test('fingers and palm cannot move viewport while Pencil is down', () {
    input.handleDown(p(10, 40, 40, 0, device: InputDevice.stylus));
    input.handleDown(p(1, 0, 0, 1));
    input.handleDown(p(2, 100, 0, 2));
    input.handleMove(p(2, 250, 200, 10));
    input.handleDown(p(3, 300, 40, 11, radius: 50));
    expect(view.scale, 1);
    expect(view.translation, Offset.zero);
    input.handleMove(p(10, 90, 90, 20, device: InputDevice.stylus));
    input.handleUp(p(10, 90, 90, 30, device: InputDevice.stylus));
    input.handleMove(p(1, 200, 200, 40));
    input.handleUp(p(1, 200, 200, 50));
    input.handleUp(p(2, 250, 200, 60));
    expect(actions.where((a) => a.kind == GestureActionKind.commit).length, 1);
    expect(view.scale, 1);
  });
  test('large radius palm is ignored before Pencil also', () {
    input.selectFingerTool(InputTool.pen);
    input.handleDown(p(1, 0, 0, 0, radius: 40));
    input.handleMove(p(1, 100, 100, 20, radius: 40));
    input.handleUp(p(1, 100, 100, 50, radius: 40));
    expect(actions, isEmpty);
  });
  test('cancel active Pencil never commits partial erase', () {
    input.selectPencilTool(InputTool.eraser);
    input.handleDown(p(1, 0, 0, 0, device: InputDevice.stylus));
    input.handleMove(p(1, 100, 100, 20, device: InputDevice.stylus));
    input.handleCancel(1);
    expect(actions.last.kind, GestureActionKind.cancel);
    expect(actions.where((a) => a.kind == GestureActionKind.commit), isEmpty);
  });
  test('toolbar undo first cancels unfinished transaction', () {
    input.handleDown(p(1, 0, 0, 0, device: InputDevice.stylus));
    input.requestUndo();
    expect(actions.map((a) => a.kind), [
      GestureActionKind.begin,
      GestureActionKind.cancel,
      GestureActionKind.undo,
    ]);
  });
  test('pointer ID reused after background cancellation is usable again', () {
    input.selectFingerTool(InputTool.pen);
    input.handleDown(p(1, 0, 0, 0));
    input.handleMove(p(1, 40, 40, 20));
    input.cancelAll();
    // Some embedders omit up after cancel and later reuse the identifier.
    input.handleDown(p(1, 100, 100, 100));
    input.handleMove(p(1, 140, 140, 120));
    input.handleUp(p(1, 140, 140, 150));
    expect(actions.last.kind, GestureActionKind.commit);
    expect(actions.last.samples.first.position, const Offset(100, 100));
  });
  test('stationary Pencil lift preserves hold time and last pressure', () {
    input.handleDown(p(1, 0, 0, 0, device: InputDevice.stylus));
    input.handleMove(p(1, 100, 100, 100, device: InputDevice.stylus));
    input.handleUp(
      PointerSample(
        pointer: 1,
        position: const Offset(100, 100),
        timeStamp: const Duration(milliseconds: 600),
        device: InputDevice.stylus,
        pressure: 0,
      ),
    );
    expect(actions.last.kind, GestureActionKind.commit);
    expect(
      actions.last.samples.last.timeStamp,
      const Duration(milliseconds: 600),
    );
    expect(actions.last.samples.last.pressure, .5);
  });
  testWidgets(
    'double tap waits for the active stroke and restores after the lift buffer',
    (tester) async {
      final t = input.temporaryEraser;
      expect(t.beginStroke(), InputTool.pen);
      t.doubleTap();
      expect(t.tool, InputTool.pen);
      expect(t.hasPendingDoubleTap, true);
      t.endStroke();
      expect(t.tool, InputTool.eraser);
      await tester.pump(const Duration(seconds: 10));
      expect(t.beginStroke(), InputTool.eraser);
      await tester.pump(const Duration(seconds: 2));
      expect(t.tool, InputTool.eraser);
      t.endStroke();
      await tester.pump(const Duration(seconds: 10));
      expect(t.tool, InputTool.pen);
    },
  );
  testWidgets(
    'manual selection wins and double tap restores the selected tool',
    (tester) async {
      final t = input.temporaryEraser;
      t.doubleTap();
      expect(t.tool, InputTool.eraser);
      t.select(InputTool.lasso);
      await tester.pump(const Duration(seconds: 1));
      expect(t.tool, InputTool.lasso);
      t.doubleTap();
      await tester.pump(const Duration(seconds: 10));
      expect(t.tool, InputTool.eraser);
      t.doubleTap();
      expect(t.tool, InputTool.lasso);
      t.select(InputTool.eraser);
      expect(t.beginStroke(), InputTool.eraser);
      t.endStroke();
      expect(t.tool, InputTool.eraser);
    },
  );

  testWidgets('double tap during erasing restores exactly after lift', (
    tester,
  ) async {
    final t = input.temporaryEraser;
    t.doubleTap();
    expect(t.beginStroke(), InputTool.eraser);
    t.doubleTap();
    expect(t.tool, InputTool.eraser);
    t.endStroke();
    expect(t.tool, InputTool.pen);
    await tester.pump(const Duration(seconds: 10));
    expect(t.tool, InputTool.pen);
  });

  testWidgets('a late terminal cannot restore the tool under another pane', (
    tester,
  ) async {
    final view = ViewportController();
    final peer = InteractionCoordinator(
      viewport: view,
      onAction: (_) {},
      temporaryEraser: input.temporaryEraser,
    );
    addTearDown(view.dispose);
    addTearDown(peer.dispose);
    input.pencilDoubleTap();
    input.handleDown(p(1, 10, 10, 0, device: InputDevice.stylus));
    peer.handleDown(p(2, 20, 10, 10, device: InputDevice.stylus));
    input.handleUp(p(1, 10, 10, 20, device: InputDevice.stylus));
    await tester.pump(const Duration(milliseconds: 500));
    expect(peer.pencilTool, InputTool.eraser);
    peer.handleUp(p(2, 20, 10, 600, device: InputDevice.stylus));
    await tester.pump(const Duration(milliseconds: 400));
    expect(input.pencilTool, InputTool.pen);
  });

  testWidgets('shared views continue erasing within the same lift buffer', (
    tester,
  ) async {
    final fineView = ViewportController();
    final fineActions = <GestureAction>[];
    final fine = InteractionCoordinator(
      viewport: fineView,
      onAction: fineActions.add,
      temporaryEraser: input.temporaryEraser,
    );
    addTearDown(fine.dispose);
    addTearDown(fineView.dispose);
    input.selectPencilTool(InputTool.lasso);
    input.pencilDoubleTap();
    expect(fine.pencilTool, InputTool.eraser);
    await tester.pump(const Duration(milliseconds: 500));
    input.handleDown(p(1, 10, 10, 500, device: InputDevice.stylus));
    await tester.pump(const Duration(milliseconds: 800));
    expect(fine.pencilTool, InputTool.eraser);
    input.handleUp(p(1, 10, 10, 1300, device: InputDevice.stylus));
    await tester.pump(const Duration(milliseconds: 399));
    fine.handleDown(p(2, 10, 10, 1700, device: InputDevice.stylus));
    await tester.pump(const Duration(milliseconds: 800));
    expect(input.pencilTool, InputTool.eraser);
    fine.handleUp(p(2, 10, 10, 2500, device: InputDevice.stylus));
    expect(fineActions.last.tool, InputTool.eraser);
    await tester.pump(const Duration(milliseconds: 400));
    expect(input.pencilTool, InputTool.lasso);
    expect(fine.pencilTool, InputTool.lasso);
    fine.pencilDoubleTap();
    expect(input.pencilTool, InputTool.eraser);
    fine.pencilDoubleTap();
    expect(input.pencilTool, InputTool.lasso);
    expect(fine.pencilTool, InputTool.lasso);
  });

  testWidgets(
    'shared eraser waits for the active view boundary and survives peer disposal',
    (tester) async {
      final fineView = ViewportController();
      final fineActions = <GestureAction>[];
      final fine = InteractionCoordinator(
        viewport: fineView,
        onAction: fineActions.add,
        temporaryEraser: input.temporaryEraser,
      );
      fine.handleDown(p(1, 10, 10, 0, device: InputDevice.stylus));
      input.pencilDoubleTap();
      input.cancelAll();
      expect(input.temporaryEraser.hasPendingDoubleTap, isTrue);
      expect(input.pencilTool, InputTool.pen);
      fine.handleUp(p(1, 10, 10, 50, device: InputDevice.stylus));
      expect(fineActions.last.tool, InputTool.pen);
      expect(input.pencilTool, InputTool.eraser);
      fine.dispose();
      fineView.dispose();
      await tester.pump(const Duration(seconds: 10));
      expect(input.pencilTool, InputTool.eraser);
      input.handleDown(p(2, 10, 10, 10050, device: InputDevice.stylus));
      input.handleUp(p(2, 10, 10, 10100, device: InputDevice.stylus));
      await tester.pump(const Duration(milliseconds: 600));
      expect(input.pencilTool, InputTool.pen);
      input.selectPencilTool(InputTool.move);
      expect(input.pencilTool, InputTool.move);
    },
  );

  for (final tool in InputTool.values.where((t) => t != InputTool.eraser)) {
    test(
      'double tap round trip restores $tool and leaves finger independent',
      () {
        input.selectFingerTool(InputTool.move);
        input.selectPencilTool(tool);
        input.pencilDoubleTap();
        expect(input.pencilTool, InputTool.eraser);
        input.pencilDoubleTap();
        expect(input.pencilTool, tool);
        expect(input.fingerTool, InputTool.move);
      },
    );
    test('manually selected eraser returns to last non-eraser $tool', () {
      input.selectPencilTool(tool);
      input.selectPencilTool(InputTool.eraser);
      input.pencilDoubleTap();
      expect(input.pencilTool, tool);
      expect(input.temporaryEraser.isTemporary, isFalse);
    });
  }

  test('initial manual eraser returns to pen', () {
    final t = TemporaryEraserController(initialTool: InputTool.eraser);
    addTearDown(t.dispose);
    t.doubleTap();
    expect(t.tool, InputTool.pen);
  });

  test('pending double taps cancel in pairs without switch callbacks', () {
    final t = input.temporaryEraser;
    final switches = <InputTool>[];
    t.onDoubleTapSwitch = switches.add;
    for (final erasing in [false, true]) {
      t.select(erasing ? InputTool.eraser : InputTool.lasso);
      final original = t.beginStroke();
      t.doubleTap();
      t.doubleTap();
      expect(t.hasPendingDoubleTap, isFalse);
      t.endStroke();
      expect(t.tool, original);
    }
    expect(switches, isEmpty);
  });

  test(
    'cancel restores a used temporary eraser once and drops the queued switch',
    () {
      final t = input.temporaryEraser;
      final switches = <InputTool>[];
      t.onDoubleTapSwitch = switches.add;
      t.select(InputTool.move);
      input.handleDown(p(1, 0, 0, 0, device: InputDevice.stylus));
      t.doubleTap();
      expect(switches, isEmpty);
      input.handleUp(p(1, 0, 0, 20, device: InputDevice.stylus));
      expect(switches, [InputTool.eraser]);
      expect(actions.last.tool, InputTool.move);
      input.handleDown(p(2, 0, 0, 30, device: InputDevice.stylus));
      t.doubleTap();
      input.handleCancel(2);
      expect(t.hasPendingDoubleTap, isFalse);
      expect(t.tool, InputTool.move);
      expect(switches, [InputTool.eraser, InputTool.move]);
      t.select(InputTool.lasso);
      t.beginStroke();
      t.doubleTap();
      t.select(InputTool.pen);
      t.endStroke();
      expect(t.tool, InputTool.pen);
      expect(switches, [InputTool.eraser, InputTool.move]);
    },
  );

  test(
    'cancel, history and navigation preserve an unused temporary eraser',
    () {
      input.pencilDoubleTap();
      input.requestUndo();
      expect(input.pencilTool, InputTool.eraser);
      expect(input.temporaryEraser.hasPendingDoubleTap, isFalse);
      input.requestRedo();
      input.handleDown(p(2, 30, 30, 100));
      input.handleDown(p(3, 100, 30, 110));
      input.handleMove(p(3, 160, 40, 130));
      input.handleUp(p(2, 30, 30, 150));
      input.handleUp(p(3, 160, 40, 160));
      expect(input.pencilTool, InputTool.eraser);
      input.pencilDoubleTap();
      expect(input.pencilTool, InputTool.pen);
    },
  );

  test('disabled double tap does not switch or call back, disposal clears callback', () {
    final t = TemporaryEraserController(enabled: false);
    final switches = <InputTool>[];
    t.onDoubleTapSwitch = switches.add;
    t.doubleTap();
    expect(t.tool, InputTool.pen);
    expect(switches, isEmpty);
    t.dispose();
    expect(t.onDoubleTapSwitch, isNull);
  });
}
