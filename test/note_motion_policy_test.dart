import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/ui/menu_motion.dart';
import 'package:lightweight_notes/ui/note_binding.dart';
import 'package:material_ui/material_ui.dart';

class _MotionBinding extends AutomatedTestWidgetsFlutterBinding
    with NoteMotionPolicy {}

void main() {
  _MotionBinding();

  testWidgets('application policy preserves explicit and implicit timing', (
    tester,
  ) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    expect(SemanticsBinding.instance.disableAnimations, isFalse);
    var changed = false;
    late StateSetter update;
    await tester.pumpWidget(
      MaterialApp(
        home: StatefulBuilder(
          builder: (_, setState) {
            update = setState;
            return Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  AnimatedContainer(
                    key: const ValueKey('implicit'),
                    duration: const Duration(milliseconds: 220),
                    width: changed ? 200 : 100,
                    height: 30,
                  ),
                  NoteContentTransition(
                    child: Text(changed ? 'B' : 'A', key: ValueKey(changed)),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
    update(() => changed = true);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 110));
    expect(
      tester.getSize(find.byKey(const ValueKey('implicit'))).width,
      inExclusiveRange(100, 200),
    );
    expect(find.text('A'), findsOneWidget);
    expect(find.text('B'), findsOneWidget);
    final fades = tester.widgetList<FadeTransition>(
      find.descendant(
        of: find.byType(NoteContentTransition),
        matching: find.byType(FadeTransition),
      ),
    );
    expect(
      fades.where((fade) => fade.opacity.value > 0 && fade.opacity.value < 1),
      hasLength(2),
    );
    await tester.pumpAndSettle();
    expect(tester.getSize(find.byKey(const ValueKey('implicit'))).width, 200);
    expect(find.text('A'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
