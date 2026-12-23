import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/ui/note_dialog_route.dart';
import 'package:lightweight_notes/ui/toolbar_popover.dart';

void main() {
  for (final anchored in [false, true]) {
    testWidgets('Escape uses guarded back for anchored=$anchored', (
      tester,
    ) async {
      final busy = ValueNotifier(true);
      var completed = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              child: const Text('open'),
              onPressed: () async {
                await showNoteDialog<void>(
                  context: context,
                  barrierDismissible: false,
                  anchor: anchored ? const Rect.fromLTWH(20, 20, 44, 44) : null,
                  builder: (_) => ValueListenableBuilder<bool>(
                    valueListenable: busy,
                    builder: (_, value, child) =>
                        PopScope(canPop: !value, child: child!),
                    child: const SizedBox(
                      width: 200,
                      height: 120,
                      child: Material(child: TextField(autofocus: true)),
                    ),
                  ),
                );
                completed = true;
              },
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsOneWidget);
      expect(completed, isFalse);
      busy.value = false;
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsNothing);
      expect(completed, isTrue);
      await tester.pumpWidget(const SizedBox());
      busy.dispose();
    });
  }

  testWidgets('hosted panel Escape preserves its busy operation', (
    tester,
  ) async {
    final busy = ValueNotifier(true);
    var closed = 0;
    final session = ToolbarPopoverSession(
      anchor: GlobalKey(),
      onClose: () => closed++,
      builder: (_) => ValueListenableBuilder<bool>(
        valueListenable: busy,
        builder: (_, value, child) =>
            ToolbarPopoverBackScope(canPop: !value, child: child!),
        child: const TextField(autofocus: true),
      ),
    );
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: session.content())),
    );
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(closed, 0);
    expect(session.isOpen, isTrue);
    busy.value = false;
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(closed, 1);
    await tester.pumpWidget(const SizedBox());
    await session.result;
    busy.dispose();
  });
}
