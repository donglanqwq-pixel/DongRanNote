import 'dart:convert';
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
import 'package:lightweight_notes/ui/toolbar_geometry.dart';

const _out = String.fromEnvironment(
  'NOTE_RENDER_DIR',
  defaultValue: 'artifacts/reports/verification/toolbar-motion-grid-latest',
);
Finder _key(String key) => find.byKey(ValueKey(key));

void main() {
  // Eight 44-pixel slots must overflow the horizontal row for the scroll case.
  for (final width in [350.0, 1100.0]) {
    for (final dark in [false, true]) {
      testWidgets('16ms actual drag envelope $width dark=$dark', (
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
        final boundary = GlobalKey(), root = GlobalKey();
        final geometry = FloatingToolbarGeometry();
        var notifications = 0, presses = 0;
        geometry.addListener(() => notifications++);
        final saved = <ToolbarPlacement>[];
        await tester.pumpWidget(
          MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: ThemeData(
              brightness: dark ? Brightness.dark : Brightness.light,
            ),
            home: MediaQuery(
              data: MediaQueryData(
                size: Size(width, 844),
                padding: const EdgeInsets.fromLTRB(12, 44, 18, 34),
                textScaler: const TextScaler.linear(1.6),
              ),
              child: RepaintBoundary(
                key: boundary,
                child: Scaffold(
                  backgroundColor: dark
                      ? const Color(0xff16171b)
                      : const Color(0xfff9f8f5),
                  body: Stack(
                    key: root,
                    children: [
                      FloatingToolbar(
                        geometry: geometry,
                        onPlacementChanged: saved.add,
                        secondaryChildren: [
                          for (final (i, icon) in [
                            LucideIcons.square,
                            LucideIcons.clipboard,
                            LucideIcons.type,
                            LucideIcons.imagePlus,
                            LucideIcons.folder,
                            LucideIcons.panelsTopLeft,
                            LucideIcons.eyeOff,
                            LucideIcons.settings,
                          ].indexed)
                            IconButton(
                              key: ValueKey('extra-$i'),
                              onPressed: () => presses++,
                              icon: Icon(icon),
                            ),
                        ],
                        children: [
                          for (var i = 0; i < 10; i++)
                            InputToolButton(
                              key: ValueKey('main-$i'),
                              label: 'main-$i',
                              icon: LucideIcons.penLine,
                              pencilSelected: i == 2,
                              fingerSelected: i == 3,
                              onSelected: (_) => presses++,
                              onLongPress: () {},
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final records = <Map<String, Object?>>[];
        final prefix = '${width.toInt()}-${dark ? 'dark' : 'light'}';
        addTearDown(() async {
          await tester.runAsync(() async {
            final file = File('$_out/$prefix-frames.json');
            await file.parent.create(recursive: true);
            await file.writeAsString(
              const JsonEncoder.withIndent('  ').convert(records),
            );
          });
        });
        final grip = _key('toolbar-drag-handle');
        final surface = _key('floating-toolbar');
        Rect? previousSurface;
        var previousNotifications = notifications;
        List<double> rect(Rect r) => [r.left, r.top, r.width, r.height];
        List<double> point(Offset p) => [p.dx, p.dy];
        double orientation() {
          final rotation = tester.widget<Transform>(
            find.descendant(of: grip, matching: find.byType(Transform)).first,
          );
          return math.atan2(
                rotation.transform.entry(1, 0),
                rotation.transform.entry(0, 0),
              ) /
              (math.pi / 2);
        }

        double secondaryProgress() {
          final row = _key('toolbar-secondary-actions');
          if (row.evaluate().isEmpty) return 0;
          return tester
              .widget<FadeTransition>(
                find
                    .ancestor(of: row, matching: find.byType(FadeTransition))
                    .first,
              )
              .opacity
              .value;
        }

        void record(String phase, int ms) {
          final bounds = tester.getRect(surface);
          final local = geometry.boundsIn(
            root.currentContext!.findRenderObject()! as RenderBox,
          )!;
          final secondary = _key('toolbar-secondary-actions');
          final opacity = secondaryProgress();
          final axis = orientation();
          if (axis > .001 && axis < .999) {
            expect(opacity, 0, reason: 'second row retired before axis morph');
          }
          if (secondary.evaluate().isNotEmpty) {
            final ignore = tester.widget<IgnorePointer>(
              find
                  .ancestor(of: secondary, matching: find.byType(IgnorePointer))
                  .first,
            );
            if ((opacity > .001 && opacity < .999) ||
                (axis > .001 && axis < .999)) {
              expect(ignore.ignoring, isTrue);
            }
          }
          records.add({
            'phase': phase,
            'ms': ms,
            'surface': rect(bounds),
            'geometry': rect(local),
            'grip': point(tester.getCenter(grip)),
            'orientation': axis,
            'secondaryProgress': opacity,
            'mainCenters': [
              for (var i = 0; i < 10; i++)
                point(tester.getCenter(_key('main-$i'))),
            ],
            'secondaryCenters': opacity == 0
                ? []
                : [
                    for (var i = 0; i < 8; i++)
                      point(tester.getCenter(_key('extra-$i'))),
                  ],
            'notifications': notifications,
          });
          expect(local, rectMoreOrLessEquals(bounds));
          expect(bounds.left, greaterThanOrEqualTo(8 - .01));
          expect(bounds.right, lessThanOrEqualTo(width - 8 + .01));
          expect(bounds.top, greaterThanOrEqualTo(8 - .01));
          expect(bounds.bottom, lessThanOrEqualTo(836 + .01));
          if (previousSurface != null && previousSurface != bounds) {
            expect(
              notifications,
              greaterThan(previousNotifications),
              reason: '$phase at ${ms}ms changed the presented surface',
            );
          }
          previousSurface = bounds;
          previousNotifications = notifications;
          expect(tester.takeException(), isNull);
        }

        Future<void> shot(String phase, int ms) => tester.runAsync(() async {
          final image =
              await (boundary.currentContext!.findRenderObject()!
                      as RenderRepaintBoundary)
                  .toImage();
          final png = (await image.toByteData(format: ui.ImageByteFormat.png))!
              .buffer
              .asUint8List();
          final decoded = img.decodePng(png)!;
          // Inspect only the compressed derivative, retaining exact render pixels in memory.
          final f = File(
            '$_out/$prefix-$phase-${ms.toString().padLeft(3, '0')}.jpg',
          );
          await f.parent.create(recursive: true);
          await f.writeAsBytes(img.encodeJpg(decoded, quality: 84));
          image.dispose();
        });
        Future<void> frames(String phase, {int count = 42}) async {
          await tester.pump();
          record(phase, 0);
          await shot(phase, 0);
          for (var frame = 1; frame <= count; frame++) {
            final before = tester.getRect(surface), notified = notifications;
            await tester.pump(const Duration(milliseconds: 16));
            record(phase, frame * 16);
            if (before != tester.getRect(surface)) {
              expect(notifications, greaterThan(notified));
            }
            if (frame == 4 &&
                secondaryProgress() > 0 &&
                secondaryProgress() < 1) {
              await tester.tap(_key('extra-0'), warnIfMissed: false);
              expect(presses, 0, reason: 'retiring row cannot dispatch');
            }
            if ([4, 8, 12, 16, 20, 24, 28, 32, 42].contains(frame)) {
              await shot(phase, frame * 16);
            }
          }
        }

        Future<void> settleFrames(String phase) async {
          await tester.pump();
          record(phase, 0);
          var ms = 0;
          while (tester.binding.hasScheduledFrame) {
            expect(ms, lessThan(2000), reason: '$phase did not settle');
            await tester.pump(const Duration(milliseconds: 16));
            ms += 16;
            record(phase, ms);
          }
          await shot(phase, ms);
        }

        record('initial', 0);
        if (width == 350) {
          final primaryBefore = tester.getCenter(_key('main-0'));
          final secondaryBefore = tester.getCenter(_key('extra-0'));
          await tester.drag(_key('toolbar-actions'), const Offset(-81, 0));
          await tester.pumpAndSettle();
          final primaryAfter = tester.getCenter(_key('main-0'));
          expect(primaryAfter.dx, lessThan(primaryBefore.dx));
          expect(tester.getCenter(_key('extra-0')), secondaryBefore);
          final origin = tester.getCenter(grip).dx;
          for (var i = 0; i < 10; i++) {
            final slot = (tester.getCenter(_key('main-$i')).dx - origin) / 44;
            expect(slot, closeTo(slot.roundToDouble(), .01));
          }
          await tester.drag(
            _key('toolbar-secondary-actions'),
            const Offset(-81, 0),
          );
          await tester.pumpAndSettle();
          expect(tester.getCenter(_key('main-0')), primaryAfter);
          expect(
            tester.getCenter(_key('extra-0')).dx,
            lessThan(secondaryBefore.dx),
          );
          for (var i = 0; i < 8; i++) {
            final slot = (tester.getCenter(_key('extra-$i')).dx - origin) / 44;
            expect(slot, closeTo(slot.roundToDouble(), .01));
          }
          record('scrolled-grid', 0);
          await shot('scrolled-grid', 0);
          await tester.drag(_key('toolbar-actions'), const Offset(1000, 0));
          await tester.drag(
            _key('toolbar-secondary-actions'),
            const Offset(1000, 0),
          );
          await tester.pumpAndSettle();
        }
        // A real, uninterrupted pointer path: do not update dock via a test-only state setter.
        final drag = await tester.startGesture(tester.getCenter(grip));
        await drag.moveTo(Offset(width / 2, 730));
        await frames('top-bottom');
        final side = Offset(48, 270);
        await drag.moveTo(side);
        await frames('bottom-left');
        // Reverse during the contraction, then reverse again while controls are retired.
        await drag.moveTo(Offset(width - 60, 270));
        await frames('fast-reverse-lead', count: 3);
        await drag.moveTo(side);
        await frames('fast-reverse-return', count: 2);
        await drag.moveTo(Offset(width - 60, 270));
        await frames('fast-reverse');
        await drag.up();
        await settleFrames('fast-reverse-release');
        expect(saved.single.dock, 'right');
        expect(presses, 0);
        final origin = tester.getCenter(grip).dy;
        final secondaryRow = tester.getRect(_key('toolbar-secondary-actions'));
        final leading = secondaryRow.height - 8 * 44;
        expect(leading, greaterThanOrEqualTo(0));
        for (var i = 0; i < 8; i++) {
          final offset = tester.getCenter(_key('extra-$i')).dy - origin;
          expect(offset, closeTo(leading + i * 44, .01));
        }
        for (var i = 0; i < 10; i++) {
          expect(
            (tester.getCenter(_key('main-$i')).dy - origin) / 44,
            closeTo(i + 1, .01),
          );
        }
        await tester.tap(_key('extra-0'));
        expect(presses, 1);
        // This row fits: dragging moves the whole toolbar, not a scroll offset.
        await tester.drag(
          _key('toolbar-secondary-actions'),
          const Offset(0, -81),
        );
        await tester.pumpAndSettle();
        final movedOrigin = tester.getCenter(grip).dy;
        expect(movedOrigin, closeTo(origin - 81, .01));
        for (var i = 0; i < 8; i++) {
          final offset = tester.getCenter(_key('extra-$i')).dy - movedOrigin;
          expect(offset, closeTo(leading + i * 44, .01));
        }
        // Continuous 16ms pointer updates reproduce crossing the center while
        // still dragging. On a phone this also passes the nearest side edge.
        final continuous = await tester.startGesture(tester.getCenter(grip));
        await continuous.moveTo(Offset(width / 2, 90));
        await settleFrames('continuous-start');
        for (var frame = 0; frame <= 42; frame++) {
          final pointer = Offset(width / 2, 90 + frame * 15.0);
          await continuous.moveTo(pointer);
          await tester.pump(const Duration(milliseconds: 16));
          record('continuous-center', frame * 16);
          final actual = tester.getCenter(grip),
              bounds = tester.getRect(surface);
          if ((actual.dx - pointer.dx).abs() > .01) {
            expect(
              (bounds.left - 8).abs() < .01 ||
                  (bounds.right - (width - 8)).abs() < .01,
              isTrue,
            );
          }
          if ((actual.dy - pointer.dy).abs() > .01) {
            expect(
              (bounds.top - 8).abs() < .01 || (bounds.bottom - 836).abs() < .01,
              isTrue,
            );
          }
          if ([0, 12, 20, 28, 36, 42].contains(frame)) {
            await shot('continuous-center', frame * 16);
          }
        }
        await continuous.up();
        await settleFrames('continuous-release');
        expect(saved.last.dock, 'bottom');
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
        geometry.dispose();
      });
    }
  }
}
