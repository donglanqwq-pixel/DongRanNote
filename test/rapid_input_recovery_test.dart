import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/core/interaction.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/viewport.dart';

PointerSample sample(int pointer, int t, double x) => PointerSample(
  pointer: pointer,
  device: InputDevice.stylus,
  position: Offset(x, 20),
  timeStamp: Duration(microseconds: t),
);

void main() {
  test('ownership diagnostics distinguish another active pointer', () {
    final view = ViewportController();
    final input = InteractionCoordinator(viewport: view, onAction: (_) {});
    addTearDown(input.dispose);
    addTearDown(view.dispose);
    input.handleDown(sample(1, 0, 10));
    input.handleDown(sample(2, 1, 20));
    expect(input.ownsPointer(1), isTrue);
    expect(input.ownsPointer(2), isFalse);
    input.handleUp(sample(2, 2, 20));
    expect(input.ownsPointer(1), isTrue);
    input.handleUp(sample(1, 3, 20));
    expect(input.ownsPointer(1), isFalse);
  });
  test('late terminals of abandoned ID do not finish its new stroke', () {
    final view = ViewportController();
    final actions = <GestureAction>[];
    final input = InteractionCoordinator(viewport: view, onAction: actions.add);
    addTearDown(input.dispose);
    addTearDown(view.dispose);
    input.handleDown(sample(1, 0, 10));
    input.handleMove(sample(1, 10, 40));
    input.handleDown(sample(1, 20, 40));
    input.handleUp(sample(1, 15, 40));
    input.handleCancel(1, timeStamp: const Duration(microseconds: 16));
    input.handleMove(sample(1, 17, 999));
    expect(input.isPencilDown, isTrue);
    expect(actions.where((a) => a.kind == GestureActionKind.commit), isEmpty);
    input.handleMove(sample(1, 30, 40).at(const Offset(40, 80)));
    input.handleUp(sample(1, 40, 40).at(const Offset(40, 80)));
    final commit = actions.singleWhere((a) => a.kind == GestureActionKind.commit);
    expect(commit.samples.every((p) => p.position.dx == 40), isTrue);
    expect(commit.samples.last.position.dy, 80);
    expect(input.isPencilDown, isFalse);
  });

  test('equal-time distinct down starts a new path with coarse clocks', () {
    final view = ViewportController();
    final actions = <GestureAction>[];
    final input = InteractionCoordinator(viewport: view, onAction: actions.add);
    addTearDown(input.dispose);
    addTearDown(view.dispose);
    input.handleDown(sample(1, 0, 10));
    input.handleMove(sample(1, 10, 40));
    input.handleDown(sample(1, 10, 50));
    input.handleMove(sample(1, 11, 50).at(const Offset(50, 80)));
    input.handleUp(sample(1, 12, 50).at(const Offset(50, 80)));
    final commit = actions.singleWhere((a) => a.kind == GestureActionKind.commit);
    expect(commit.samples.every((p) => p.position.dx == 50), isTrue);
    expect(input.isPencilDown, isFalse);
  });
  test('duplicate down cannot swallow the owner up or next alternating stroke', () {
    final view = ViewportController();
    final actions = <GestureAction>[];
    final input = InteractionCoordinator(viewport: view, onAction: actions.add);
    addTearDown(input.dispose);
    addTearDown(view.dispose);
    final down = sample(1, 0, 10);
    input.handleDown(down);
    input.handleDown(down); // exact duplicate, not a second device
    input.handleMove(sample(1, 1, 40));
    input.handleUp(sample(1, 2, 40));
    expect(input.isPencilDown, isFalse);
    input.handleDown(sample(1, 3, 40));
    input.handleMove(sample(1, 4, 40).at(const Offset(40, 80)));
    input.handleUp(sample(1, 5, 40).at(const Offset(40, 80)));
    expect(input.isPencilDown, isFalse);
    expect(actions.where((a) => a.kind == GestureActionKind.commit), hasLength(2));
  });

  test('fresh down with reused active ID separates an abandoned preview', () {
    final view = ViewportController();
    final actions = <GestureAction>[];
    final input = InteractionCoordinator(viewport: view, onAction: actions.add);
    addTearDown(input.dispose);
    addTearDown(view.dispose);
    input.handleDown(sample(1, 0, 10));
    input.handleMove(sample(1, 1, 40)); // no up/cancel arrives
    input.handleDown(sample(1, 2, 40));
    input.handleMove(sample(1, 3, 40).at(const Offset(40, 80)));
    input.handleUp(sample(1, 4, 40).at(const Offset(40, 80)));
    expect(input.isPencilDown, isFalse);
    expect(actions.where((a) => a.kind == GestureActionKind.cancel), hasLength(1));
    final commit = actions.singleWhere((a) => a.kind == GestureActionKind.commit);
    expect(commit.samples.every((p) => p.position.dx == 40), isTrue);
  });
  for (final device in InputDevice.values) {
    test('alternating horizontal/vertical strokes never share a path: $device', () {
      final view = ViewportController();
      final commits = <GestureAction>[];
      final input = InteractionCoordinator(viewport: view,
        fingerTool: InputTool.pen,
        onAction: (a) { if (a.kind == GestureActionKind.commit) commits.add(a); });
      addTearDown(input.dispose);
      addTearDown(view.dispose);
      for (var i = 0; i < 100; i++) {
        PointerSample point(int j) => PointerSample(pointer: 7,
          device: device,
          position: i.isEven ? Offset(30 + j * 10.0, 80)
                            : Offset(80, 30 + j * 10.0),
          timeStamp: Duration(microseconds: i * 100 + j));
        if (i == 50) {
          input.handleDown(point(0));
          input.handleMove(point(1));
          input.handleCancel(7);
          expect(input.hasActiveTransaction, isFalse);
        }
        input.handleDown(point(0));
        for (var j = 1; j <= 10; j++) { input.handleMove(point(j)); }
        input.handleUp(point(11));
        expect(input.hasActiveTransaction, isFalse);
      }
      expect(commits, hasLength(100));
      for (var i = 0; i < commits.length; i++) {
        expect(commits[i].samples.every((p) => i.isEven
          ? p.position.dy == 80 : p.position.dx == 80), isTrue);
      }
    });
  }
  test('100 rapid strokes commit exactly once without waiting for a frame', () {
    final view = ViewportController();
    final editor = EditorController(Notebook.blank(width: 400, height: 400));
    final commits = <GestureAction>[];
    final input = InteractionCoordinator(
      viewport: view,
      onAction: (action) {
        if (action.kind != GestureActionKind.commit) return;
        commits.add(action);
        editor.addInk(
          action.samples
              .map((p) => InkPoint(p.position.dx, p.position.dy))
              .toList(),
          const BrushPreset(),
        );
      },
    );
    addTearDown(input.dispose);
    addTearDown(editor.dispose);
    addTearDown(view.dispose);
    for (var i = 0; i < 100; i++) {
      input.handleDown(sample(i + 1, i * 3, 10));
      input.handleMove(sample(i + 1, i * 3 + 1, 40));
      input.handleUp(sample(i + 1, i * 3 + 2, 40));
      expect(input.isPencilDown, isFalse);
    }
    expect(commits, hasLength(100));
    expect(editor.page.objects, hasLength(100));
    expect(commits.every((a) => a.samples.first.position.dx == 10), isTrue);
  });

  test(
    'replayed and out-of-order samples are ignored; equal-time motion survives',
    () {
      final view = ViewportController();
      final commits = <GestureAction>[];
      final input = InteractionCoordinator(
        viewport: view,
        onAction: (action) {
          if (action.kind == GestureActionKind.commit) commits.add(action);
        },
      );
      addTearDown(input.dispose);
      addTearDown(view.dispose);
      input.handleDown(sample(1, 0, 0));
      input.handleMove(sample(1, 10, 10));
      input.handleMove(sample(1, 10, 10)); // replay
      input.handleMove(sample(1, 5, 5)); // late coalesced point
      input.handleMove(
        sample(1, 10, 12),
      ); // low-resolution timestamp, real motion
      input.handleMove(sample(1, 10, 12).copyWith(pressure: .8));
      input.handleMove(sample(1, 20, 12)); // stationary hold is meaningful
      input.handleUp(
        sample(1, 15, 5),
      ); // stale lift closes, never adds a back-jump
      expect(commits.single.samples.map((p) => p.position.dx), [
        0,
        10,
        12,
        12,
        12,
      ]);
      expect(commits.single.samples.map((p) => p.timeStamp.inMicroseconds), [
        0,
        10,
        10,
        10,
        20,
      ]);
      expect(input.isPencilDown, isFalse);
    },
  );

  for (final failOn in [GestureActionKind.commit, GestureActionKind.cancel]) {
    test('throwing $failOn releases stylus and preserves committed ink', () {
      final view = ViewportController();
      final editor = EditorController(Notebook.blank(width: 400, height: 400));
      var fail = false;
      final input = InteractionCoordinator(
        viewport: view,
        onAction: (action) {
          if (fail && action.kind == failOn) {
            throw StateError('injected failure');
          }
          if (action.kind == GestureActionKind.commit) {
            editor.addInk([
              const InkPoint(10, 20),
              const InkPoint(30, 20),
            ], const BrushPreset());
          }
        },
      );
      addTearDown(input.dispose);
      addTearDown(editor.dispose);
      addTearDown(view.dispose);
      input.handleDown(sample(1, 0, 10));
      input.handleUp(sample(1, 1, 30));
      final original = editor.page.objects.single;
      fail = true;
      input.handleDown(sample(2, 2, 10));
      expect(() {
        if (failOn == GestureActionKind.commit) {
          input.handleUp(sample(2, 3, 30));
        } else {
          input.handleCancel(2);
        }
      }, throwsStateError);
      expect(input.isPencilDown, isFalse);
      expect(editor.page.objects.single, same(original));
      fail = false;
      input.handleDown(sample(3, 4, 10));
      input.handleUp(sample(3, 5, 30));
      expect(editor.page.objects, hasLength(2));
      expect(editor.page.objects.first, same(original));
    });
  }
}
