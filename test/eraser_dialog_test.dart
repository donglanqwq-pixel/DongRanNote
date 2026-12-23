import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/ui/eraser_dialog.dart';
import 'package:lightweight_notes/ui/note_dialog.dart';

void main() {
  for (final radius in [.1, 9.0, 200.0]) {
    testWidgets('opening and applying preserves radius $radius', (
      tester,
    ) async {
      Map<String, dynamic>? result;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                result = await showEraserDialog(context, {
                  'eraserRadius': radius,
                  'eraserMode': 'whole',
                });
              },
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(tester.widget<Slider>(find.byType(Slider)).value, radius);
      await tester.tap(find.text('应用'));
      await tester.pumpAndSettle();
      expect(result, {'eraserRadius': radius, 'eraserMode': 'whole'});
      expect(tester.takeException(), isNull);
    });
  }
  for (final dismiss in ['barrier', 'back']) {
    testWidgets('$dismiss discards changed radius', (tester) async {
      Map<String, dynamic>? result;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                result = await showEraserDialog(context, {});
              },
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      tester.widget<Slider>(find.byType(Slider)).onChanged!(40);
      await tester.pump();
      if (dismiss == 'back') {
        Navigator.of(tester.element(find.byType(NoteDialog))).pop();
      } else {
        await tester.tapAt(const Offset(2, 2));
      }
      await tester.pumpAndSettle();
      expect(result, isNull);
      expect(find.byType(NoteDialog), findsNothing);
    });
  }
}
