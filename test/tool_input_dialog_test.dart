import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/interaction.dart';
import 'package:lightweight_notes/ui/note_dialog.dart';
import 'package:lightweight_notes/ui/tool_input_dialog.dart';

void main() {
  for (final action in ['apply', 'barrier', 'back']) {
    testWidgets(
      '$action after changing pencil leaves only an explicit result',
      (tester) async {
        ToolInputChoice? result;
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  result = await showToolInputDialog(
                    context,
                    pencil: InputTool.lasso,
                    finger: InputTool.move,
                  );
                },
                child: const Text('open'),
              ),
            ),
          ),
        );
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('Pencil / 鼠标')));
        await tester.pumpAndSettle();
        expect(find.text('禁用单指'), findsNothing);
        await tester.tap(find.text('橡皮擦').last);
        await tester.pumpAndSettle();
        if (action == 'apply') {
          await tester.tap(find.text('应用'));
        } else if (action == 'back') {
          Navigator.of(tester.element(find.byType(NoteDialog))).pop();
        } else {
          await tester.tapAt(const Offset(2, 2));
        }
        await tester.pumpAndSettle();
        if (action == 'apply') {
          expect(result?.pencil, InputTool.eraser);
          expect(result?.finger, InputTool.move);
        } else {
          expect(result, isNull);
        }
        expect(find.byType(NoteDialog), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
