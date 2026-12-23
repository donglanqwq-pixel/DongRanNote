import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/ui/utility_section.dart';

void main() {
  testWidgets('section animates size and retains state across reopening', (
    tester,
  ) async {
    var expanded = false;
    late StateSetter update;
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(),
          child: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                update = setState;
                return SizedBox(
                  width: 320,
                  child: UtilitySection(
                    icon: LucideIcons.settings,
                    label: 'Section',
                    expanded: expanded,
                    onPressed: () => setState(() => expanded = !expanded),
                    child: const TextField(key: ValueKey('retained-input')),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(TextField, skipOffstage: false), findsNothing);
    final collapsed = tester.getSize(find.byType(UtilitySection)).height;
    for (var i = 0; i < 3; i++) {
      update(() => expanded = true);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(
        tester.getSize(find.byType(UtilitySection)).height,
        greaterThan(collapsed),
      );
      await tester.enterText(
        find.byKey(const ValueKey('retained-input')),
        'retained',
      );
      update(() => expanded = false);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(tester.getSize(find.byType(UtilitySection)).height, collapsed);
      expect(find.byKey(const ValueKey('retained-input')), findsNothing);
      expect(find.text('retained', skipOffstage: false), findsOneWidget);
    }
  });
}
