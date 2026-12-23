import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/ui/menu_motion.dart';

void main() {
  for (final replace in [false, true]) {
    testWidgets(
      'shared motion cancels an already held button replace=$replace',
      (tester) async {
        var visible = true;
        var pressed = 0;
        late StateSetter update;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: StatefulBuilder(
                builder: (_, setState) {
                  update = setState;
                  final command = TextButton(
                    key: ValueKey(visible),
                    onPressed: () => pressed++,
                    child: Text(visible ? 'A' : 'B'),
                  );
                  return Center(
                    child: replace
                        ? NoteContentTransition(child: command)
                        : NotePresence(visible: visible, child: command),
                  );
                },
              ),
            ),
          ),
        );
        final pointer = await tester.startGesture(
          tester.getCenter(find.text('A')),
        );
        update(() => visible = false);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 40));
        await pointer.up();
        await tester.pumpAndSettle();
        expect(pressed, 0);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      },
    );
  }
  for (final axis in [null, Axis.horizontal, Axis.vertical]) {
    testWidgets('shared presence retains exit, reverses and removes $axis', (
      tester,
    ) async {
      var visible = true;
      var text = '原内容';
      var dismissed = 0;
      late StateSetter update;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (_, setState) {
                update = setState;
                return Align(
                  alignment: Alignment.topLeft,
                  child: NotePresence(
                    visible: visible,
                    axis: axis,
                    onDismissed: () => dismissed++,
                    child: SizedBox(
                      width: 100,
                      height: 60,
                      child: TextButton(onPressed: () {}, child: Text(text)),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      );
      double alpha() => tester
          .widget<FadeTransition>(
            find.descendant(
              of: find.byType(NotePresence),
              matching: find.byType(FadeTransition),
            ),
          )
          .opacity
          .value;
      update(() {
        visible = false;
        text = '替换内容';
      });
      await tester.pump();
      expect(find.text('原内容'), findsOneWidget);
      expect(find.text('替换内容'), findsNothing);
      expect(
        tester
            .widget<IgnorePointer>(
              find.descendant(
                of: find.byType(NotePresence),
                matching: find.byType(IgnorePointer),
              ),
            )
            .ignoring,
        isTrue,
      );
      await tester.pump(const Duration(milliseconds: 80));
      final exiting = alpha();
      expect(exiting, inExclusiveRange(0, 1));
      update(() => visible = true);
      await tester.pump();
      expect(alpha(), closeTo(exiting, .0001));
      expect(find.text('替换内容'), findsOneWidget);
      await tester.pumpAndSettle();
      expect(alpha(), 1);
      update(() => visible = false);
      await tester.pumpAndSettle();
      expect(find.byType(TextButton), findsNothing);
      expect(dismissed, 1);
      await tester.pumpWidget(const SizedBox());
      expect(tester.takeException(), isNull);
    });
  }
}
