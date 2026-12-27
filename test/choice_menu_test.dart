import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/note_menu.dart';
import 'package:lightweight_notes/ui/setting_choice.dart';

Finder get _menu => find.byKey(const ValueKey('note-command-menu-entries'));
Finder get _scroll =>
    find.descendant(of: _menu, matching: find.byType(SingleChildScrollView));
Finder _row(int index) => find.descendant(
  of: _menu,
  matching: find.widgetWithText(TextButton, 'Option $index'),
);

void main() {
  for (final brightness in Brightness.values) {
    testWidgets(
      'choice shows five rows and reopens at the latest value ${brightness.name}',
      (tester) async {
        tester.view.physicalSize = const Size(1000, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        var value = 8;
        await tester.pumpWidget(
          MaterialApp(
            theme: buildNoteTheme(brightness),
            home: Scaffold(
              body: StatefulBuilder(
                builder: (context, setState) => Center(
                  child: SizedBox(
                    width: 360,
                    child: SettingChoice<int>(
                      label: 'Choice',
                      valueLabel: 'Current $value',
                      currentValue: value,
                      itemBuilder: (_) => [
                        for (var i = 0; i < 12; i++)
                          PopupMenuItem(
                            value: i,
                            enabled: i != 1,
                            child: Text('Option $i'),
                          ),
                      ],
                      onSelected: (next) => setState(() => value = next),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Current 8'));
        await tester.pumpAndSettle();
        final viewport = tester.getRect(_scroll);
        final row = tester.getRect(_row(8));
        expect(row.top, greaterThanOrEqualTo(viewport.top));
        expect(row.bottom, lessThanOrEqualTo(viewport.bottom));
        expect(
          viewport.height,
          closeTo(tester.getSize(_row(8)).height * 5 + 16, .1),
        );
        expect(
          tester.widget<SingleChildScrollView>(_scroll).controller!.offset,
          greaterThan(0),
        );
        await tester.tap(_row(9));
        await tester.pumpAndSettle();
        expect(value, 9);
        await tester.tap(find.text('Current 9'));
        await tester.pumpAndSettle();
        expect(
          tester.getRect(_scroll).contains(tester.getCenter(_row(9))),
          isTrue,
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        expect(
          tester.getRect(_scroll).contains(tester.getCenter(_row(0))),
          isTrue,
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        expect(
          tester.getRect(_scroll).contains(tester.getCenter(_row(2))),
          isTrue,
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pumpAndSettle();
        expect(
          tester.getRect(_scroll).contains(tester.getCenter(_row(0))),
          isTrue,
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(value, 0);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('ordinary commands are not limited to five rows', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 240,
              child: noteCommandMenuEntries<int>(
                entries: [
                  for (var i = 0; i < 9; i++)
                    PopupMenuItem(value: i, child: Text('Option $i')),
                ],
                onSelected: (_) {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      tester.getSize(_scroll).height,
      greaterThan(tester.getSize(_row(0)).height * 5),
    );
    expect(
      tester
          .state<ScrollableState>(
            find.descendant(of: _scroll, matching: find.byType(Scrollable)),
          )
          .position
          .maxScrollExtent,
      0,
    );
  });

  testWidgets(
    'wrapped large choices preserve text, insets, and selected visibility in a short viewport',
    (tester) async {
      tester.view.physicalSize = const Size(280, 600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildNoteTheme(Brightness.dark),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: const TextScaler.linear(1.8),
              padding: const EdgeInsets.only(top: 28, bottom: 20),
              viewInsets: const EdgeInsets.only(bottom: 120),
            ),
            child: child!,
          ),
          home: Scaffold(
            body: Align(
              alignment: Alignment.topCenter,
              child: SettingChoice<int>(
                label: 'Font',
                valueLabel: 'Current',
                currentValue: 7,
                itemBuilder: (_) => [
                  for (var i = 0; i < 10; i++)
                    PopupMenuItem(
                      value: i,
                      child: Text('Long font option number $i'),
                    ),
                ],
                onSelected: (_) {},
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Current'));
      await tester.pumpAndSettle();
      final viewport = tester.getRect(_scroll);
      expect(viewport.top, greaterThanOrEqualTo(40));
      expect(viewport.bottom, lessThanOrEqualTo(468));
      final text = find.descendant(
        of: _menu,
        matching: find.text('Long font option number 7'),
      );
      expect(viewport.contains(tester.getCenter(text)), isTrue);
      expect(tester.getSize(text).height, greaterThan(30));
      expect(tester.widget<Text>(text).maxLines, isNull);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('one choice keeps the existing single-row geometry', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 180,
              child: noteCommandMenuEntries<int>(
                isChoice: true,
                currentValue: 1,
                minimumSingleItemHeight: 58,
                entries: const [
                  PopupMenuItem(value: 1, child: Text('Option 1')),
                ],
                onSelected: (_) {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.getSize(_scroll).height, 58);
    expect(
      tester.widget<SingleChildScrollView>(_scroll).padding,
      EdgeInsets.zero,
    );
    expect(tester.takeException(), isNull);
  });
}
