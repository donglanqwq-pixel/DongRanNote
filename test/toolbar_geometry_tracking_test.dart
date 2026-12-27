import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/ui/floating_toolbar.dart';
import 'package:lightweight_notes/ui/toolbar_geometry.dart';

class _GeometryLayout extends SingleChildLayoutDelegate {
  _GeometryLayout(this.geometry, this.rootKey, this.onBounds)
    : super(relayout: geometry);

  final FloatingToolbarGeometry geometry;
  final GlobalKey rootKey;
  final ValueChanged<Rect?> onBounds;

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    onBounds(
      geometry.boundsIn(
        rootKey.currentContext!.findRenderObject()! as RenderBox,
      ),
    );
    return Offset.zero;
  }

  @override
  bool shouldRelayout(_GeometryLayout oldDelegate) => false;
}

void main() {
  testWidgets('unmounted surface has no bounds and invalidate notifies', (
    tester,
  ) async {
    final geometry = FloatingToolbarGeometry();
    var notifications = 0;
    geometry.addListener(() => notifications++);
    await tester.pumpWidget(const SizedBox());
    expect(
      geometry.boundsIn(tester.renderObject(find.byType(SizedBox))),
      isNull,
    );
    geometry.invalidate();
    expect(notifications, 1);
    geometry.dispose();
  });

  testWidgets('surface bounds and sibling relayout follow every moving frame', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(900, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final geometry = FloatingToolbarGeometry();
    final rootKey = GlobalKey();
    var notifications = 0;
    var layouts = 0;
    Rect? laidOutBounds;
    geometry.addListener(() => notifications++);
    var position = const Offset(.5, 0);
    var dock = 'top';
    var collapsed = false;
    var secondary = false;
    late StateSetter update;
    final observer = CustomSingleChildLayout(
      delegate: _GeometryLayout(geometry, rootKey, (bounds) {
        laidOutBounds = bounds;
        layouts++;
      }),
      child: const SizedBox(width: 1, height: 1),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.fromLTRB(17, 29, 23, 31),
            child: StatefulBuilder(
              builder: (context, setState) {
                update = setState;
                return Stack(
                  key: rootKey,
                  children: [
                    FloatingToolbar(
                      geometry: geometry,
                      position: position,
                      dock: dock,
                      collapsed: collapsed,
                      onPlacementChanged: (_) {},
                      onExpand: () => setState(() => collapsed = false),
                      secondaryChildren: secondary
                          ? [
                              for (var i = 0; i < 8; i++)
                                IconButton(
                                  onPressed: () {},
                                  icon: const Icon(Icons.add),
                                ),
                            ]
                          : const [],
                      children: [
                        for (var i = 0; i < 6; i++)
                          IconButton(
                            onPressed: () {},
                            icon: const Icon(Icons.edit),
                          ),
                      ],
                    ),
                    // This stable sibling is laid out only by geometry notifications.
                    Positioned.fill(child: observer),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    var phase = 'initial';
    var currentFrame = -1;
    void verify() {
      final root = tester.renderObject<RenderBox>(find.byKey(rootKey));
      final painted = tester.getRect(
        find.byKey(const ValueKey('floating-toolbar')),
      );
      final local = painted.shift(-tester.getTopLeft(find.byKey(rootKey)));
      expect(geometry.boundsIn(root), rectMoreOrLessEquals(local));
      expect(
        laidOutBounds,
        rectMoreOrLessEquals(local),
        reason: 'same-frame sibling phase=$phase frame=$currentFrame',
      );
      expect(local.size, isNot(root.size));
      expect(tester.takeException(), isNull);
    }

    Future<void> frames({int count = 30}) async {
      await tester.pump();
      verify();
      for (var frame = 0; frame < count; frame++) {
        currentFrame = frame;
        final before = notifications;
        final beforeLayouts = layouts;
        final beforeRect = tester.getRect(
          find.byKey(const ValueKey('floating-toolbar')),
        );
        await tester.pump(const Duration(milliseconds: 16));
        verify();
        if (tester.getRect(find.byKey(const ValueKey('floating-toolbar'))) !=
            beforeRect) {
          expect(notifications, greaterThan(before));
          expect(layouts, greaterThan(beforeLayouts));
        }
      }
      await tester.pumpAndSettle();
      verify();
    }

    verify();
    for (final target in const [
      ('top', Offset(.1, 0)),
      ('bottom', Offset(.7, 1)),
      ('left', Offset(0, .4)),
      ('right', Offset(1, .6)),
    ]) {
      phase = target.$1;
      update(() {
        dock = target.$1;
        position = target.$2;
      });
      await frames();
    }
    update(() => secondary = true);
    await frames();
    update(() {
      dock = 'bottom';
      position = const Offset(.3, 1);
    });
    await frames();
    update(() => collapsed = true);
    await frames();
    expect(
      geometry.boundsIn(tester.renderObject(find.byKey(rootKey)))!.size,
      const Size.square(44),
    );
    final bubble = await tester.startGesture(
      tester.getCenter(find.byKey(const ValueKey('collapsed-toolbar-ball'))),
    );
    await bubble.moveBy(const Offset(-100, -90));
    await frames(count: 2);
    await bubble.cancel();
    await frames();
    update(() => collapsed = false);
    await frames();
    final drag = await tester.startGesture(
      tester.getCenter(find.byKey(const ValueKey('toolbar-drag-handle'))),
    );
    await drag.moveTo(const Offset(50, 300));
    await frames();
    // Many pointer samples can precede a single frame. The siblings must
    // follow the last sample without restarting the pulse for every MOVE.
    final beforeBurst = notifications;
    for (var i = 1; i <= 40; i++) {
      await drag.moveTo(Offset(50, 300.0 + i));
    }
    expect(notifications - beforeBurst, lessThanOrEqualTo(1));
    await tester.pump();
    verify();
    // The last point is beyond both travel limits in this padded Stack.
    final area = tester.getRect(find.byKey(rootKey)).deflate(8);
    final surface = tester.getRect(
      find.byKey(const ValueKey('floating-toolbar')),
    );
    expect(surface.bottomLeft, offsetMoreOrLessEquals(area.bottomLeft));
    await drag.moveTo(const Offset(70, 260));
    await tester.pump(const Duration(milliseconds: 16));
    verify();
    expect(
      tester.getCenter(find.byKey(const ValueKey('toolbar-drag-handle'))),
      offsetMoreOrLessEquals(const Offset(70, 260)),
    );
    await drag.moveTo(const Offset(840, 300));
    await frames(count: 27);
    await drag.up();
    await frames();
    update(() => secondary = false);
    await frames();
    phase = 'viewport resize';
    tester.view.physicalSize = const Size(720, 600);
    await frames();
    expect(notifications, greaterThan(100));
    await tester.pumpWidget(const SizedBox());
    geometry.dispose();
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);
  });
}
