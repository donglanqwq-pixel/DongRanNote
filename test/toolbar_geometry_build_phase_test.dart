import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/ui/toolbar_geometry.dart';

void main() {
  testWidgets('build invalidations coalesce without dirtying a built sibling', (
    tester,
  ) async {
    final geometry = FloatingToolbarGeometry();
    var notifications = 0;
    var layoutNotifications = 0;
    var observerBuilds = 0;
    geometry.widgetChanges.addListener(() => notifications++);
    geometry.addListener(() => layoutNotifications++);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Column(
          children: [
            AnimatedBuilder(
              animation: geometry.widgetChanges,
              builder: (_, _) {
                observerBuilds++;
                return const SizedBox();
              },
            ),
            Builder(
              builder: (_) {
                geometry.invalidate();
                geometry.invalidate();
                expect(notifications, 0);
                expect(layoutNotifications, 2);
                return const SizedBox();
              },
            ),
          ],
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    expect(notifications, 1);
    expect(observerBuilds, 1);
    await tester.pump();
    expect(observerBuilds, 2);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    geometry.dispose();
  });

  testWidgets('animation-frame invalidations still notify synchronously', (
    tester,
  ) async {
    final geometry = FloatingToolbarGeometry();
    var notifications = 0;
    geometry.addListener(() => notifications++);
    var widgetNotifications = 0;
    geometry.widgetChanges.addListener(() => widgetNotifications++);
    SchedulerBinding.instance.scheduleFrameCallback((_) {
      geometry.invalidate();
      expect(notifications, 1);
      expect(widgetNotifications, 1);
    });
    await tester.pump();
    expect(notifications, 1);
    expect(tester.takeException(), isNull);
    geometry.dispose();
  });

  testWidgets('disposal cancels a pending build notification', (tester) async {
    final geometry = FloatingToolbarGeometry();
    var notifications = 0;
    geometry.widgetChanges.addListener(() => notifications++);
    await tester.pumpWidget(
      Builder(
        builder: (_) {
          geometry.invalidate();
          geometry.dispose();
          return const SizedBox();
        },
      ),
    );
    expect(notifications, 0);
    expect(tester.takeException(), isNull);
    await tester.pump();
    expect(tester.takeException(), isNull);
  });
}
