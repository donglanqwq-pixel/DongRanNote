import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/ui/common.dart';
import 'package:lightweight_notes/ui/note_dialog.dart';

void main() {
  testWidgets('dialog result waits for its exit before opening the next step', (
    tester,
  ) async {
    var returned = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                final result = await requestText(
                  context,
                  'Step one',
                  multiline: true,
                );
                returned = true;
                if (result != null && context.mounted) {
                  await confirmAction(context, 'Step two', 'Continue?');
                }
              },
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'name');
    await tester.tap(find.text('确定'));
    await tester.pump();
    expect(returned, isFalse, reason: 'the first surface is still exiting');
    expect(find.text('Step two'), findsNothing);
    await tester.pumpAndSettle();
    expect(returned, isTrue);
    expect(find.text('Step one'), findsNothing);
    expect(find.text('Step two'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('exiting dialog content cannot be tapped or focused', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => requestText(context, 'Input', multiline: true),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'name');
    await tester.tap(find.text('确定'));
    await tester.pump(const Duration(milliseconds: 16));
    expect(find.byType(NoteDialog), findsOneWidget);
    expect(find.text('确定').hitTestable(), findsNothing);
    expect(find.byType(TextField).hitTestable(), findsNothing);
    final field = tester.widget<EditableText>(find.byType(EditableText));
    expect(field.focusNode.canRequestFocus, isFalse);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
