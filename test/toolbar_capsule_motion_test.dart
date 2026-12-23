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
import 'package:lightweight_notes/ui/toolbar_geometry.dart';

void main() {
  for (final width in [390.0, 1100.0]) {
    for (final dark in [false, true]) {
      for (final scrolled in width == 390 && dark ? [false, true] : [false]) {
        testWidgets(
          'axis morph paints a narrow capsule not its AABB $width dark=$dark scrolled=$scrolled',
          (tester) async {
            tester.view.physicalSize = Size(width, 844);
            tester.view.devicePixelRatio = 1;
            addTearDown(tester.view.reset);
            await tester.runAsync(() async {
              await (FontLoader('packages/lucide_icons_flutter/Lucide')
                    ..addFont(
                      rootBundle.load(
                        'packages/lucide_icons_flutter/assets/lucide.ttf',
                      ),
                    ))
                  .load();
            });
            final boundary = GlobalKey(), root = GlobalKey();
            final geometry = FloatingToolbarGeometry();
            await tester.pumpWidget(
              MaterialApp(
                debugShowCheckedModeBanner: false,
                builder: (context, child) =>
                    MediaQuery(data: MediaQuery.of(context), child: child!),
                theme: ThemeData(
                  brightness: dark ? Brightness.dark : Brightness.light,
                ),
                home: Scaffold(
                  backgroundColor: const Color(0xffe8edf4),
                  body: RepaintBoundary(
                    key: boundary,
                    child: Stack(
                      key: root,
                      children: [
                        FloatingToolbar(
                          geometry: geometry,
                          onPlacementChanged: (_) {},
                          secondaryChildren: [
                            for (var i = 0; i < 8; i++)
                              IconButton(
                                onPressed: () {},
                                icon: const Icon(LucideIcons.square),
                              ),
                          ],
                          children: [
                            for (var i = 0; i < 10; i++)
                              IconButton(
                                onPressed: () {},
                                icon: const Icon(LucideIcons.penLine),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            );
            await tester.pumpAndSettle();
            if (scrolled) {
              await tester.drag(
                find.byKey(const ValueKey('toolbar-actions')),
                const Offset(-81, 0),
              );
              await tester.pumpAndSettle();
            }
            final handle = find.byKey(const ValueKey('toolbar-drag-handle'));
            final drag = await tester.startGesture(tester.getCenter(handle));
            await drag.moveTo(const Offset(48, 300));
            await tester.pump();
            Offset? liveAxisPoint;
            void verifyVisibleGlyphs() {
              liveAxisPoint = null;
              final clipFinder = find
                  .descendant(
                    of: find.byKey(const ValueKey('floating-toolbar')),
                    matching: find.byType(ClipPath),
                  )
                  .first;
              final clip = tester.renderObject<RenderClipPath>(clipFinder);
              final path = clip.clipper!.getClip(clip.size);
              final origin = tester.getTopLeft(clipFinder);
              final viewport = tester.getRect(
                find.byKey(const ValueKey('toolbar-actions')),
              );
              var visible = 0, index = 0;
              final morph = (clip.clipper as dynamic).diagonal as bool;
              for (final element
                  in find
                      .descendant(
                        of: find.byKey(const ValueKey('toolbar-actions')),
                        matching: find.byType(Icon),
                      )
                      .evaluate()) {
                final box = element.renderObject! as RenderBox;
                final rect = MatrixUtils.transformRect(
                  box.getTransformTo(null),
                  Offset.zero & box.size,
                );
                final dynamic cell = tester.renderObject(
                  find.byKey(ValueKey('toolbar-primary-morph-cell-${index++}')),
                );
                if (morph && cell.paintOpacity == 0) continue;
                if (!rect.overlaps(viewport)) continue;
                if (morph) {
                  expect(rect.left, greaterThanOrEqualTo(viewport.left - .01));
                  expect(rect.top, greaterThanOrEqualTo(viewport.top - .01));
                  expect(rect.right, lessThanOrEqualTo(viewport.right + .01));
                  expect(rect.bottom, lessThanOrEqualTo(viewport.bottom + .01));
                }
                final painted = morph
                    ? rect
                    : rect.intersect(viewport).intersect(origin & clip.size);
                if (painted.isEmpty) continue;
                visible++;
                final inner = painted.deflate(
                  math.min(.1, math.min(painted.width, painted.height) / 4),
                );
                for (final point in [
                  inner.topLeft,
                  inner.topRight,
                  inner.bottomLeft,
                  inner.bottomRight,
                  inner.center,
                ]) {
                  expect(
                    path.contains(point - origin),
                    isTrue,
                    reason:
                        'visible glyph paint $painted must stay inside the live row clip',
                  );
                }
                liveAxisPoint ??= painted.center;
              }
              expect(visible, greaterThan(2));
              if (morph) {
                final bounds = path.getBounds();
                expect(bounds.left, greaterThanOrEqualTo(-.01));
                expect(bounds.top, greaterThanOrEqualTo(-.01));
                expect(bounds.right, lessThanOrEqualTo(clip.size.width + .01));
                expect(
                  bounds.bottom,
                  lessThanOrEqualTo(clip.size.height + .01),
                );
              }
            }

            var midframe = false;
            for (var frame = 0; frame < 42; frame++) {
              await tester.pump(const Duration(milliseconds: 16));
              final rotation = tester
                  .widget<Transform>(
                    find
                        .descendant(
                          of: handle,
                          matching: find.byType(Transform),
                        )
                        .first,
                  )
                  .transform;
              final t =
                  math.atan2(rotation.entry(1, 0), rotation.entry(0, 0)) /
                  (math.pi / 2);
              if (t > .001 && t < .999) verifyVisibleGlyphs();
              if (t > .4 && t < .6) {
                midframe = true;
                break;
              }
            }
            expect(
              midframe,
              isTrue,
              reason: 'capture the actual axis morph, not a settled endpoint',
            );
            final bounds = tester.getRect(
              find.byKey(const ValueKey('floating-toolbar')),
            );
            expect(bounds.width, greaterThan(150));
            expect(bounds.height, greaterThan(150));
            expect(
              geometry.boundsIn(
                root.currentContext!.findRenderObject()! as RenderBox,
              ),
              rectMoreOrLessEquals(bounds),
            );
            expect(tester.getCenter(handle), const Offset(48, 300));
            await tester.runAsync(() async {
              final image =
                  await (boundary.currentContext!.findRenderObject()!
                          as RenderRepaintBoundary)
                      .toImage();
              final bytes = (await image.toByteData(
                format: ui.ImageByteFormat.png,
              ))!.buffer.asUint8List();
              final decoded = img.decodePng(bytes)!;
              const before = bool.fromEnvironment('TOOLBAR_CAPSULE_BEFORE');
              final file = File(
                'artifacts/reports/verification/toolbar-motion-grid-latest/capsule-${before ? 'before' : 'after'}-${width.toInt()}-${dark ? 'dark' : 'light'}${scrolled ? '-scrolled' : ''}-mid.jpg',
              );
              await file.parent.create(recursive: true);
              final paper = img.Image(
                width: decoded.width,
                height: decoded.height,
              );
              img.fill(paper, color: img.ColorRgb8(232, 237, 244));
              img.compositeImage(paper, decoded);
              await file.writeAsBytes(img.encodeJpg(paper, quality: 87));
              image.dispose();
              // These points are inside the old rectangular fill and far from the
              // diagonal toolbar. Both the glass and old rectangular outline must
              // leave the underlying canvas untouched.
              for (final p in [
                Offset(
                  bounds.left + bounds.width * .75,
                  bounds.top + bounds.height * .25,
                ),
                Offset(
                  bounds.left + bounds.width * .25,
                  bounds.top + bounds.height * .75,
                ),
                Offset(bounds.right - 2, bounds.top + bounds.height * .5),
                Offset(bounds.left + 2, bounds.top + bounds.height * .5),
              ]) {
                expect(
                  decoded.getPixel(p.dx.round(), p.dy.round()).a,
                  0,
                  reason: 'off-axis pixel $p must be transparent',
                );
              }
              expect(
                decoded
                    .getPixel(
                      liveAxisPoint!.dx.round(),
                      liveAxisPoint!.dy.round(),
                    )
                    .a,
                greaterThan(100),
                reason: 'axis still carries glass',
              );
            });
            // Verify the arrival half as well as the captured middle frame.
            for (var frame = 0; frame < 20; frame++) {
              await tester.pump(const Duration(milliseconds: 16));
              verifyVisibleGlyphs();
            }
            await drag.up();
            await tester.pumpAndSettle();
            await tester.pumpWidget(const SizedBox());
            geometry.dispose();
            expect(tester.takeException(), isNull);
          },
        );
      }
    }
  }
}
