import 'dart:ui' show PointerDeviceKind;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/ui/floating_toolbar.dart';
import 'package:lightweight_notes/ui/common.dart';

const paletteKey = ValueKey('floating-toolbar');
const handleKey = ValueKey('toolbar-drag-handle');
const actionsKey = ValueKey('toolbar-actions');

void main() {
  Future<void> mount(
    WidgetTester tester, {
    Size size = const Size(1200, 900),
    String dock = 'top',
    Offset? position,
    bool compact = true,
    double scale = 1,
    int secondary = 0,
    int buttons = 8,
    ValueChanged<ToolbarPlacement>? onChanged,
    ValueChanged<int>? onPressed,
    Key? key,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SafeArea(
            child: FloatingToolbar(
              key: key,
              dock: dock,
              position: position,
              compact: compact,
              scale: scale,
              secondaryChildren: [
                for (var i = 0; i < secondary; i++)
                  IconButton(
                    tooltip: '次栏$i',
                    onPressed: () => onPressed?.call(100 + i),
                    icon: const Icon(Icons.edit_outlined),
                  ),
              ],
              onPlacementChanged: onChanged ?? (_) {},
              children: [
                for (var i = 0; i < buttons; i++)
                  IconButton(
                    tooltip: '工具$i',
                    onPressed: () => onPressed?.call(i),
                    icon: const Icon(Icons.edit_outlined),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  void resetView(WidgetTester tester) {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPadding);
  }

  Rect rect(WidgetTester tester) => tester.getRect(find.byKey(paletteKey));

  void expectVertical(WidgetTester tester) =>
      expect(rect(tester).height, greaterThan(rect(tester).width));

  void expectHorizontal(WidgetTester tester) =>
      expect(rect(tester).width, greaterThan(rect(tester).height));

  void expectInside(WidgetTester tester, Rect bounds) {
    final toolbar = rect(tester);
    expect(toolbar.left, greaterThanOrEqualTo(bounds.left));
    expect(toolbar.top, greaterThanOrEqualTo(bounds.top));
    expect(toolbar.right, lessThanOrEqualTo(bounds.right));
    expect(toolbar.bottom, lessThanOrEqualTo(bounds.bottom));
  }

  testWidgets('2/3 density sizes both rows, matching columns and hit targets', (
    tester,
  ) async {
    resetView(tester);
    final picked = <int>[];
    await mount(
      tester,
      size: const Size(390, 844),
      scale: 2 / 3,
      secondary: 8,
      onPressed: picked.add,
    );
    expect(rect(tester).height, closeTo(112 * 2 / 3, .01));
    final first = tester.getCenter(find.byTooltip('工具0'));
    final next = tester.getCenter(find.byTooltip('工具1'));
    final below = tester.getCenter(find.byTooltip('次栏0'));
    expect(next.dx - first.dx, closeTo(44 * 2 / 3, .01));
    expect(below.dx, closeTo(first.dx, .01));
    expect(below.dy - first.dy, closeTo(56 * 2 / 3, .01));
    await tester.tap(find.byTooltip('工具0'));
    await tester.tap(find.byTooltip('次栏0'));
    expect(picked, [0, 100]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('tap, automatic hold menu and immediate drag are independent', (
    tester,
  ) async {
    resetView(tester);
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    final placed = <ToolbarPlacement>[];
    var menus = 0, taps = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: FloatingToolbar(
            onPlacementChanged: placed.add,
            position: const Offset(.5, .2),
            children: [
              ToolButton(
                icon: Icons.edit,
                label: 'pen',
                onPressed: () => taps++,
                onLongPress: () => menus++,
              ),
              const SizedBox.shrink(),
              const SizedBox.shrink(),
              const SizedBox.shrink(),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final pen = find.byTooltip('pen');
    await tester.tap(pen);
    expect(taps, 1);
    final start = tester.getCenter(pen);
    final baseline = rect(tester);
    final jitter = await tester.startGesture(start);
    await jitter.moveBy(const Offset(5, 2));
    await jitter.up();
    await tester.pumpAndSettle();
    expect(rect(tester), baseline);
    expect(taps, 2);
    final held = await tester.startGesture(start);
    await tester.pump(const Duration(milliseconds: 249));
    expect(menus, 0);
    await tester.pump(const Duration(milliseconds: 1));
    expect(menus, 1);
    await held.moveBy(const Offset(8, 0));
    expect(rect(tester), baseline);
    await held.up();
    await tester.pump();
    expect(menus, 1);
    expect(taps, 2);

    final before = rect(tester);
    final drag = await tester.startGesture(start);
    await drag.moveBy(const Offset(68, 20));
    await tester.pump();
    expect(
      (rect(tester).topLeft - before.topLeft - const Offset(68, 20)).distance,
      lessThan(.01),
    );
    expect(
      (tester.getCenter(pen) - start - const Offset(68, 20)).distance,
      lessThan(.01),
    );
    await drag.up();
    await tester.pumpAndSettle();
    expect(placed, hasLength(1));
    expect(menus, 1);
    expect(taps, 2);

    final blankBefore = rect(tester);
    final blank = await tester.startGesture(
      Offset(blankBefore.right - 25, blankBefore.center.dy),
      kind: PointerDeviceKind.mouse,
    );
    await blank.moveBy(const Offset(-40, 20));
    await tester.pumpAndSettle();
    expect(rect(tester).topLeft - blankBefore.topLeft, const Offset(-40, 20));
    await blank.cancel();
    await tester.pumpAndSettle();
    expect(rect(tester), blankBefore);
    expect(placed, hasLength(1));
    final grip = await tester.startGesture(
      tester.getCenter(find.byKey(handleKey)),
      kind: PointerDeviceKind.mouse,
    );
    await grip.moveBy(const Offset(6, -4));
    await grip.up();
    await tester.pumpAndSettle();
    expect(rect(tester), blankBefore);
    expect(placed, hasLength(1));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'settings docking moves and turns together; retarget starts here',
    (tester) async {
      resetView(tester);
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1;
      var dock = 'top';
      Offset? position = const Offset(.5, .12);
      late StateSetter change;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, set) {
                change = set;
                return FloatingToolbar(
                  dock: dock,
                  position: position,
                  onPlacementChanged: (_) {},
                  children: List<Widget>.filled(8, const Icon(Icons.edit)),
                );
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final initial = rect(tester);
      change(() {
        dock = 'left';
        position = null;
      });
      await tester.pump();
      expect(rect(tester), initial);
      await tester.pump(const Duration(milliseconds: 96));
      final mid = rect(tester);
      expect(mid.left, lessThan(initial.left));
      expect(mid.left, greaterThan(8));
      expect(mid.height, greaterThan(initial.height));
      change(() {
        dock = 'right';
      });
      await tester.pump();
      expect(rect(tester), mid);
      await tester.pump(const Duration(milliseconds: 112));
      final returnMid = rect(tester);
      expect(returnMid.left, greaterThan(mid.left));
      expect(returnMid.right, lessThan(1192));
      await tester.pumpAndSettle();
      expectVertical(tester);
      expect(rect(tester).right, closeTo(1192, .01));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'one uninterrupted drag rotates at all four edges and saves once',
    (tester) async {
      resetView(tester);
      final saved = <ToolbarPlacement>[];
      await mount(tester, onChanged: saved.add);
      expectHorizontal(tester);
      final gesture = await tester.startGesture(
        tester.getCenter(find.byKey(handleKey)),
      );

      await gesture.moveTo(const Offset(42, 300));
      await tester.pumpAndSettle();
      expectVertical(tester);
      expect(tester.getCenter(find.byKey(handleKey)), const Offset(42, 300));
      expect(saved, isEmpty);

      await gesture.moveTo(const Offset(1158, 300));
      await tester.pumpAndSettle();
      expectVertical(tester);
      expect(tester.getCenter(find.byKey(handleKey)), const Offset(1158, 300));
      expectInside(tester, const Rect.fromLTWH(0, 0, 1200, 900));

      await gesture.moveTo(const Offset(500, 40));
      await tester.pumpAndSettle();
      expectHorizontal(tester);
      expect(tester.getCenter(find.byKey(handleKey)), const Offset(500, 40));

      await gesture.moveTo(const Offset(500, 860));
      await tester.pumpAndSettle();
      expectHorizontal(tester);
      expect(tester.getCenter(find.byKey(handleKey)), const Offset(500, 860));
      await gesture.moveTo(const Offset(500, 920));
      await tester.pumpAndSettle();
      expect(tester.getCenter(find.byKey(handleKey)), const Offset(500, 864));
      expectInside(tester, const Rect.fromLTWH(8, 8, 1184, 884));
      expect(saved, isEmpty);

      await gesture.up();
      await tester.pumpAndSettle();
      expect(saved, hasLength(1));
      expect(saved.single.dock, 'bottom');
      expect(saved.single.position.dy, 1);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('several pointer updates before a frame use the final position', (
    tester,
  ) async {
    resetView(tester);
    final saved = <ToolbarPlacement>[];
    await mount(tester, onChanged: saved.add);
    final gesture = await tester.startGesture(
      tester.getCenter(find.byKey(handleKey)),
    );
    await gesture.moveTo(const Offset(42, 300));
    await tester.pump();
    await gesture.moveTo(const Offset(1158, 300));
    await gesture.moveTo(const Offset(420, 40));
    await tester.pumpAndSettle();
    expectHorizontal(tester);
    expect(tester.getCenter(find.byKey(handleKey)), const Offset(420, 40));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(saved.single.dock, 'top');
    expect(tester.takeException(), isNull);
  });

  testWidgets('small corner movements do not alternate the toolbar axis', (
    tester,
  ) async {
    resetView(tester);
    final saved = <ToolbarPlacement>[];
    await mount(tester, dock: 'left', onChanged: saved.add);
    final gesture = await tester.startGesture(
      tester.getCenter(find.byKey(handleKey)),
    );
    for (final point in const [
      Offset(30, 30),
      Offset(34, 26),
      Offset(26, 34),
      Offset(32, 28),
    ]) {
      await gesture.moveTo(point);
      await tester.pumpAndSettle();
      expectVertical(tester);
    }
    await gesture.moveTo(const Offset(500, 32));
    await tester.pumpAndSettle();
    expectHorizontal(tester);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(saved.single.dock, 'top');
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'cancelled orientation-changing drag restores the original layout',
    (tester) async {
      resetView(tester);
      final saved = <ToolbarPlacement>[];
      await mount(tester, onChanged: saved.add);
      final original = rect(tester);
      final gesture = await tester.startGesture(
        tester.getCenter(find.byKey(handleKey)),
      );
      await gesture.moveTo(const Offset(42, 300));
      await tester.pumpAndSettle();
      expectVertical(tester);
      await gesture.cancel();
      await tester.pumpAndSettle();
      expect(rect(tester), original);
      expect(saved, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('phone buttons scroll while the drag handle remains reachable', (
    tester,
  ) async {
    resetView(tester);
    final pressed = <int>[];
    final saved = <ToolbarPlacement>[];
    await mount(
      tester,
      size: const Size(320, 568),
      buttons: 16,
      onPressed: pressed.add,
      onChanged: saved.add,
    );
    final originalHandle = tester.getRect(find.byKey(handleKey));
    await tester.drag(find.byKey(actionsKey), const Offset(-1000, 0));
    await tester.pumpAndSettle();
    expect(tester.getRect(find.byKey(handleKey)), originalHandle);
    await tester.tap(find.byTooltip('工具15').hitTestable());
    await tester.pump();
    expect(pressed, [15]);

    final gesture = await tester.startGesture(
      tester.getCenter(find.byKey(handleKey)),
    );
    await gesture.moveTo(const Offset(288, 220));
    await tester.pumpAndSettle();
    expectVertical(tester);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(saved.single.dock, 'right');
    expectInside(tester, const Rect.fromLTWH(0, 0, 320, 568));

    final sideHandle = tester.getRect(find.byKey(handleKey));
    await tester.drag(find.byKey(actionsKey), const Offset(0, -1000));
    await tester.pumpAndSettle();
    expect(tester.getRect(find.byKey(handleKey)), sideHandle);
    await tester.tap(find.byTooltip('工具15').hitTestable());
    await tester.pump();
    expect(pressed, [15, 15]);
    expect(find.byKey(handleKey).hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('saved orientation and normalized position survive remount', (
    tester,
  ) async {
    resetView(tester);
    final saved = <ToolbarPlacement>[];
    await mount(tester, key: const ValueKey('first'), onChanged: saved.add);
    final gesture = await tester.startGesture(
      tester.getCenter(find.byKey(handleKey)),
    );
    await gesture.moveTo(const Offset(1158, 350));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    final original = rect(tester);
    expect(saved.single.dock, 'right');

    await mount(
      tester,
      key: const ValueKey('restored'),
      position: saved.single.position,
      dock: saved.single.dock,
    );
    expect(rect(tester), original);
    expectVertical(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'side placement stays within resized landscape and narrow views',
    (tester) async {
      resetView(tester);
      await mount(
        tester,
        dock: 'right',
        position: const Offset(.96, .6),
        compact: false,
        buttons: 20,
      );
      for (final size in const [Size(320, 568), Size(568, 240), Size(80, 70)]) {
        tester.view.physicalSize = size;
        await tester.pumpAndSettle();
        expectInside(tester, Offset.zero & size);
        expect(find.byKey(handleKey).hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
      }
    },
  );

  testWidgets('drag calculations honor a nonzero safe-area origin', (
    tester,
  ) async {
    resetView(tester);
    tester.view.padding = const FakeViewPadding(
      left: 12,
      top: 24,
      right: 18,
      bottom: 30,
    );
    final saved = <ToolbarPlacement>[];
    await mount(tester, onChanged: saved.add);
    final gesture = await tester.startGesture(
      tester.getCenter(find.byKey(handleKey)),
    );
    await gesture.moveTo(const Offset(54, 330));
    await tester.pumpAndSettle();
    expectVertical(tester);
    expect(tester.getCenter(find.byKey(handleKey)), const Offset(54, 330));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(saved.single.dock, 'left');
    expectInside(tester, const Rect.fromLTRB(12, 24, 1182, 870));
    expect(tester.takeException(), isNull);
  });

  testWidgets('malformed positions fall back without overflowing layout', (
    tester,
  ) async {
    resetView(tester);
    await mount(
      tester,
      dock: 'unsupported',
      position: const Offset(double.nan, double.infinity),
    );
    expectHorizontal(tester);
    expectInside(tester, const Rect.fromLTWH(0, 0, 1200, 900));
    expect(tester.takeException(), isNull);
  });

  testWidgets('handle semantics bounds stay local and exclude action buttons', (
    tester,
  ) async {
    resetView(tester);
    final semantics = tester.ensureSemantics();
    try {
      await mount(tester, size: const Size(1280, 900));

      void verifySemantics() {
        final node = tester.getSemantics(find.byKey(handleKey));
        final bounds = SemanticsBinding.instance
            .getRectOfSemanticsNodeInViewCoordinates(
              tester.view.viewId,
              node.id,
            )!;
        expect(
          bounds,
          rectMoreOrLessEquals(tester.getRect(find.byKey(handleKey))),
        );
        expect(bounds.width, lessThanOrEqualTo(46));
        expect(bounds.height, lessThanOrEqualTo(46));
        expect(node.getSemanticsData().label, '拖动工具栏');
        expect(node.getSemanticsData().hint, '拖动到画布任意位置');
        final descendants = <int>{};
        bool collect(SemanticsNode child) {
          descendants.add(child.id);
          child.visitChildren(collect);
          return true;
        }

        node.visitChildren(collect);
        final buttons = tester.semantics
            .simulatedAccessibilityTraversal()
            .where((child) => child.getSemanticsData().flagsCollection.isButton)
            .toList();
        expect(buttons, hasLength(8));
        final buttonIds = <int>{};
        for (final button in buttons) {
          expect(button.id, isNot(node.id));
          expect(descendants, isNot(contains(button.id)));
          buttonIds.add(button.id);
        }
        expect(buttonIds, hasLength(8));
      }

      verifySemantics();
      final gesture = await tester.startGesture(
        tester.getCenter(find.byKey(handleKey)),
      );
      await gesture.moveTo(const Offset(42, 300));
      await tester.pumpAndSettle();
      expectVertical(tester);
      verifySemantics();
      await gesture.up();
      await tester.pumpAndSettle();
      verifySemantics();
      expect(tester.takeException(), isNull);
    } finally {
      semantics.dispose();
    }
  });
}
