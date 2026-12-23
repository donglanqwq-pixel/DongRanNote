import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:lightweight_notes/ui/library_selection_summary.dart';

void main() {
  Future<void> show(WidgetTester tester, int notes, int folders) =>
      tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: Row(
                children: [
                  LibrarySelectionSummary(notes: notes, folders: folders),
                  TextButton(
                    key: const ValueKey('action'),
                    onPressed: () {},
                    child: const Text('全选'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

  testWidgets('selection summary shows only nonzero icon counts', (
    tester,
  ) async {
    await show(tester, 1, 0);
    expect(find.byIcon(LucideIcons.fileText), findsOneWidget);
    expect(find.byIcon(LucideIcons.folder), findsNothing);
    expect(find.text('1'), findsOneWidget);
    expect(find.text('0'), findsNothing);
    expect(find.textContaining('本笔记'), findsNothing);
    await show(tester, 0, 2);
    await tester.pumpAndSettle();
    expect(find.byIcon(LucideIcons.fileText), findsNothing);
    expect(find.byIcon(LucideIcons.folder), findsOneWidget);
    expect(find.text('2'), findsOneWidget);
    expect(find.text('·'), findsNothing);
  });

  testWidgets(
    'counts and following actions move continuously in both directions',
    (tester) async {
      await show(tester, 1, 0);
      final action = find.byKey(const ValueKey('action'));
      final start = tester.getTopLeft(action).dx;
      await show(tester, 1, 2);
      await tester.pump(const Duration(milliseconds: 70));
      final middle = tester.getTopLeft(action).dx;
      await tester.pumpAndSettle();
      final end = tester.getTopLeft(action).dx;
      expect(middle, greaterThan(start));
      expect(middle, lessThan(end));
      await show(tester, 0, 0);
      await tester.pump(const Duration(milliseconds: 70));
      final leaving = tester.getTopLeft(action).dx;
      expect(leaving, greaterThan(0));
      expect(leaving, lessThan(end));
      expect(find.text('0'), findsNothing);
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(action).dx, 0);
      expect(find.byType(Icon), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'digit width changes animate and quick reversal retains the current frame',
    (tester) async {
      await show(tester, 9, 0);
      final action = find.byKey(const ValueKey('action'));
      final start = tester.getTopLeft(action).dx;
      await show(tester, 100, 0);
      await tester.pump(const Duration(milliseconds: 80));
      final middle = tester.getTopLeft(action).dx;
      expect(middle, greaterThan(start));
      await show(tester, 9, 0);
      expect(tester.getTopLeft(action).dx, middle);
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(action).dx, start);
      expect(find.text('100'), findsNothing);
    },
  );
}
