import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/interaction.dart';
import 'package:lightweight_notes/core/viewport.dart';

PointerSample p(
  int pointer,
  int t,
  double x, {
  InputDevice device = InputDevice.touch,
}) => PointerSample(
  pointer: pointer,
  position: Offset(x, 20),
  timeStamp: Duration(milliseconds: t),
  device: device,
);

void main() {
  test(
    'failed live edit cancels transaction, preserving committed strokes',
    () {
      final view = ViewportController();
      final editor = EditorController(Notebook.blank(width: 400, height: 400));
      editor.addInk([
        const InkPoint(10, 20),
        const InkPoint(40, 20),
      ], const BrushPreset());
      final original = editor.page.objects.single;
      final input = InteractionCoordinator(
        viewport: view,
        fingerTool: InputTool.eraser,
        onAction: (action) {
          if (action.kind == GestureActionKind.begin) editor.beginTransaction();
          if (action.kind == GestureActionKind.update) {
            editor.erase(
              [const Offset(10, 20), const Offset(40, 20)],
              radius: 5,
              wholeStroke: true,
            );
            throw StateError('failure after live edit');
          }
          if (action.kind == GestureActionKind.cancel) {
            editor.cancelTransaction();
          }
        },
      );
      addTearDown(input.dispose);
      addTearDown(editor.dispose);
      addTearDown(view.dispose);
      input.handleDown(p(1, 0, 10));
      expect(() => input.handleMove(p(1, 20, 40)), throwsStateError);
      expect(editor.hasTransaction, isFalse);
      expect(editor.page.objects.single, same(original));
      expect(input.fingerState, FingerState.idle);
    },
  );
  for (final device in [InputDevice.touch, InputDevice.stylus]) {
    for (final failure in [
      GestureActionKind.begin,
      GestureActionKind.update,
      GestureActionKind.commit,
      GestureActionKind.cancel,
    ]) {
      test('$device $failure failure clears input and permits next stroke', () {
        final viewport = ViewportController();
        var fail = true;
        final actions = <GestureAction>[];
        final input = InteractionCoordinator(
          viewport: viewport,
          fingerTool: InputTool.eraser,
          onAction: (action) {
            if (fail && action.kind == failure) throw StateError('injected');
            actions.add(action);
          },
        );
        addTearDown(input.dispose);
        addTearDown(viewport.dispose);
        expect(() {
          input.handleDown(p(1, 0, 10, device: device));
          input.handleMove(p(1, 20, 50, device: device));
          if (failure == GestureActionKind.cancel) {
            input.handleCancel(1);
          } else {
            input.handleUp(p(1, 30, 50, device: device));
          }
        }, throwsStateError);
        expect(input.fingerState, FingerState.idle);
        expect(input.isPencilDown, isFalse);
        expect(input.hasActiveTransaction, isFalse);
        // Tails from the failed gesture cannot resurrect it.
        input.handleMove(p(1, 40, 60, device: device));
        input.handleUp(p(1, 50, 60, device: device));
        fail = false;
        actions.clear();
        input.handleDown(p(2, 60, 10, device: device));
        input.handleMove(p(2, 70, 40, device: device));
        input.handleUp(p(2, 80, 40, device: device));
        expect(
          actions.where((a) => a.kind == GestureActionKind.commit),
          hasLength(1),
        );
      });
    }
  }
  for (final failure in [
    GestureActionKind.tap,
    GestureActionKind.undo,
    GestureActionKind.redo,
  ]) {
    test('finger $failure exception permits a fresh contact', () {
      final view = ViewportController();
      var fail = true;
      var taps = 0;
      final input = InteractionCoordinator(
        viewport: view,
        fingerTool: InputTool.lasso,
        onAction: (action) {
          if (fail && action.kind == failure) throw StateError('injected');
          if (action.kind == GestureActionKind.tap) taps++;
        },
      );
      addTearDown(input.dispose);
      addTearDown(view.dispose);
      expect(() {
        input.handleDown(p(1, 0, 10));
        if (failure != GestureActionKind.tap) input.handleDown(p(2, 1, 20));
        if (failure == GestureActionKind.redo) input.handleDown(p(3, 2, 30));
        input.handleUp(p(1, 10, 10));
        if (failure != GestureActionKind.tap) input.handleUp(p(2, 11, 20));
        if (failure == GestureActionKind.redo) input.handleUp(p(3, 12, 30));
      }, throwsStateError);
      expect(input.fingerState, FingerState.idle);
      expect(input.hasActiveTransaction, isFalse);
      fail = false;
      input.handleDown(p(4, 20, 10));
      input.handleUp(p(4, 30, 10));
      expect(taps, 1);
    });
  }
}
