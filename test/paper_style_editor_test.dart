import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/ui/paper_style_controls.dart';

void main() {
  testWidgets('paper style template menu and custom size remain editable', (
    tester,
  ) async {
    var value = PaperStyle(
      width: 800,
      height: 600,
      kind: BackgroundKind.grid,
      color: 0xffeee8f0,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: SizedBox(
              width: 340,
              child: StatefulBuilder(
                builder: (context, setState) => PaperStyleControls(
                  value: value,
                  onChanged: (next) async {
                    setState(() => value = next);
                    return true;
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('paper-kind-menu')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('card-menu-items')), findsOneWidget);
    await tester.tap(find.text('点阵').last);
    await tester.pumpAndSettle();
    expect(value.kind, BackgroundKind.dots);
    expect(value.color, 0xffeee8f0);
    expect(value.width, 800);
    expect(value.height, 600);

    final width = find.byKey(const ValueKey('paper-width'));
    final height = find.byKey(const ValueKey('paper-height'));
    await tester.enterText(width, '10');
    await tester.tap(find.text('应用尺寸'));
    await tester.pumpAndSettle();
    expect(find.text('尺寸须为 30–20000 pt'), findsOneWidget);
    expect(value.width, 800);
    expect(value.height, 600);

    await tester.enterText(width, '200');
    await tester.enterText(height, '300');
    await tester.tap(find.text('应用尺寸'));
    await tester.pumpAndSettle();
    expect(value.width, 200);
    expect(value.height, 300);
    expect(value.kind, BackgroundKind.dots);
    expect(value.color, 0xffeee8f0);
    expect(find.text('尺寸须为 30–20000 pt'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
