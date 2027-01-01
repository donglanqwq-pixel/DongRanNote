import 'support/test_view.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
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
  int toolbarClicks = 0;
  final workspaceCommands = <String>[];
  late StateSetter update;
}

Future<void> _mount(
  WidgetTester tester,
  _Control control,
  double width, {
  bool workspace = false,
}) async {
  tester.useView(Size(width, 844));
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
              child: Stack(
                fit: StackFit.expand,
                children: [
                  EditorUtilityPanels(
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
                        child: workspace
                            ? Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Row(
                                    children: [
                                      const Expanded(child: Text('笔记与页面')),
                                      SizedBox.square(
                                        dimension: 44,
                                        child: IconButton(
                                          key: const ValueKey(
                                            'workspace-close',
                                          ),
                                          icon: const Icon(LucideIcons.x),
                                          onPressed: () => control.update(() {
                                            control.workspaceCommands.add(
                                              'close',
                                            );
                                            control.visible = false;
                                          }),
                                        ),
                                      ),
                                    ],
                                  ),
                                  for (final command in ['折叠纸张', '平行纸面'])
                                    SizedBox(
                                      height: 44,
                                      child: TextButton(
                                        key: ValueKey(command),
                                        onPressed: () => control
                                            .workspaceCommands
                                            .add(command),
                                        child: Text(command),
                                      ),
                                    ),
                                ],
                              )
                            : Align(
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
                  if (workspace)
                    AnimatedBuilder(
                      animation: control.geometry.widgetChanges,
                      builder: (context, _) => Stack(
                        children: [
                          if (control.bounds case final bounds?)
                            Positioned.fromRect(
                              rect: bounds,
                              child: GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTap: () => control.toolbarClicks++,
                                child: const ColoredBox(color: Colors.red),
                              ),
                            ),
                        ],
                      ),
                    ),
                ],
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
  for (final width in [320.0, 396.0, 1180.0]) {
    for (final dock in ['left', 'right']) {
      testWidgets(
        'side double toolbar leaves reachable workspace commands $dock $width',
        (tester) async {
          final c = _Control()
            ..dock = dock
            ..bounds = Rect.fromLTWH(
              dock == 'left' ? 0 : width - 112,
              0,
              112,
              600,
            );
          await _mount(tester, c, width, workspace: true);
          final parent = tester.getRect(find.byType(EditorUtilityPanels));
          final panel = tester.getRect(find.byKey(const ValueKey('utility')));
          final expectedWidth = (width - 132).clamp(
            0.0,
            width < 600 ? 280.0 : 340.0,
          );
          expect(panel.width, closeTo(expectedWidth, .01));
          expect(panel.top, parent.top + 12);
          expect(panel.bottom, parent.bottom - 12);
          final toolbar = c.bounds!.shift(parent.topLeft);
          expect(panel.overlaps(toolbar), isFalse);
          expect(
            dock == 'left'
                ? panel.left - toolbar.right
                : toolbar.left - panel.right,
            greaterThanOrEqualTo(8),
          );
          for (final name in ['折叠纸张', '平行纸面']) {
            final command = find.byKey(ValueKey(name));
            expect(tester.getSize(command).height, 44);
            expect(tester.getSize(command).width, greaterThanOrEqualTo(44));
            await tester.tap(command);
          }
          final close = find.byKey(const ValueKey('workspace-close'));
          expect(tester.getSize(close), const Size.square(44));
          await tester.tap(close);
          await tester.pumpAndSettle();
          expect(c.workspaceCommands, ['折叠纸张', '平行纸面', 'close']);
          expect(c.toolbarClicks, 0);
          expect(find.byKey(const ValueKey('utility')), findsNothing);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }
  testWidgets(
    'side second row expansion and rapid reversal retain continuous width and isolate commands',
    (tester) async {
      final c = _Control()
        ..dock = 'right'
        ..bounds = const Rect.fromLTWH(264, 0, 56, 600);
      await _mount(tester, c, 320, workspace: true);
      double width() =>
          tester.getSize(find.byKey(const ValueKey('utility'))).width;
      expect(width(), 244);
      final held = await tester.startGesture(
        tester.getCenter(find.byKey(const ValueKey('折叠纸张'))),
      );
      c.bounds = const Rect.fromLTWH(208, 0, 112, 600);
      c.geometry.invalidate();
      await tester.pump();
      await held.up();
      expect(c.workspaceCommands, isEmpty);
      await tester.pump(const Duration(milliseconds: 110));
      final middle = width();
      expect(middle, inExclusiveRange(188, 244));
      expect(find.byKey(const ValueKey('折叠纸张')).hitTestable(), findsNothing);
      c.bounds = const Rect.fromLTWH(264, 0, 56, 600);
      c.geometry.invalidate();
      await tester.pump();
      expect(width(), closeTo(middle, .01));
      await tester.pump(const Duration(milliseconds: 110));
      expect(width(), greaterThan(middle));
      await tester.pumpAndSettle();
      expect(width(), 244);
      await tester.tap(find.byKey(const ValueKey('折叠纸张')));
      c.bounds = const Rect.fromLTWH(208, 0, 112, 600);
      c.geometry.invalidate();
      await tester.pumpAndSettle();
      expect(width(), 188);
      await tester.tap(find.byKey(const ValueKey('平行纸面')));
      expect(c.workspaceCommands, ['折叠纸张', '平行纸面']);
      expect(c.toolbarClicks, 0);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'floating vertical bar and nonoverlapping side bar keep target width',
    (tester) async {
      final c = _Control()
        ..dock = 'right'
        ..position = const Offset(.5, .5)
        ..bounds = const Rect.fromLTWH(180, 0, 112, 600);
      await _mount(tester, c, 396);
      expect(tester.getSize(find.byKey(const ValueKey('utility'))).width, 280);
      c.update(() {
        c.position = null;
        // While the right-docked toolbar is moving, its saved dock has
        // not yet changed. Crossing the pane must not unmount the panel.
        c.bounds = const Rect.fromLTWH(8, 0, 112, 600);
      });
      await tester.pumpAndSettle();
      expect(tester.getSize(find.byKey(const ValueKey('utility'))).width, 280);
      c.update(() {
        c.bounds = const Rect.fromLTWH(340, 0, 56, 600);
      });
      await tester.pumpAndSettle();
      expect(tester.getSize(find.byKey(const ValueKey('utility'))).width, 280);
      expect(tester.takeException(), isNull);
    },
  );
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
