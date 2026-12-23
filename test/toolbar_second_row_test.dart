import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/ui/floating_toolbar.dart';

void main() {
  testWidgets('secondary row scrolling does not scroll the primary row', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: FloatingToolbar(
            onPlacementChanged: (_) {},
            secondaryChildren: List.generate(
              30,
              (i) => TextButton(onPressed: () {}, child: Text('$i')),
            ),
            children: [
              TextButton(onPressed: () {}, child: const Text('primary')),
            ],
          ),
        ),
      ),
    );
    final before = tester.getTopLeft(find.text('primary'));
    await tester.drag(
      find.byKey(const ValueKey('toolbar-secondary-actions')),
      const Offset(-600, 0),
    );
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.text('primary')), before);
    expect(tester.takeException(), isNull);
  });
  testWidgets(
    'movable collapsed ball expands to the previous toolbar position',
    (tester) async {
      var collapsed = false;
      late StateSetter update;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                update = setState;
                return FloatingToolbar(
                  collapsed: collapsed,
                  onExpand: () => setState(() => collapsed = false),
                  onPlacementChanged: (_) {},
                  position: const Offset(.2, .3),
                  children: [
                    TextButton(onPressed: () {}, child: const Text('tool')),
                  ],
                );
              },
            ),
          ),
        ),
      );
      final original = tester.getTopLeft(
        find.byKey(const ValueKey('floating-toolbar')),
      );
      update(() => collapsed = true);
      await tester.pumpAndSettle();
      final ball = find.byKey(const ValueKey('collapsed-toolbar-ball'));
      final initialBall = tester.getTopLeft(ball);
      await tester.drag(ball, const Offset(-100, -80));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(ball).dx, lessThan(initialBall.dx));
      await tester.tap(find.byTooltip('展开工具栏'));
      await tester.pumpAndSettle();
      expect(
        tester.getTopLeft(find.byKey(const ValueKey('floating-toolbar'))),
        original,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'cancelled ball drag restores position and keeps expansion animated',
    (tester) async {
      var collapsed = true;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => FloatingToolbar(
                collapsed: collapsed,
                onExpand: () => setState(() => collapsed = false),
                onPlacementChanged: (_) {},
                position: const Offset(.2, .3),
                children: [
                  TextButton(onPressed: () {}, child: const Text('tool')),
                ],
              ),
            ),
          ),
        ),
      );
      final ball = find.byKey(const ValueKey('collapsed-toolbar-ball'));
      final original = tester.getTopLeft(ball);
      final gesture = await tester.startGesture(tester.getCenter(ball));
      await gesture.moveBy(const Offset(-120, -80));
      await tester.pump();
      await gesture.cancel();
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(ball), original);
      await tester.tap(find.byTooltip('展开工具栏'));
      await tester.pump();
      final first = tester.getRect(
        find.byKey(const ValueKey('floating-toolbar')),
      );
      expect(first.size, const Size.square(44));
      await tester.pump(const Duration(milliseconds: 100));
      final middle = tester.getRect(
        find.byKey(const ValueKey('floating-toolbar')),
      );
      await tester.pumpAndSettle();
      final expanded = tester.getRect(
        find.byKey(const ValueKey('floating-toolbar')),
      );
      expect(middle.width, greaterThan(first.width));
      expect(middle.width, lessThan(expanded.width));
      expect(tester.takeException(), isNull);
    },
  );
}
