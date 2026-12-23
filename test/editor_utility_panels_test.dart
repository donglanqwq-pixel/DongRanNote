import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/ui/editor_utility_panels.dart';
import 'package:lightweight_notes/ui/toolbar_geometry.dart';

class _Control {
  final geometry = FloatingToolbarGeometry();
  Rect? bounds;
  final focus = FocusNode();
  int clicks = 0;
  String dock = 'top';
  Offset? position;
  bool visible = true;
  late StateSetter update;
}

Future<void> _mount(WidgetTester tester, _Control control, double width) async {
  tester.view.physicalSize = Size(width, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  addTearDown(control.geometry.dispose);
  addTearDown(control.focus.dispose);
  await tester.pumpWidget(
    MaterialApp(
      home: StatefulBuilder(
        builder: (context, setState) {
          control.update = setState;
          return MediaQuery(
            data: MediaQueryData(
              size: Size(width, 844),
              padding: const EdgeInsets.only(top: 44, bottom: 34),
            ),
            child: SafeArea(
              child: EditorUtilityPanels(
                utilityVisible: control.visible,
                toolbarDock: control.dock,
                toolbarPosition: control.position,
                toolbarGeometry: control.geometry,
                toolbarBounds: () => control.bounds,
                utilityBuilder: (inset, _) => ColoredBox(
                  key: const ValueKey('utility'),
                  color: Colors.blue,
                  child: Padding(
                    key: const ValueKey('inset'),
                    padding: inset,
                    child: Align(
                      alignment: Alignment.topLeft,
                      child: TextButton(
                        key: const ValueKey('content-command'),
                        focusNode: control.focus,
                        onPressed: () => control.clicks++,
                        child: const Text('command'),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void _expectInteraction(WidgetTester tester, bool enabled) {
  final command = find.byKey(const ValueKey('content-command'));
  expect(command.hitTestable(), enabled ? findsOneWidget : findsNothing);
  final focus = tester.widgetList<ExcludeFocus>(
    find.ancestor(of: command, matching: find.byType(ExcludeFocus)),
  );
  final semantics = tester.widgetList<ExcludeSemantics>(
    find.ancestor(of: command, matching: find.byType(ExcludeSemantics)),
  );
  expect(focus.any((widget) => widget.excluding), !enabled);
  expect(semantics.any((widget) => widget.excluding), !enabled);
}

void main() {
  testWidgets('closing a workspace cancels an already held command', (
    tester,
  ) async {
    final c = _Control();
    await _mount(tester, c, 390);
    final held = await tester.startGesture(
      tester.getCenter(find.byKey(const ValueKey('content-command'))),
    );
    c.update(() => c.visible = false);
    await tester.pump();
    await held.up();
    await tester.pumpAndSettle();
    expect(c.clicks, 0);
    expect(tester.takeException(), isNull);
  });
  for (final width in [320.0, 390.0, 1180.0]) {
    testWidgets(
      'fixed side and full safe height follow dock and normalized position $width',
      (tester) async {
        final c = _Control();
        await _mount(tester, c, width);
        final parent = tester.getRect(find.byType(EditorUtilityPanels));
        for (final placement in <(String, Offset?, bool)>[
          ('left', null, true),
          ('left', const Offset(.01, .5), true),
          ('left', const Offset(.011, .5), false),
          ('left', const Offset(.5, .5), false),
          ('top', null, false),
          ('bottom', null, false),
          ('right', null, false),
          ('top', const Offset(.5, .5), false),
        ]) {
          c.update(() {
            c.dock = placement.$1;
            c.position = placement.$2;
          });
          await tester.pumpAndSettle();
          final panel = tester.getRect(find.byKey(const ValueKey('utility')));
          final expectedWidth = width < 600 ? 280.0 : 340.0;
          expect(panel.width, expectedWidth);
          expect(panel.top, closeTo(parent.top + 12, .01));
          expect(panel.bottom, closeTo(parent.bottom - 12, .01));
          expect(panel.height, closeTo(parent.height - 24, .01));
          expect(
            panel.left,
            closeTo(
              placement.$3
                  ? parent.right - 12 - expectedWidth
                  : parent.left + 12,
              .01,
            ),
          );
          expect(tester.takeException(), isNull);
        }
      },
    );
  }
  testWidgets(
    'side switches animate for 220 ms and quick reversal continues current position',
    (tester) async {
      final c = _Control();
      await _mount(tester, c, 390);
      double left() =>
          tester.getTopLeft(find.byKey(const ValueKey('utility'))).dx;
      final start = left();
      c.update(() => c.dock = 'left');
      await tester.pump();
      for (var frame = 0; frame < 7; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
        _expectInteraction(tester, false);
        c.focus.requestFocus();
        await tester.pump();
        expect(c.focus.hasFocus, isFalse);
      }
      final middle = left();
      expect(middle, greaterThan(start));
      expect(middle, lessThan(98));
      c.update(() => c.dock = 'top');
      await tester.pump();
      expect(left(), closeTo(middle, .01));
      await tester.pump(const Duration(milliseconds: 110));
      expect(left(), lessThan(middle));
      await tester.pumpAndSettle();
      expect(left(), 12);
      _expectInteraction(tester, true);
      c.focus.requestFocus();
      await tester.pump();
      expect(c.focus.hasFocus, isTrue);
      c.focus.unfocus();
      for (final dock in ['bottom', 'right', 'top']) {
        c.update(() => c.dock = dock);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 110));
        expect(left(), 12);
      }
      c.update(() => c.visible = false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byKey(const ValueKey('utility')), findsOneWidget);
      c.update(() => c.visible = true);
      await tester.pumpAndSettle();
      expect(left(), 12);
      c.update(() => c.visible = false);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('utility')), findsNothing);
    },
  );
  testWidgets('side and visibility changes retain their transitions', (
    tester,
  ) async {
    final c = _Control();
    await _mount(tester, c, 390);
    c.update(() => c.dock = 'left');
    await tester.pump();
    expect(tester.getTopLeft(find.byKey(const ValueKey('utility'))).dx, 12);
    _expectInteraction(tester, false);
    await tester.pump(const Duration(milliseconds: 110));
    final middle = tester.getTopLeft(find.byKey(const ValueKey('utility'))).dx;
    expect(middle, inExclusiveRange(12, 98));
    c.update(() => c.position = const Offset(.5, .5));
    await tester.pump();
    expect(tester.getTopLeft(find.byKey(const ValueKey('utility'))).dx, middle);
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.byKey(const ValueKey('utility'))).dx, 12);
    _expectInteraction(tester, true);
    c.update(() => c.visible = false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(find.byKey(const ValueKey('utility')), findsOneWidget);
    _expectInteraction(tester, false);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('utility')), findsNothing);
  });
  testWidgets(
    'actual title overlap reserves animated content inset without moving full pane',
    (tester) async {
      final c = _Control();
      await _mount(tester, c, 390);
      final panel = tester.getRect(find.byKey(const ValueKey('utility')));
      double inset() => tester
          .widget<Padding>(find.byKey(const ValueKey('inset')))
          .padding
          .resolve(TextDirection.ltr)
          .top;
      c.bounds = const Rect.fromLTWH(0, 0, 280, 112);
      c.geometry.invalidate();
      await tester.pump();
      for (var frame = 0; frame < 7; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
        _expectInteraction(tester, false);
        c.focus.requestFocus();
        await tester.pump();
        expect(c.focus.hasFocus, isFalse);
      }
      final middle = inset();
      expect(middle, greaterThan(0));
      expect(middle, lessThan(108));
      expect(tester.getRect(find.byKey(const ValueKey('utility'))), panel);
      expect(
        find.byKey(const ValueKey('content-command')).hitTestable(),
        findsNothing,
      );
      c.bounds = const Rect.fromLTWH(310, 0, 60, 112);
      c.geometry.invalidate();
      await tester.pump();
      expect(inset(), closeTo(middle, .01));
      await tester.pump(const Duration(milliseconds: 110));
      expect(inset(), lessThan(middle));
      await tester.pumpAndSettle();
      expect(inset(), 0);
      _expectInteraction(tester, true);
      expect(
        find.byKey(const ValueKey('content-command')).hitTestable(),
        findsOneWidget,
      );
      c.bounds = const Rect.fromLTWH(0, 0, 280, 112);
      c.geometry.invalidate();
      await tester.pumpAndSettle();
      expect(inset(), 108);
      expect(tester.getRect(find.byKey(const ValueKey('utility'))), panel);
      c.bounds = const Rect.fromLTWH(310, 0, 60, 112);
      c.geometry.invalidate();
      await tester.pumpAndSettle();
      expect(inset(), 0);
      c.bounds = const Rect.fromLTWH(0, 0, 280, 112);
      c.geometry.invalidate();
      await tester.pumpAndSettle();
      expect(inset(), 108);
      c.bounds = const Rect.fromLTWH(0, 300, 280, 112);
      c.geometry.invalidate();
      await tester.pumpAndSettle();
      expect(inset(), 0);
    },
  );
  testWidgets(
    'wide same-height nonintersecting toolbar reserves no internal gap',
    (tester) async {
      final c = _Control()..bounds = const Rect.fromLTWH(500, 12, 340, 44);
      await _mount(tester, c, 1180);
      double inset() => tester
          .widget<Padding>(find.byKey(const ValueKey('inset')))
          .padding
          .resolve(TextDirection.ltr)
          .top;
      expect(inset(), 0);
      c.bounds = const Rect.fromLTWH(500, 12, 340, 742);
      c.geometry.invalidate();
      await tester.pumpAndSettle();
      expect(inset(), 0);
      final panel = tester.getRect(find.byKey(const ValueKey('utility')));
      expect(panel.height, 742);
      expect(panel.left, 12);
    },
  );
  testWidgets(
    'width transition blocks commands focus and semantics until onEnd',
    (tester) async {
      final c = _Control();
      await _mount(tester, c, 390);
      tester.view.physicalSize = const Size(250, 844);
      await tester.pump();
      for (var i = 0; i < 7; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        _expectInteraction(tester, false);
      }
      await tester.pumpAndSettle();
      _expectInteraction(tester, true);
    },
  );
  testWidgets('floating vertical toolbar never creates a top strip', (
    tester,
  ) async {
    final c = _Control()..bounds = const Rect.fromLTWH(12, 12, 56, 420);
    await _mount(tester, c, 390);
    final padding = tester
        .widget<Padding>(find.byKey(const ValueKey('inset')))
        .padding
        .resolve(TextDirection.ltr);
    expect(padding.top, 0);
    _expectInteraction(tester, true);
  });
}
