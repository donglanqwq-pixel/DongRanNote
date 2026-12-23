import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/interaction.dart';
import 'package:lightweight_notes/core/viewport.dart';


void main() {
  test('review: finger commit exception releases contact', () {
    final viewport = ViewportController();
    final input = InteractionCoordinator(
      viewport: viewport,
      fingerTool: InputTool.pen,
      onAction: (action) {
        if (action.kind == GestureActionKind.commit) {
          throw StateError('injected');
        }
      },
    );
    PointerSample s(int time, double x) => PointerSample(
      pointer: 1,
      device: InputDevice.touch,
      position: Offset(x, 20),
      timeStamp: Duration(milliseconds: time),
    );
    input.handleDown(s(0, 10));
    input.handleMove(s(40, 50));
    expect(() => input.handleUp(s(50, 50)), throwsStateError);
    expect(input.fingerState, FingerState.idle);
    input.dispose();
    viewport.dispose();
  });
  test('review: stale touch lift cannot move tap target backwards', () {
    final viewport = ViewportController();
    final actions = <GestureAction>[];
    final input = InteractionCoordinator(
      viewport: viewport,
      fingerTool: InputTool.lasso,
      onAction: actions.add,
    );
    PointerSample s(int time, double x) => PointerSample(
      pointer: 1,
      device: InputDevice.touch,
      position: Offset(x, 20),
      timeStamp: Duration(milliseconds: time),
    );
    input.handleDown(s(100, 10));
    input.handleMove(s(110, 11));
    input.handleUp(s(105, 300));
    final tap = actions.singleWhere((a) => a.kind == GestureActionKind.tap);
    expect(tap.sample!.position.dx, 11);
    input.dispose();
    viewport.dispose();
  });
}
