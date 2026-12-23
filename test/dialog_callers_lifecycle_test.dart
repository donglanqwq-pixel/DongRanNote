import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/ui/editor_dialogs.dart';
import 'package:lightweight_notes/ui/new_note_dialog.dart';
import 'package:lightweight_notes/ui/note_dialog.dart';

void main() {
  {
    for (final textDialog in [false, true]) {
      testWidgets(
        '${textDialog ? 'text' : 'new note'} result waits for removal '
        'with complete exit',
        (tester) async {
          var completed = false;
          Object? result;
          await tester.pumpWidget(
            MaterialApp(
              home: Builder(
                builder: (context) => Scaffold(
                  body: TextButton(
                    onPressed: () async {
                      result = textDialog
                          ? await showTextDialog(context)
                          : await showNewNoteDialog(context, const []);
                      completed = true;
                    },
                    child: const Text('Open'),
                  ),
                ),
              ),
            ),
          );
          await tester.tap(find.text('Open'));
          await tester.pumpAndSettle();
          await tester.enterText(
            find.byKey(ValueKey(textDialog ? 'text-content' : 'new-note-name')),
            'Lifecycle result',
          );
          await tester.tap(find.text(textDialog ? '完成' : '开始写'));
          await tester.pump();
          expect(completed, isFalse);
          expect(find.byType(NoteDialog), findsOneWidget);
          await tester.pump(const Duration(milliseconds: 60));
          expect(completed, isFalse);
          expect(find.byType(NoteDialog), findsOneWidget);
          await tester.pumpAndSettle();
          expect(completed, isTrue);
          expect(find.byType(NoteDialog), findsNothing);
          if (textDialog) {
            expect((result as NoteObject).text, 'Lifecycle result');
          } else {
            expect(result, 'Lifecycle result');
          }
          expect(tester.takeException(), isNull);
        },
      );
    }
  }
}
