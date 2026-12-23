import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:lightweight_notes/ui/floating_toolbar.dart';
import 'package:lightweight_notes/ui/input_tool_button.dart';

void main() {
  testWidgets('property lifecycle blocks focus until the panel is stable', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(900, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final focus = FocusNode();
    final anchor = GlobalKey();
    late StateSetter update;
    var dock = 'top', count = 0;
    var visible = true;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, set) {
              update = set;
              return FloatingToolbar(
                dock: dock,
                propertyAnchorKey: anchor,
                onPlacementChanged: (_) {},
                properties: visible
                    ? SizedBox(
                        width: 240,
                        height: 150,
                        child: IconButton(
                          focusNode: focus,
                          icon: const Icon(LucideIcons.plus),
                          onPressed: () => count++,
                        ),
                      )
                    : null,
                children: [
                  SizedBox(key: anchor, width: 44, height: 44),
                  const SizedBox(width: 44, height: 44),
                ],
              );
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    focus.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(count, 1);
    update(() => dock = 'left');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(focus.hasFocus, isFalse);
    expect(focus.canRequestFocus, isFalse);
    focus.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(count, 1);
    await tester.pumpAndSettle();
    expect(focus.canRequestFocus, isTrue);
    focus.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(count, 2);
    update(() => visible = false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 32));
    expect(focus.hasFocus, isFalse);
    expect(focus.canRequestFocus, isFalse);
    focus.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(count, 2);
    await tester.pumpWidget(const SizedBox());
    focus.dispose();
  });

  testWidgets('hidden attachment restores the complete primary border', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(900, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    var position = const Offset(.4, .1);
    late StateSetter update;
    final pen = GlobalKey(), boundary = GlobalKey();
    await tester.pumpWidget(
      MaterialApp(
        home: StatefulBuilder(
          builder: (context, set) {
            update = set;
            return RepaintBoundary(
              key: boundary,
              child: Scaffold(
                body: FloatingToolbar(
                  position: position,
                  propertyAnchorKey: pen,
                  onPlacementChanged: (_) {},
                  properties: const SizedBox(width: 240, height: 150),
                  children: [
                    for (var i = 0; i < 6; i++)
                      SizedBox(key: i == 3 ? pen : null, width: 44, height: 44),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    update(() => position = const Offset(.4, .95));
    await tester.pump();
    var checked = false;
    for (var frame = 0; frame < 30 && !checked; frame++) {
      final dynamic connection = tester
          .widget<CustomPaint>(
            find.byWidgetPredicate(
              (w) =>
                  w is CustomPaint &&
                  w.painter.runtimeType.toString() == '_ToolPropertyConnection',
            ),
          )
          .painter;
      final dynamic outline = tester
          .widget<CustomPaint>(
            find.byWidgetPredicate(
              (w) =>
                  w is CustomPaint &&
                  w.foregroundPainter.runtimeType.toString() ==
                      '_ToolbarOutline',
            ),
          )
          .foregroundPainter;
      final effective = (connection.opacity as double Function())();
      expect((outline.connectionOpacity as double Function())(), effective);
      if (effective == 0) {
        final toolbar = tester.getRect(
          find.byKey(const ValueKey('floating-toolbar')),
        );
        final x = tester.getCenter(find.byKey(pen)).dx;
        final y = outline.gapAtBottom == true
            ? toolbar.bottom - .6
            : toolbar.top + .6;
        await tester.runAsync(() async {
          final image =
              await (boundary.currentContext!.findRenderObject()!
                      as RenderRepaintBoundary)
                  .toImage();
          final bytes = (await image.toByteData(
            format: ui.ImageByteFormat.png,
          ))!.buffer.asUint8List();
          final pixels = img.decodePng(bytes)!;
          final center = pixels.getPixel(x.round(), y.round());
          final neighbor = pixels.getPixel((x - 24).round(), y.round());
          expect((center.r - neighbor.r).abs(), lessThanOrEqualTo(2));
          expect((center.g - neighbor.g).abs(), lessThanOrEqualTo(2));
          expect((center.b - neighbor.b).abs(), lessThanOrEqualTo(2));
          final file = File(
            'artifacts/reports/verification/frontend-toolbar-round/property-phases/hidden-full-border.jpg',
          );
          await file.parent.create(recursive: true);
          await file.writeAsBytes(img.encodeJpg(pixels, quality: 86));
          image.dispose();
        });
        checked = true;
      }
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(
      checked,
      isTrue,
      reason:
          'exercise local placement opacity0 while controller is still open',
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
  for (final width in [390.0, 1100.0]) {
    testWidgets('properties retire before axis and enter after settling $width', (
      tester,
    ) async {
      tester.view.physicalSize = Size(width, 844);
      tester.view.devicePixelRatio = 1;

      addTearDown(tester.view.reset);

      await tester.runAsync(() async {
        await (FontLoader('packages/lucide_icons_flutter/Lucide')..addFont(
              rootBundle.load(
                'packages/lucide_icons_flutter/assets/lucide.ttf',
              ),
            ))
            .load();
      });
      final pen = GlobalKey(), boundary = GlobalKey();
      final saved = <ToolbarPlacement>[];
      await tester.pumpWidget(
        MaterialApp(
          home: RepaintBoundary(
            key: boundary,
            child: Scaffold(
              body: FloatingToolbar(
                position: const Offset(.4, .15),
                propertyAnchorKey: pen,
                onPlacementChanged: saved.add,
                properties: const SizedBox(width: 240, height: 150),
                children: [
                  for (var i = 0; i < 3; i++)
                    IconButton(
                      onPressed: () {},
                      icon: const Icon(LucideIcons.undo2),
                    ),
                  InputToolButton(
                    key: pen,
                    icon: LucideIcons.penLine,
                    label: 'pen',
                    pencilSelected: true,
                    fingerSelected: false,
                    propertiesActive: true,
                    onSelected: (_) {},
                    onLongPress: () {},
                  ),
                  IconButton(
                    onPressed: () {},
                    icon: const Icon(LucideIcons.ellipsis),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final grip = find.byKey(const ValueKey('toolbar-drag-handle'));
      double angle() {
        final transform = tester
            .widget<Transform>(
              find.descendant(of: grip, matching: find.byType(Transform)).first,
            )
            .transform;
        return math.atan2(transform.entry(1, 0), transform.entry(0, 0)) /
            (math.pi / 2);
      }

      double opacity() => tester
          .widget<FadeTransition>(
            find
                .descendant(
                  of: find.byKey(const ValueKey('toolbar-properties-position')),
                  matching: find.byType(FadeTransition),
                )
                .first,
          )
          .opacity
          .value;
      void expectSharedPaintOpacity() {
        final dynamic placement = tester.renderObject(
          find.byKey(const ValueKey('property-placement-opacity')),
        );
        final dynamic connection = tester
            .widget<CustomPaint>(
              find.byWidgetPredicate(
                (w) =>
                    w is CustomPaint &&
                    w.painter.runtimeType.toString() ==
                        '_ToolPropertyConnection',
              ),
            )
            .painter;
        expect(
          (connection.opacity as double Function())(),
          closeTo(opacity() * (placement.opacity as double), 1e-9),
          reason: 'content and connected glass must use one paint alpha',
        );
      }

      Future<void> capture(int frame) => tester.runAsync(() async {
        final image =
            await (boundary.currentContext!.findRenderObject()!
                    as RenderRepaintBoundary)
                .toImage();
        final data = (await image.toByteData(format: ui.ImageByteFormat.png))!
            .buffer
            .asUint8List();
        final file = File(
          'artifacts/reports/verification/frontend-toolbar-round/property-phases/$width-$frame.jpg',
        );
        await file.parent.create(recursive: true);
        await file.writeAsBytes(
          img.encodeJpg(img.decodePng(data)!, quality: 83),
        );
        image.dispose();
      });
      expect(opacity(), 1);
      final drag = await tester.startGesture(tester.getCenter(grip));
      await drag.moveTo(const Offset(36, 300));
      await tester.pump();
      var fadingFrames = 0, rotationFrames = 0, enteringFrames = 0;
      for (var frame = 0; frame < 55; frame++) {
        expectSharedPaintOpacity();
        final t = angle(), alpha = opacity();
        if (t > .001 && t < .999) {
          rotationFrames++;
          expect(
            alpha,
            0,
            reason: 'no property/blue connection while rotating at frame$frame',
          );
        } else if (t < .001 && alpha > 0 && alpha < 1) {
          fadingFrames++;
        } else if (t > .999 && alpha > 0 && alpha < 1) {
          enteringFrames++;
        }
        if ([0, 4, 8, 12, 16, 20, 24, 28, 36, 48].contains(frame)) {
          await capture(frame);
        }
        await tester.pump(const Duration(milliseconds: 16));
      }

      expect(fadingFrames, greaterThanOrEqualTo(8));
      expect(rotationFrames, greaterThanOrEqualTo(8));
      expect(enteringFrames, greaterThanOrEqualTo(3));

      expect(angle(), closeTo(1, .001));
      expect(opacity(), 1);
      await drag.moveTo(Offset(width / 2, 45));
      await tester.pump(const Duration(milliseconds: 80));
      await drag.moveTo(Offset(width - 32, 300));
      await tester.pump(const Duration(milliseconds: 96));
      await drag.moveTo(Offset(width / 2, 45));
      for (var i = 0; i < 55; i++) {
        expectSharedPaintOpacity();
        final t = angle();
        if (t > .001 && t < .999) expect(opacity(), 0);
        await tester.pump(const Duration(milliseconds: 16));
      }
      await drag.up();
      await tester.pumpAndSettle();
      expect(saved.single.dock, 'top');
      expect(angle(), closeTo(0, .001));
      expect(opacity(), 1);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }
}
