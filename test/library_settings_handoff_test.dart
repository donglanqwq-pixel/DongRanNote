import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/library_screen.dart';
import 'package:lightweight_notes/ui/settings_screen.dart';

void main() {
  testWidgets('phone settings waits for drawer dismissal and returns closed', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    await repo.saveSettings({libraryBackgroundSettingKey: null});
    final note = await repo.createNotebook('原稿');
    final workspace = find.byKey(
      const ValueKey('library-workspace'),
      skipOffstage: false,
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: buildNoteTheme(Brightness.light),
        home: LibraryScreen(repository: repo),
      ),
    );
    await tester.pumpAndSettle();
    for (var round = 0; round < 2; round++) {
      await tester.tap(find.byTooltip('打开导航'));
      await tester.pumpAndSettle();
      final drawer = find.byType(Drawer);
      final entry = find.byKey(const ValueKey('sidebar-settings'));
      await tester.ensureVisible(entry);
      await tester.pumpAndSettle();
      final underlay = tester.widget(workspace);
      await tester.tap(entry);
      var mountedFrame = -1;
      for (var frame = 0; frame < 60; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
        final settingsMounted = find
            .byType(SettingsScreen, skipOffstage: false)
            .evaluate()
            .isNotEmpty;
        final drawerMounted = drawer.evaluate().isNotEmpty;
        expect(drawerMounted && settingsMounted, false);
        if (settingsMounted && mountedFrame < 0) {
          mountedFrame = frame;
          expect(tester.widget(workspace), same(underlay));
        }
      }
      expect(mountedFrame, greaterThanOrEqualTo(0));
      await tester.pumpAndSettle();
      await tester.tap(find.text('双指轻点撤销'));
      await tester.pumpAndSettle();
      expect(repo.settings['twoFingerUndo'], round == 1);
      await repo.renameNotebook(note.id, '后台改名$round');
      await tester.pumpAndSettle();
      expect(find.text('后台改名$round', skipOffstage: false), findsNothing);
      await tester.tap(find.byTooltip('返回'));
      await tester.pumpAndSettle();
      expect(find.byType(SettingsScreen), findsNothing);
      expect(drawer, findsNothing);
      expect(find.text('后台改名$round'), findsOneWidget);
      expect(find.byTooltip('打开导航'), findsOneWidget);
    }
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await repo.close();
  });
}
