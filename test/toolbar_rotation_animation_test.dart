import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:lightweight_notes/ui/floating_toolbar.dart';

void main() {
  testWidgets('a secondary drag survives reflow, release, cancel and re-grab', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1180, 820);
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(top: 44, bottom: 34);
    addTearDown(tester.view.reset);
    final saved = <ToolbarPlacement>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: FloatingToolbar(
            onPlacementChanged: saved.add,
            secondaryChildren: [
              IconButton(
                tooltip: 'start',
                onPressed: () {},
                icon: const Icon(LucideIcons.type),
              ),
            ],
            children: [
              for (var n = 0; n < 6; n++)
                IconButton(onPressed: () {}, icon: const Icon(LucideIcons.pen)),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final bar = find.byKey(const ValueKey('floating-toolbar'));
    final handle = find.byKey(const ValueKey('toolbar-drag-handle'));
    expect(tester.getTopLeft(bar).dy, lessThan(44));
    final a = await tester.startGesture(
      tester.getCenter(find.byTooltip('start')),
    );
    await a.moveTo(const Offset(45, 320));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 185));
    expect(find.byTooltip('start'), findsNothing);
    await a.moveTo(const Offset(52, 435));
    await a.up();
    await tester.pumpAndSettle();
    expect(saved.single.dock, 'left');
    final b = await tester.startGesture(tester.getCenter(handle));
    await b.moveTo(const Offset(605, 805));
    await tester.pump();
    await b.cancel();
    await tester.pumpAndSettle();
    expect(saved.length, 1);
    final c = await tester.startGesture(tester.getCenter(handle));
    await c.moveTo(const Offset(470, 785));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 210));
    await c.up();
    await tester.pump();
    var width = tester.getSize(bar).width;
    for (var i = 0; i < 35; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      final current = tester.getSize(bar).width;
      expect(current, greaterThanOrEqualTo(width - .01));
      width = current;
    }
    expect(tester.getBottomRight(bar).dy, greaterThan(820 - 34));
    expect(saved.last.dock, 'bottom');
    expect(saved.length, 2);
  });
  for (final width in [390.0, 1100.0]) {
    testWidgets(
      'staged rotation painted envelopes stay inside toolbar throughout width=$width',
      (tester) async {
        tester.view.physicalSize = Size(width, 844);
        tester.view.devicePixelRatio = 1;
        tester.view.padding = const FakeViewPadding(top: 44, bottom: 34);
        addTearDown(tester.view.reset);
        final boundary = GlobalKey();
        await tester.runAsync(() async {
          await (FontLoader('packages/lucide_icons_flutter/Lucide')..addFont(
                rootBundle.load(
                  'packages/lucide_icons_flutter/assets/lucide.ttf',
                ),
              ))
              .load();
        });
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(
              brightness: width > 720 ? Brightness.dark : Brightness.light,
            ),
            home: MediaQuery(
              data: MediaQueryData(
                size: Size(width, 844),
                padding: const EdgeInsets.only(top: 44, bottom: 34),
                textScaler: const TextScaler.linear(1.6),
              ),
              child: RepaintBoundary(
                key: boundary,
                child: Scaffold(
                  body: FloatingToolbar(
                    onPlacementChanged: (_) {},
                    secondaryChildren: [
                      for (var i = 0; i < 4; i++)
                        IconButton(
                          tooltip: 'secondary-$i',
                          onPressed: () {},
                          icon: const Icon(LucideIcons.shapes, size: 20),
                        ),
                    ],
                    children: [
                      for (var i = 0; i < 11; i++)
                        IconButton(
                          tooltip: 'primary-$i',
                          onPressed: () {},
                          icon: const Icon(LucideIcons.pen, size: 20),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final gesture = await tester.startGesture(
          tester.getCenter(find.byKey(const ValueKey('toolbar-drag-handle'))),
        );
        await gesture.moveTo(const Offset(42, 300));
        await tester.pump();
        for (final elapsed in [64, 128, 192, 256, 320, 384, 448, 512, 640]) {
          await tester.pump(Duration(milliseconds: elapsed == 640 ? 128 : 64));
          final toolbar = tester.getRect(
            find.byKey(const ValueKey('floating-toolbar')),
          );
          for (final group in [
            ('primary', 11, 'toolbar-actions'),
            ('secondary', 4, 'toolbar-secondary-actions'),
          ]) {
            if (find.byKey(ValueKey(group.$3)).evaluate().isEmpty) continue;
            final viewport = tester.getRect(find.byKey(ValueKey(group.$3)));
            for (var i = 0; i < group.$2; i++) {
              final icon = tester.getRect(
                find.descendant(
                  of: find.byTooltip('${group.$1}-$i'),
                  matching: find.byType(Icon),
                ),
              );
              // Retraction clips the old row before the axis morph. Its
              // unpainted glyph bounds are not a visual overflow; inspect the
              // actual viewport intersection throughout both motion stages.
              final painted = icon.intersect(viewport);
              if (painted.isEmpty) continue;
              for (final clip in [viewport, toolbar]) {
                expect(
                  painted.left,
                  greaterThanOrEqualTo(clip.left - .01),
                  reason: '${group.$1}-$i left at $elapsed',
                );
                expect(
                  painted.top,
                  greaterThanOrEqualTo(clip.top - .01),
                  reason: '${group.$1}-$i top at $elapsed',
                );
                expect(
                  painted.right,
                  lessThanOrEqualTo(clip.right + .01),
                  reason: '${group.$1}-$i right at $elapsed',
                );
                expect(
                  painted.bottom,
                  lessThanOrEqualTo(clip.bottom + .01),
                  reason: '${group.$1}-$i bottom at $elapsed',
                );
              }
            }
          }
          await tester.runAsync(() async {
            final image =
                await (boundary.currentContext!.findRenderObject()!
                        as RenderRepaintBoundary)
                    .toImage();
            final bytes = await image.toByteData(
              format: ui.ImageByteFormat.png,
            );
            final file = File(
              'artifacts/reports/verification/pencil/components/rotation-${width.toInt()}-$elapsed.png',
            );
            await file.parent.create(recursive: true);
            await file.writeAsBytes(bytes!.buffer.asUint8List());
            image.dispose();
          });
        }
        await gesture.up();
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('toolbar transition preserves drag and controls', (tester) async {
    tester.view.physicalSize = const Size(800, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.runAsync(() async {
      await (FontLoader('packages/lucide_icons_flutter/Lucide')..addFont(
            rootBundle.load('packages/lucide_icons_flutter/assets/lucide.ttf'),
          ))
          .load();
    });
    final boundaryKey = GlobalKey();
    final saved = <ToolbarPlacement>[];
    var presses = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(size: const Size(800, 600)),
          child: RepaintBoundary(
            key: boundaryKey,
            child: Scaffold(
              body: FloatingToolbar(
                onPlacementChanged: saved.add,
                children: [
                  for (var i = 0; i < 6; i++)
                    IconButton(
                      tooltip: 'Tool $i',
                      onPressed: () => presses++,
                      icon: const Icon(LucideIcons.pen),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final handle = find.byKey(const ValueKey('toolbar-drag-handle'));
    final palette = find.byKey(const ValueKey('floating-toolbar'));
    final original = tester.getSize(palette);
    final gesture = await tester.startGesture(tester.getCenter(handle));
    await gesture.moveTo(const Offset(42, 200));
    await tester.pump();

    expect(tester.getSize(palette), original);
    await tester.pump(const Duration(milliseconds: 75));
    final intermediate = tester.getSize(palette);
    expect(intermediate.width, lessThan(original.width));
    expect(intermediate.width, greaterThan(48));
    expect(intermediate.height, greaterThan(original.height));
    expect(tester.getCenter(handle), const Offset(42, 200));
    await tester.runAsync(() async {
      final boundary =
          boundaryKey.currentContext!.findRenderObject()!
              as RenderRepaintBoundary;
      final image = await boundary.toImage();
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      final file = File('artifacts/reports/verification/toolbar-rotation-midpoint.png');
      await file.parent.create(recursive: true);
      await file.writeAsBytes(bytes!.buffer.asUint8List());
      image.dispose();
    });
    // Reverse before completion: no duplicate widgets or lost pointer.
    await gesture.moveTo(const Offset(350, 32));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    await gesture.moveTo(const Offset(42, 200));
    await tester.pump();
    await tester.pumpAndSettle();

    expect(find.byTooltip('Tool 0'), findsOneWidget);
    expect(tester.getCenter(handle), const Offset(42, 200));
    expect(saved, isEmpty);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(saved.single.dock, 'left');
    await tester.tap(find.byTooltip('Tool 0'));
    await tester.pump();
    expect(presses, 1);
    expect(tester.takeException(), isNull);
  });
}
