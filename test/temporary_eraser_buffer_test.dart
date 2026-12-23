import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/interaction.dart';

void main() {
  testWidgets('temporary eraser restores exactly 400 ms after lift', (
    tester,
  ) async {
    final tool = TemporaryEraserController(initialTool: InputTool.lasso);
    addTearDown(tool.dispose);
    final switches = <InputTool>[];
    tool.onDoubleTapSwitch = switches.add;
    tool.doubleTap();
    expect(tool.beginStroke(), InputTool.eraser);
    tool.endStroke();
    expect(tool.tool, InputTool.eraser);
    await tester.pump(const Duration(milliseconds: 399));
    expect(tool.tool, InputTool.eraser);
    expect(switches, [InputTool.eraser]);
    await tester.pump(const Duration(milliseconds: 1));
    expect(tool.tool, InputTool.lasso);
    expect(switches, [InputTool.eraser, InputTool.lasso]);
  });

  testWidgets('new contact cancels expiry and last lift restarts the buffer', (
    tester,
  ) async {
    final tool = TemporaryEraserController();
    addTearDown(tool.dispose);
    tool.doubleTap();
    tool.beginStroke();
    tool.endStroke();
    await tester.pump(const Duration(milliseconds: 399));
    expect(tool.beginStroke(), InputTool.eraser);
    await tester.pump(const Duration(seconds: 2));
    expect(tool.tool, InputTool.eraser);
    tool.endStroke();
    await tester.pump(const Duration(milliseconds: 399));
    expect(tool.tool, InputTool.eraser);
    await tester.pump(const Duration(milliseconds: 1));
    expect(tool.tool, InputTool.pen);
  });

  testWidgets('manual eraser selection cancels automatic restoration', (
    tester,
  ) async {
    final tool = TemporaryEraserController(initialTool: InputTool.move);
    addTearDown(tool.dispose);
    tool.doubleTap();
    tool.beginStroke();
    tool.endStroke();
    await tester.pump(const Duration(milliseconds: 300));
    tool.select(InputTool.eraser);
    await tester.pump(const Duration(seconds: 1));
    expect(tool.isTemporary, isFalse);
    expect(tool.beginStroke(), InputTool.eraser);
    tool.endStroke();
    await tester.pump(const Duration(seconds: 1));
    expect(tool.tool, InputTool.eraser);
    tool.doubleTap();
    expect(tool.tool, InputTool.move);
  });

  testWidgets('explicit double tap cancels the buffer without a late switch', (
    tester,
  ) async {
    final tool = TemporaryEraserController(initialTool: InputTool.lasso);
    addTearDown(tool.dispose);
    tool.doubleTap();
    tool.beginStroke();
    tool.endStroke();
    await tester.pump(const Duration(milliseconds: 300));
    tool.doubleTap();
    expect(tool.tool, InputTool.lasso);
    tool.doubleTap();
    await tester.pump(const Duration(seconds: 2));
    expect(tool.tool, InputTool.eraser);
  });

  testWidgets('cancellation restores immediately and disposal clears expiry', (
    tester,
  ) async {
    final tool = TemporaryEraserController();
    tool.doubleTap();
    tool.beginStroke();
    tool.cancel();
    expect(tool.tool, InputTool.pen);
    tool.doubleTap();
    tool.beginStroke();
    tool.endStroke();
    tool.dispose();
    await tester.pump(const Duration(seconds: 1));
    expect(tester.takeException(), isNull);
  });
}
