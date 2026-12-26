import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/ui/floating_toolbar.dart';

void main() {
  const toolbarKey = ValueKey('floating-toolbar');
  const handleKey = ValueKey('toolbar-drag-handle');

  Future<void> mount(
    WidgetTester tester, {
    Offset? position,
    String dock = 'top',
    TargetPlatform platform = TargetPlatform.android,
    Brightness brightness = Brightness.light,
    Size size = const Size(390, 844),
    double textScale = 1,
    bool safeArea = false,
    ValueChanged<ToolbarPlacement>? onChanged,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(top: 32, bottom: 24);
    Widget toolbar = FloatingToolbar(
      position: position,
      dock: dock,
      scale: 2 / 3,
      onPlacementChanged: onChanged ?? (_) {},
      children: [
        for (var i = 0; i < 8; i++)
          IconButton(
            tooltip: '工具$i',
            onPressed: () {},
            icon: const Icon(Icons.edit_outlined),
          ),
      ],
    );
    if (safeArea) toolbar = SafeArea(child: toolbar);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: platform, brightness: brightness),
        home: MediaQuery(
          data: MediaQueryData.fromView(tester.view)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          child: Scaffold(body: toolbar),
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

  for (final brightness in Brightness.values) {
    testWidgets('unsaved Android default clears status bar in $brightness', (
      tester,
    ) async {
      resetView(tester);
      await mount(tester, brightness: brightness, textScale: 2);
      expect(tester.getRect(find.byKey(toolbarKey)).top, closeTo(40, .01));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('unsaved default adapts to rotation without saving coordinates', (
    tester,
  ) async {
    resetView(tester);
    var saves = 0;
    await mount(tester, onChanged: (_) => saves++);
    await mount(tester, size: const Size(844, 390), onChanged: (_) => saves++);
    expect(tester.getRect(find.byKey(toolbarKey)).top, closeTo(40, .01));
    expect(saves, 0);
  });

  testWidgets('saved top edge still restores inside status bar area', (
    tester,
  ) async {
    resetView(tester);
    await mount(tester, position: const Offset(.5, 0));
    expect(tester.getRect(find.byKey(toolbarKey)).top, closeTo(8, .01));
  });

  testWidgets('dragging unsaved default can still dock in status bar area', (
    tester,
  ) async {
    resetView(tester);
    ToolbarPlacement? saved;
    await mount(tester, onChanged: (value) => saved = value);
    final grip = tester.getCenter(find.byKey(handleKey));
    final gesture = await tester.startGesture(grip);
    await gesture.moveBy(const Offset(0, -70));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    expect(tester.getRect(find.byKey(toolbarKey)).top, closeTo(8, .01));
    expect(saved?.dock, 'top');
    expect(saved?.position.dy, 0);
  });

  testWidgets('parent SafeArea is not applied twice', (tester) async {
    resetView(tester);
    await mount(tester, safeArea: true);
    expect(tester.getRect(find.byKey(toolbarKey)).top, closeTo(40, .01));
  });

  testWidgets('other platforms retain their default top placement', (
    tester,
  ) async {
    resetView(tester);
    await mount(tester, platform: TargetPlatform.iOS);
    expect(tester.getRect(find.byKey(toolbarKey)).top, closeTo(8, .01));
  });

  testWidgets('Android bottom default retains full-window docking', (
    tester,
  ) async {
    resetView(tester);
    await mount(tester, dock: 'bottom');
    expect(tester.getRect(find.byKey(toolbarKey)).bottom, closeTo(836, .01));
  });
}
