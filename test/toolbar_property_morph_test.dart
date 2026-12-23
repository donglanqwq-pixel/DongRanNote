import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/ui/floating_toolbar.dart';

class _InkUnderMenu extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = Colors.white);
    canvas.drawRect(
      Rect.fromLTWH(0, 196, size.width, 8),
      Paint()..color = Colors.black,
    );
  }

  @override
  bool shouldRepaint(_InkUnderMenu oldDelegate) => false;
}

void main() {
  testWidgets(
    'closing glass releases its blur before removal, toolbar stays stable',
    (tester) async {
      tester.view.physicalSize = const Size(900, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final boundary = GlobalKey(), anchor = GlobalKey();
      late StateSetter update;
      var visible = false;
      await tester.pumpWidget(
        MaterialApp(
          home: RepaintBoundary(
            key: boundary,
            child: StatefulBuilder(
              builder: (context, set) {
                update = set;
                return Stack(
                  children: [
                    Positioned.fill(
                      child: CustomPaint(painter: _InkUnderMenu()),
                    ),
                    FloatingToolbar(
                      onPlacementChanged: (_) {},
                      propertyAnchorKey: anchor,
                      properties: visible
                          ? const SizedBox(
                              key: ValueKey('pen'),
                              width: 300,
                              height: 260,
                            )
                          : null,
                      children: [
                        SizedBox(key: anchor, width: 44, height: 44),
                        const SizedBox(width: 44, height: 44),
                      ],
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      Future<img.Image> pixels() async => (await tester.runAsync(() async {
        final image =
            await (boundary.currentContext!.findRenderObject()!
                    as RenderRepaintBoundary)
                .toImage();
        try {
          return img.decodePng(
            (await image.toByteData(format: ui.ImageByteFormat.png))!.buffer
                .asUint8List(),
          )!;
        } finally {
          image.dispose();
        }
      }))!;
      final toolbar = tester.getRect(
        find.byKey(const ValueKey('floating-toolbar')),
      );
      final toolbarPoint = Offset(toolbar.center.dx, toolbar.bottom - 8);
      final baseline = await pixels();
      update(() => visible = true);
      await tester.pumpAndSettle();
      final panel = tester.getRect(
        find.byKey(const ValueKey('toolbar-property-bar')),
      );
      expect(panel.contains(Offset(panel.center.dx, 200)), isTrue);
      final open = await pixels();
      final x = panel.center.dx.round();
      final openContrast = open.getPixel(x, 180).r - open.getPixel(x, 200).r;
      update(() => visible = false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 224));
      expect(
        find.byKey(const ValueKey('toolbar-property-bar')),
        findsOneWidget,
      );
      final closing = await pixels();
      final closingContrast =
          closing.getPixel(x, 180).r - closing.getPixel(x, 200).r;
      expect(closingContrast, greaterThan(180));
      expect(closingContrast, greaterThan(openContrast + 120));
      for (final image in [open, closing]) {
        final p = image.getPixel(
          toolbarPoint.dx.round(),
          toolbarPoint.dy.round(),
        );
        final original = baseline.getPixel(
          toolbarPoint.dx.round(),
          toolbarPoint.dy.round(),
        );
        expect(p.r, closeTo(original.r, 1));
        expect(
          image.getPixel(20, 200).r,
          0,
          reason: 'ink outside glass stays intact',
        );
      }
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('toolbar-property-bar')), findsNothing);
    },
  );

  for (final dock in ['top', 'bottom', 'left', 'right']) {
    testWidgets('property size and attachment morph $dock', (tester) async {
      tester.view.physicalSize = const Size(1100, 900);
      tester.view.devicePixelRatio = 1;
      tester.view.padding = const FakeViewPadding(top: 44, bottom: 34);

      addTearDown(tester.view.reset);

      final anchors = List.generate(4, (_) => GlobalKey());
      final focusNodes = List.generate(4, (_) => FocusNode());
      addTearDown(() {
        for (final node in focusNodes) {
          node.dispose();
        }
      });
      final semantics = tester.ensureSemantics();
      late StateSetter update;
      var selected = 0, activations = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, set) {
                update = set;
                return FloatingToolbar(
                  dock: dock,
                  position: const Offset(.45, .3),
                  onPlacementChanged: (_) {},
                  propertyAnchorKey: anchors[selected],
                  properties: SizedBox(
                    key: ValueKey('tool-$selected'),
                    width: selected == 0 ? 320 : 240,
                    height: selected == 0 ? 300 : 110,
                    child: TextButton(
                      focusNode: focusNodes[selected],
                      onPressed: () => activations++,
                      child: const Text('apply'),
                    ),
                  ),
                  children: [
                    for (final key in anchors)
                      SizedBox(key: key, width: 44, height: 44),
                  ],
                );
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final bar = find.byKey(const ValueKey('toolbar-property-bar'));
      focusNodes[0].requestFocus();
      await tester.pump();
      expect(focusNodes[0].hasFocus, isTrue);
      final before = tester.getRect(bar);
      update(() => selected = 2);
      await tester.pump();
      final first = tester.getRect(bar);
      expect(first.size, before.size);
      await tester.pump(const Duration(milliseconds: 96));
      final middle = tester.getRect(bar);

      expect(middle.height, greaterThan(110));
      expect(middle.height, lessThan(300));
      await tester.tap(find.text('apply').last, warnIfMissed: false);
      await tester.pump();
      expect(activations, 0);
      expect(focusNodes[0].hasFocus, isFalse);
      expect(focusNodes[selected].canRequestFocus, isFalse);
      final node = tester.getSemantics(find.text('apply').last);
      expect(
        node.getSemanticsData().label,
        isNot(contains('apply')),
        reason: 'entering action is not exposed for auxiliary activation',
      );

      await tester.pumpAndSettle();
      final after = tester.getRect(bar);
      expect(after.width, closeTo(240, .01));
      expect(after.height, closeTo(110, .01));
      expect(after.topLeft, isNot(before.topLeft));
      expect(middle.topLeft, isNot(after.topLeft));
      await tester.tap(find.text('apply').last);
      expect(activations, 1);
      // Reverse twice before either target settles: latest tool owns arrival.
      update(() => selected = 0);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 64));
      final interrupted = tester.getRect(bar);
      update(() => selected = 3);
      await tester.pump();

      final continued = tester.getRect(bar);
      expect((continued.topLeft - interrupted.topLeft).distance, lessThan(.01));
      expect(continued.width, closeTo(interrupted.width, .01));
      expect(continued.height, closeTo(interrupted.height, .01));

      await tester.pumpAndSettle();
      expect(tester.getSize(bar), const Size(240, 110));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      semantics.dispose();
    });
  }
}
