import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/ui/common.dart';

void main() {
  testWidgets('tool click and long press remain distinct', (tester) async {
    var taps = 0;
    var holds = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ToolButton(
            icon: Icons.edit,
            label: 'Pen',
            onPressed: () => taps++,
            onLongPress: () => holds++,
          ),
        ),
      ),
    );
    await tester.tap(find.byTooltip('Pen'));
    await tester.pumpAndSettle();
    expect(taps, 1);
    expect(holds, 0);
    await tester.longPress(find.byTooltip('Pen'));
    await tester.pumpAndSettle();
    expect(taps, 1);
    expect(holds, 1);
  });

  testWidgets('disabled tool ignores both click and long press', (
    tester,
  ) async {
    var holds = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ToolButton(
            icon: Icons.edit,
            label: 'Pen',
            onLongPress: () => holds++,
          ),
        ),
      ),
    );
    await tester.tap(find.byTooltip('Pen'));
    await tester.longPress(find.byTooltip('Pen'));
    await tester.pumpAndSettle();
    expect(holds, 0);
  });
}
