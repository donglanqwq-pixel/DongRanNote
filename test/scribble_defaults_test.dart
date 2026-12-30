import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/scribble.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/ui/settings_screen.dart' as settings;
import 'package:lightweight_notes/ui/setting_choice.dart';

void main() {
  test(
    'missing sensitivity uses standard; explicit choices retain their meaning',
    () {
      expect(defaultScribbleSensitivity, ScribbleSensitivity.standard);
      expect(resolveScribbleSensitivity(null), ScribbleSensitivity.standard);
      for (final mode in ScribbleSensitivity.values) {
        expect(resolveScribbleSensitivity(mode), mode);
        expect(resolveScribbleSensitivity(mode.name), mode);
      }
    },
  );

  test('implicit classifier mode is standard, not conservative', () {
    final recognizer = ScribbleEraseRecognizer.load(
      File('assets/models/model_config.json').readAsStringSync(),
    );
    final path = List.generate(6, (i) => Offset(i.isEven ? 0 : 100, i * 2.0));
    final normal = recognizer.classify(
      path,
      sensitivity: ScribbleSensitivity.standard,
    );
    final conservative = recognizer.classify(
      path,
      sensitivity: ScribbleSensitivity.conservative,
    );
    expect(normal.isErase, isTrue);
    expect(conservative.isErase, isFalse);
    expect(recognizer.classify(path).isErase, normal.isErase);
  });

  for (final explicit in [null, 'conservative', 'sensitive']) {
    testWidgets(
      'settings reflect default without overwriting explicit $explicit',
      (tester) async {
        final store = MemoryKeyValueStore();
        final repo = await LibraryRepository.open(store: store);
        if (explicit != null) {
          await repo.saveSettings({'scribbleSensitivity': explicit});
        }
        await tester.pumpWidget(
          MaterialApp(home: settings.SettingsScreen(repository: repo)),
        );
        await tester.pumpAndSettle();
        final choice = find.text('灵敏度');
        await tester.scrollUntilVisible(
          choice,
          250,
          scrollable: find
              .descendant(
                of: find.byType(settings.SettingsScreen),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        await tester.pumpAndSettle();
        final row = find.ancestor(
          of: choice,
          matching: find.byType(SettingChoice<String>),
        );
        final expected = explicit == 'conservative'
            ? '保守'
            : explicit == 'sensitive'
            ? '灵敏'
            : '普通';
        expect(
          find.descendant(of: row, matching: find.text(expected)),
          findsOneWidget,
        );
        expect(repo.settings['scribbleSensitivity'], explicit);
        expect(find.textContaining('保守规则'), findsNothing);
        if (explicit != null) {
          await tester.tap(
            find.descendant(of: row, matching: find.text(expected)),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.text('普通').last);
          await tester.pumpAndSettle();
          expect(repo.settings['scribbleSensitivity'], 'standard');
        }
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
        await repo.close();
        final reopened = await LibraryRepository.open(store: store);
        expect(
          reopened.settings['scribbleSensitivity'],
          explicit == null ? null : 'standard',
        );
        expect(
          resolveScribbleSensitivity(reopened.settings['scribbleSensitivity']),
          ScribbleSensitivity.standard,
        );
        await reopened.close();
      },
    );
  }
}
