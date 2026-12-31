import 'dart:ui' show PointerDeviceKind;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/ui/answer_curtain.dart';

import 'support/test_view.dart';

void main() {
  Future<void> mount(
    WidgetTester tester, {
    VoidCallback? onClose,
    VoidCallback? onUnderlyingTap,
    Brightness brightness = Brightness.light,
  }) => tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(brightness: brightness),
      home: Scaffold(
        body: Stack(
          children: [
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: onUnderlyingTap,
                child: const SizedBox.expand(),
              ),
            ),
            Positioned.fill(child: AnswerCurtain(onClose: onClose ?? () {})),
          ],
        ),
      ),
    ),
  );

  Finder getCover() => find.byKey(const ValueKey('answer-curtain-cover'));
  Finder getHandle() => find.byKey(const ValueKey('answer-curtain-handle'));
  double opacity(WidgetTester tester) => tester
      .widget<Opacity>(find.byKey(const ValueKey('answer-curtain-opacity')))
      .opacity;

  testWidgets('covers by default; exposed area alone passes input through', (
    tester,
  ) async {
    var taps = 0;
    await mount(tester, onUnderlyingTap: () => taps++);
    expect(tester.getTopLeft(getCover()).dy, 0);
    await tester.tapAt(const Offset(100, 200));
    expect(taps, 0);
    await tester.drag(getHandle(), const Offset(0, 180));
    await tester.pump();
    final edge = tester.getTopLeft(getCover()).dy;
    expect(edge, greaterThan(100));
    await tester.tapAt(Offset(100, edge / 2));
    expect(taps, 1);
    await tester.tapAt(Offset(100, edge + 100));
    expect(taps, 1);
    await tester.drag(getHandle(), const Offset(0, -300));
    await tester.pump();
    expect(tester.getTopLeft(getCover()).dy, 0);
  });

  for (final kind in [
    PointerDeviceKind.touch,
    PointerDeviceKind.mouse,
    PointerDeviceKind.stylus,
  ]) {
    testWidgets('temporary reveal restores on release and cancel: $kind', (
      tester,
    ) async {
      await mount(tester);
      final gesture = await tester.startGesture(
        const Offset(100, 160),
        kind: kind,
      );
      await tester.pump(const Duration(milliseconds: 600));
      expect(opacity(tester), 0);
      await gesture.up();
      await tester.pump();
      expect(opacity(tester), 1);
      final cancelled = await tester.startGesture(
        const Offset(100, 160),
        kind: kind,
      );
      await tester.pump(const Duration(milliseconds: 600));
      expect(opacity(tester), 0);
      await cancelled.cancel();
      await tester.pump();
      expect(opacity(tester), 1);
    });
  }

  testWidgets('backgrounding restores cover and stale hold cannot reveal', (
    tester,
  ) async {
    await mount(tester);
    final gesture = await tester.startGesture(const Offset(100, 160));
    await tester.pump(const Duration(milliseconds: 600));
    expect(opacity(tester), 0);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(opacity(tester), 1);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await gesture.up();
    await tester.pump();
    expect(opacity(tester), 1);
  });

  testWidgets(
    'narrow dark pane, large type and safe area keep close accessible',
    (tester) async {
      tester.useView(
        const Size(240, 380),
        textScale: 2,
        safeArea: const FakeViewPadding(top: 28, bottom: 20),
      );
      var closed = false;
      await mount(
        tester,
        brightness: Brightness.dark,
        onClose: () => closed = true,
      );
      expect(tester.getTopLeft(getHandle()).dy, 28);
      await tester.drag(getHandle(), const Offset(0, 600));
      await tester.pump();
      expect(tester.getBottomLeft(getHandle()).dy, lessThanOrEqualTo(360));
      await tester.tap(find.byTooltip('关闭答案幕布'));
      expect(closed, isTrue);
      expect(tester.takeException(), isNull);
    },
  );
}
