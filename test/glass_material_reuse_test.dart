import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/ui/menu_motion.dart';
import 'package:lightweight_notes/ui/note_menu.dart';

void main() {
  for (final brightness in Brightness.values) {
    testWidgets('glass keeps material across motion ticks $brightness', (
      tester,
    ) async {
      final motion = AnimationController(vsync: tester, value: .25);
      addTearDown(motion.dispose);
      final key = GlobalKey();
      Future<void> show() => tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(brightness: brightness),
          home: NoteMotionInteraction(
            enabled: true,
            motion: motion,
            child: NoteGlassSurface(
              key: key,
              child: const SizedBox(width: 200, height: 100),
            ),
          ),
        ),
      );
      await show();
      final materialFinder = find.descendant(
        of: find.byKey(key),
        matching: find.byType(Material),
      );
      final material = tester.widget<Material>(materialFinder);
      for (final progress in [.5, .8, .4, 0.0, 1.0]) {
        motion.value = progress;
        await tester.pump();
        expect(tester.widget<Material>(materialFinder), same(material));
        final backdrop = tester.widget<BackdropFilter>(
          find.descendant(
            of: find.byKey(key),
            matching: find.byType(BackdropFilter),
          ),
        );
        expect(
          backdrop.filter,
          NoteGlassSurface.filterFor(progress, brightness: brightness),
        );
        expect(backdrop.enabled, progress > 0);
      }
      await tester.pumpWidget(const SizedBox());
    });
  }
}
