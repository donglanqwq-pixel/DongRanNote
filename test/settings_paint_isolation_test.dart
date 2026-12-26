import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/menu_motion.dart';
import 'package:lightweight_notes/ui/note_menu.dart';
import 'package:lightweight_notes/ui/settings_screen.dart';

void main() {
  testWidgets('drawer glass animation retains the settings foreground paint', (
    tester,
  ) async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    final motion = AnimationController(
      vsync: tester,
      duration: const Duration(milliseconds: 180),
      value: 1,
    );
    addTearDown(motion.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildNoteTheme(Brightness.light),
        home: NoteMotionInteraction(
          enabled: true,
          motion: motion,
          child: SlideTransition(
            position: Tween<Offset>(
              begin: const Offset(-1, 0),
              end: Offset.zero,
            ).animate(motion),
            child: NoteGlassSurface(
              backgroundBlurSigma: 60,
              child: SettingsScreen(repository: repo, onClose: () {}),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final foreground = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('settings-foreground')),
    );
    final layer = foreground.debugLayer!;
    foreground.debugResetMetrics();
    motion.reverse();
    await tester.pump();
    for (var frame = 0; frame < 8; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(motion.value, inExclusiveRange(0, 1));
    // Composited filter/transform updates may avoid paint entirely. Also
    // exercise a dirty material ancestor, where the boundary must isolate
    // the foreground's recorded paint rather than merely reuse its layer.
    foreground.parent!.markNeedsPaint();
    await tester.pump();
    expect(foreground.debugLayer, same(layer));
    expect(foreground.debugSymmetricPaintCount, 0);
    expect(foreground.debugAsymmetricPaintCount, greaterThan(0));
    motion.forward();
    await tester.pumpAndSettle();
    await tester.tap(find.text('双指轻点撤销'));
    await tester.pumpAndSettle();
    expect(repo.settings['twoFingerUndo'], false);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await repo.close();
  });

  testWidgets('library route retains the complete page during fade and slide', (
    tester,
  ) async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    // An explicit no-wallpaper preference keeps this a synchronous paint test.
    await repo.saveSettings({libraryBackgroundSettingKey: null});
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        theme: buildNoteTheme(Brightness.light),
        home: const Scaffold(body: Text('Library')),
      ),
    );
    await tester.pumpAndSettle();
    final closed = navigator.currentState!.push<void>(
      MaterialPageRoute<void>(
        builder: (_) => SettingsScreen(repository: repo, fromLibrary: true),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 32));
    final page = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('library-settings-route')),
    );
    final layer = page.debugLayer!;
    page.debugResetMetrics();
    for (var frame = 0; frame < 6; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    page.parent!.markNeedsPaint();
    await tester.pump();
    expect(page.debugLayer, same(layer));
    expect(page.debugSymmetricPaintCount, 0);
    expect(page.debugAsymmetricPaintCount, greaterThan(0));
    await tester.pumpAndSettle();
    await tester.tap(find.text('双指轻点撤销'));
    await tester.pumpAndSettle();
    expect(repo.settings['twoFingerUndo'], false);
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    await closed;
    expect(find.text('Library'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await repo.close();
  });
}
