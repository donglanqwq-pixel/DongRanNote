import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/ui/floating_toolbar.dart';

import 'support/font_fixtures.dart';

void main() {
  for (final width in [390.0, 1100.0]) {
    for (final dark in [false, true]) {
      testWidgets('real editor full glyphs and rounded axis caps $width dark=$dark', (
        tester,
      ) async {
        tester.view.physicalSize = Size(width, 844);
        tester.view.devicePixelRatio = 1;
        tester.view.padding = const FakeViewPadding(
          left: 12,
          top: 44,
          right: 18,
          bottom: 34,
        );
        tester.view.viewPadding = const FakeViewPadding(
          left: 12,
          top: 44,
          right: 18,
          bottom: 34,
        );
        tester.platformDispatcher.textScaleFactorTestValue = 1.6;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await tester.runAsync(() async {
          for (final font in {
            'NotoSansSC': 'assets/fonts/NotoSansSC-Regular.ttf',
            'packages/lucide_icons_flutter/Lucide':
                'packages/lucide_icons_flutter/assets/lucide.ttf',
            'MaterialIcons': 'fonts/MaterialIcons-Regular.otf',
          }.entries) {
            await (FontLoader(
              font.key,
            )..addFont(loadFontFixture(font.value))).load();
          }
        });
        final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
        await repo.saveSettings({'theme': dark ? 'dark' : 'light'});
        await repo.createNotebook('圆头逐帧验证');
        final boundary = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: NotesApp(repository: repo),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('圆头逐帧验证'));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.byTooltip('更多工具'));
        await tester.tap(find.byTooltip('更多工具'));
        await tester.pumpAndSettle();
        final records = <Map<String, Object?>>[];
        final grip = find.byKey(const ValueKey('toolbar-drag-handle'));
        final palette = find.byKey(const ValueKey('floating-toolbar'));
        var partialOpacity = 0, verifiedGlyphs = 0;
        double axis() {
          final m = tester
              .widget<Transform>(
                find
                    .descendant(of: grip, matching: find.byType(Transform))
                    .first,
              )
              .transform;
          return math.atan2(m.entry(1, 0), m.entry(0, 0)) / (math.pi / 2);
        }

        Future<void> frame(String phase, int index) async {
          final clipFinder = find
              .descendant(of: palette, matching: find.byType(ClipPath))
              .first;
          final clip = tester.renderObject<RenderClipPath>(clipFinder);
          final path = clip.clipper!.getClip(clip.size);
          final origin = tester.getTopLeft(clipFinder);
          final viewport = tester.getRect(
            find.byKey(const ValueKey('toolbar-actions')),
          );
          final morph = (clip.clipper as dynamic).diagonal as bool;
          final toolbar = tester.widget<FloatingToolbar>(
            find.byType(FloatingToolbar),
          );
          final alphas = <double>[];
          if (morph) {
            final bounds = path.getBounds();
            expect(bounds.left, greaterThanOrEqualTo(-.01));
            expect(bounds.top, greaterThanOrEqualTo(-.01));
            expect(bounds.right, lessThanOrEqualTo(clip.size.width + .01));
            expect(bounds.bottom, lessThanOrEqualTo(clip.size.height + .01));
          }
          for (var i = 0; i < toolbar.children.length; i++) {
            final cellFinder = find.byKey(
              ValueKey('toolbar-primary-morph-cell-$i'),
            );
            final dynamic cell = tester.renderObject(cellFinder);
            final alpha = cell.paintOpacity as double;
            alphas.add(alpha);
            if (alpha > 0 && alpha < 1) partialOpacity++;
            if (!morph || alpha == 0) continue;
            for (final icon
                in find
                    .descendant(of: cellFinder, matching: find.byType(Icon))
                    .evaluate()) {
              final box = icon.renderObject! as RenderBox;
              final rect = MatrixUtils.transformRect(
                box.getTransformTo(null),
                Offset.zero & box.size,
              );
              // No viewport intersection exemption: every painted glyph must be
              // complete, including an appearing or disappearing terminal cell.
              expect(
                rect.left,
                greaterThanOrEqualTo(viewport.left - .01),
                reason: 'partial glyph $i left',
              );
              expect(
                rect.top,
                greaterThanOrEqualTo(viewport.top - .01),
                reason: 'partial glyph $i top',
              );
              expect(
                rect.right,
                lessThanOrEqualTo(viewport.right + .01),
                reason: 'partial glyph $i right',
              );
              expect(
                rect.bottom,
                lessThanOrEqualTo(viewport.bottom + .01),
                reason: 'partial glyph $i bottom',
              );
              for (final p in [
                rect.topLeft,
                rect.topRight,
                rect.bottomLeft,
                rect.bottomRight,
              ]) {
                expect(
                  path.contains(p - origin),
                  isTrue,
                  reason: 'glyph $i cut by capsule in $phase frame=$index',
                );
              }
              verifiedGlyphs++;
            }
          }
          // A round terminal cap only touches the outermost column/row near a
          // tangent. A long vertical/horizontal run is the old sheared tail.
          int longestRun(bool vertical) {
            var run = 0, longest = 0;
            final limit = (vertical ? clip.size.height : clip.size.width)
                .floor();
            for (var p = 0; p < limit; p++) {
              final point = vertical
                  ? Offset(clip.size.width - .25, p.toDouble())
                  : Offset(p.toDouble(), clip.size.height - .25);
              run = path.contains(point) ? run + 1 : 0;
              longest = math.max(longest, run);
            }
            return longest;
          }

          if (morph && axis() > .2 && axis() < .8) {
            expect(
              longestRun(true),
              lessThanOrEqualTo(12),
              reason: 'flat vertical cut at terminal cap',
            );
            expect(
              longestRun(false),
              lessThanOrEqualTo(12),
              reason: 'flat horizontal cut at terminal cap',
            );
          }
          final rect = tester.getRect(palette);
          final measured = toolbar.geometry!.boundsIn(
            boundary.currentContext!.findRenderObject()! as RenderBox,
          );
          expect(measured, rectMoreOrLessEquals(rect));
          records.add({
            'phase': phase,
            'frame': index,
            'ms': index * 16,
            'axis': axis(),
            'surface': [rect.left, rect.top, rect.width, rect.height],
            'grip': [tester.getCenter(grip).dx, tester.getCenter(grip).dy],
            'alphas': alphas,
            'glyphsVerified': verifiedGlyphs,
            'morph': morph,
          });
          if (index % 2 == 0) {
            await tester.runAsync(() async {
              final image =
                  await (boundary.currentContext!.findRenderObject()!
                          as RenderRepaintBoundary)
                      .toImage();
              final png = (await image.toByteData(
                format: ui.ImageByteFormat.png,
              ))!.buffer.asUint8List();
              final file = File(
                'artifacts/reports/verification/toolbar-motion-grid-latest/editor-envelope-${width.toInt()}-${dark ? 'dark' : 'light'}-$phase-${index.toString().padLeft(2, '0')}.jpg',
              );
              await file.parent.create(recursive: true);
              await file.writeAsBytes(
                img.encodeJpg(img.decodePng(png)!, quality: 86),
              );
              image.dispose();
            });
          }
          expect(tester.takeException(), isNull);
        }

        final drag = await tester.startGesture(tester.getCenter(grip));
        await drag.moveTo(const Offset(48, 270));
        await tester.pump();
        for (var i = 0; i <= 42; i++) {
          await tester.pump(const Duration(milliseconds: 16));
          await frame('left-turn', i);
        }
        await drag.moveTo(Offset(width - 60, 270));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 48));
        await drag.moveTo(Offset(width / 2, 100));
        await tester.pump();
        for (var i = 0; i <= 42; i++) {
          if (i == 12) await drag.moveTo(const Offset(48, 270));
          await tester.pump(const Duration(milliseconds: 16));
          await frame('reverse', i);
        }
        await drag.up();
        await tester.pumpAndSettle();
        expect(verifiedGlyphs, greaterThan(20));
        if (width == 390) {
          expect(
            partialOpacity,
            greaterThan(0),
            reason: 'terminal whole-cell fade is exercised',
          );
        }
        await tester.runAsync(() async {
          await File(
            'artifacts/reports/verification/toolbar-motion-grid-latest/editor-envelope-${width.toInt()}-${dark ? 'dark' : 'light'}-frames.json',
          ).writeAsString(const JsonEncoder.withIndent('  ').convert(records));
        });
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
        await repo.close();
      });
    }
  }
}
