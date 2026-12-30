import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/ui/settings_screen.dart';

void main() {
  testWidgets('about and licenses use the published app version', (
    tester,
  ) async {
    final specification = File('pubspec.yaml').readAsStringSync();
    final version = RegExp(
      r'^version:\s*([^+\s]+)',
      multiLine: true,
    ).firstMatch(specification)!.group(1)!;
    final repository = await LibraryRepository.open(
      store: MemoryKeyValueStore(),
    );
    await tester.pumpWidget(
      MaterialApp(home: SettingsScreen(repository: repository)),
    );
    await tester.pumpAndSettle();
    final about = find.text('冬冉Note · $version');
    await tester.scrollUntilVisible(
      about,
      400,
      scrollable: find.byType(Scrollable).first,
    );
    expect(about, findsOneWidget);
    await tester.pumpAndSettle();
    final licenses = find.text('开源许可');
    await tester.scrollUntilVisible(
      licenses,
      100,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(licenses);
    await tester.pumpAndSettle();
    expect(
      tester.widget<LicensePage>(find.byType(LicensePage)).applicationVersion,
      version,
    );
    expect(File('README.md').readAsStringSync(), contains('当前版本：$version。'));
    await tester.pumpWidget(const SizedBox());
    await repository.close();
  });
}
