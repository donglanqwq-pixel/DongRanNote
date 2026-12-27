import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:image/image.dart' as img;
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/ui/editor_screen.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/floating_toolbar.dart';
import 'package:lightweight_notes/ui/tool_properties.dart';

import 'support/font_fixtures.dart';

import 'package:lightweight_notes/ui/input_tool_button.dart';
import 'package:lightweight_notes/ui/toolbar_connected_glass.dart';

void main() {
  setUpAll(() async {
    for (final entry in {
      'NotoSansSC': 'assets/fonts/NotoSansSC-Regular.ttf',
      'packages/lucide_icons_flutter/Lucide':
          'packages/lucide_icons_flutter/assets/lucide.ttf',
    }.entries) {
      await (FontLoader(
        entry.key,
      )..addFont(loadFontFixture(entry.value))).load();
    }
  });
  for (final config in [
    (390.0, 844.0, Brightness.light, 1.0),
    (412.0, 900.0, Brightness.dark, 1.0),
    (400.0, 844.0, Brightness.light, 1.0),
    // Distinct widths identify the saved left-handed / roomy-grid preferences
    // and the narrow Windows control without overwriting optional captures.
    (411.0, 844.0, Brightness.dark, 1.0),
    (418.0, 844.0, Brightness.light, 1.0),
    (391.0, 844.0, Brightness.light, 1.0),
    (320.0, 720.0, Brightness.dark, 1.6),
    (844.0, 390.0, Brightness.light, 1.0),
    (1024.0, 844.0, Brightness.light, 1.0),
  ]) {
    testWidgets('phone toolbar layout ${config.$1}x${config.$2}', (
      tester,
    ) async {
      tester.view.physicalSize = Size(config.$1, config.$2);
      tester.view.devicePixelRatio = 1;
      tester.view.padding = const FakeViewPadding(top: 24, bottom: 24);
      addTearDown(tester.view.reset);
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final note = await repo.createNotebook('工具比例');
      if (config.$1 == 400) {
        await repo.saveSettings({
          'toolbarDock': 'left',
          'toolbarX': 0.0,
          'toolbarY': 0.2,
        });
      }
      if (config.$1 == 411) await repo.saveSettings({'leftHanded': true});
      if (config.$1 == 418) await repo.saveSettings({'compactToolbar': false});
      final key = GlobalKey();
      Future<void> capture(String suffix) async {
        const output = String.fromEnvironment('NOTE_RENDER_DIR');
        if (output.isEmpty) return;
        await tester.runAsync(() async {
          final image =
              await (key.currentContext!.findRenderObject()!
                      as RenderRepaintBoundary)
                  .toImage();
          final bytes = (await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          ))!;
          final decoded = img.Image.fromBytes(
            width: image.width,
            height: image.height,
            bytes: bytes.buffer,
            numChannels: 4,
          );
          await Directory(output).create(recursive: true);
          await File('$output/${config.$1}x${config.$2}$suffix.jpg')
              .writeAsBytes(img.encodeJpg(decoded, quality: 82));
          image.dispose();
        });
      }

      await tester.pumpWidget(
        RepaintBoundary(
          key: key,
          child: MaterialApp(
            theme: buildNoteTheme(config.$3).copyWith(
              platform: config.$1 == 391
                  ? TargetPlatform.windows
                  : TargetPlatform.android,
            ),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(config.$4)),
              child: child!,
            ),
            home: EditorScreen(repository: repo, notebook: note),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final toolbar = tester.widget<FloatingToolbar>(
        find.byType(FloatingToolbar),
      );
      await capture('-initial');
      expect(toolbar.scale, config.$1 == 391 ? 2 / 3 : 1);
      expect(
        toolbar.cellExtent,
        config.$1 == 391 ? 44 * 2 / 3 : (config.$1 == 418 ? 48 : 44),
      );
      expect(find.byTooltip('更多工具').hitTestable(), findsOneWidget);
      expect(find.byTooltip('书写笔').hitTestable(), findsOneWidget);
      await tester.ensureVisible(find.byTooltip('圈选'));
      await tester.pumpAndSettle();
      final primaryScroll = tester
          .widget<SingleChildScrollView>(
            find.byKey(const ValueKey('toolbar-actions')),
          )
          .controller!;
      final sourceScrollOffset = primaryScroll.offset;
      await tester.longPress(find.byTooltip('圈选'));
      await tester.pump(const Duration(milliseconds: 80));
      await capture('-open80');
      await tester.pumpAndSettle();
      expect(find.byType(ToolProperties), findsOneWidget);
      expect(primaryScroll.offset, closeTo(sourceScrollOffset, .1));
      final panel = tester.getSize(find.byType(ToolProperties));
      void checkSource() {
        final source = find.byWidgetPredicate(
          (w) => w is InputToolButton && w.label == '圈选',
        );
        expect(source.hitTestable(), findsOneWidget);
        final glass = tester.widget<ConnectedToolbarGlass>(
          find.byType(ConnectedToolbarGlass),
        );
        final geometry = glass.geometry()!;
        expect(
          (geometry.anchor + geometry.globalOrigin - tester.getCenter(source))
              .distance,
          lessThan(1.5),
        );
      }

      checkSource();
      if (config.$1 < 600 && config.$1 != 391) {
        expect(panel.width, lessThanOrEqualTo(300));
      }
      await capture('');
      await tester.tap(find.byTooltip('单指工具'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('移动').last);
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 200));
      expect(repo.settings['fingerTool'], 'move');
      expect(primaryScroll.offset, closeTo(sourceScrollOffset, .1));
      checkSource();
      if (config.$1 == 320) {
        final records = <Map<String, Object?>>[];
        const output = String.fromEnvironment('NOTE_RENDER_DIR');
        addTearDown(() async {
          if (output.isEmpty) return;
          await tester.runAsync(() async {
            await Directory(output).create(recursive: true);
            await File('$output/${config.$1}x${config.$2}-frames.json')
                .writeAsString(
                  const JsonEncoder.withIndent('  ').convert(records),
                );
          });
        });
        final geometry = toolbar.geometry!;
        var notifications = 0;
        void notified() => notifications++;
        geometry.addListener(notified);
        addTearDown(() => geometry.removeListener(notified));
        Rect? previousSurface;
        var previousNotifications = 0;
        List<double> rect(Rect value) => [
          value.left,
          value.top,
          value.width,
          value.height,
        ];
        void record(String phase, int ms) {
          final root = key.currentContext!.findRenderObject()! as RenderBox;
          final surface = tester.getRect(find.byKey(geometry.surfaceKey));
          final reported = geometry.boundsIn(root)!;
          final glassFinder = find.byType(ConnectedToolbarGlass);
          final glass = glassFinder.evaluate().isEmpty
              ? null
              : tester.widget<ConnectedToolbarGlass>(glassFinder);
          final connection = glass?.geometry();
          final opacity = glass?.opacity() ?? 0;
          final panelFinder = find.byKey(
            const ValueKey('toolbar-property-bar'),
          );
          final panel = panelFinder.evaluate().isEmpty
              ? null
              : tester.getRect(panelFinder);
          records.add({
            'phase': phase,
            'ms': ms,
            'surface': rect(surface),
            'geometry': rect(reported.shift(root.localToGlobal(Offset.zero))),
            'connectedToolbar': connection == null
                ? null
                : rect(connection.toolbar.shift(connection.globalOrigin)),
            'panel': panel == null ? null : rect(panel),
            'connectedPanel': connection == null
                ? null
                : rect(connection.panel.shift(connection.globalOrigin)),
            'panelOpacity': opacity,
            'notifications': notifications,
          });
          final reason = '$phase at ${ms}ms';
          expect(
            reported.shift(root.localToGlobal(Offset.zero)),
            rectMoreOrLessEquals(surface),
            reason: reason,
          );
          expect(surface.left, greaterThanOrEqualTo(8 - .01), reason: reason);
          expect(surface.right, lessThanOrEqualTo(312 + .01), reason: reason);
          expect(surface.top, greaterThanOrEqualTo(8 - .01), reason: reason);
          expect(surface.bottom, lessThanOrEqualTo(712 + .01), reason: reason);
          if (previousSurface != null && previousSurface != surface) {
            expect(
              notifications,
              greaterThan(previousNotifications),
              reason: '$reason changed the presented surface',
            );
          }
          previousSurface = surface;
          previousNotifications = notifications;
          if (connection != null) {
            expect(
              connection.toolbar.shift(connection.globalOrigin),
              rectMoreOrLessEquals(surface),
              reason: reason,
            );
          }
          // A retained panel at zero painted Alpha has no visible envelope.
          // Fading panels are still checked, rather than intersected with the
          // screen first (which would hide an overflow regression).
          if ((opacity * 255).round() > 0) {
            expect(panel, isNotNull, reason: reason);
            expect(connection, isNotNull, reason: reason);
            expect(
              connection!.panel.shift(connection.globalOrigin),
              rectMoreOrLessEquals(panel!),
              reason: reason,
            );
            expect(panel.left, greaterThanOrEqualTo(8 - .01), reason: reason);
            expect(panel.right, lessThanOrEqualTo(312 + .01), reason: reason);
            expect(panel.top, greaterThanOrEqualTo(32 - .01), reason: reason);
            expect(panel.bottom, lessThanOrEqualTo(688 + .01), reason: reason);
            final panelPath = Path()
              ..addRRect(
                RRect.fromRectAndRadius(
                  connection.panel,
                  const Radius.circular(26),
                ),
              );
            final overlap = Path.combine(
              PathOperation.intersect,
              panelPath,
              glass!.toolbarPath(connection.toolbar),
            );
            expect(
              overlap.getBounds().isEmpty,
              isTrue,
              reason: '$reason visible panel is obscured by the toolbar',
            );
          }
          expect(tester.takeException(), isNull, reason: reason);
        }

        Future<void> frames(String phase, int durationMs) async {
          await tester.pump();
          record(phase, 0);
          for (var ms = 0; ms < durationMs;) {
            final remaining = durationMs - ms;
            final step = remaining > 16 ? 16 : remaining;
            await tester.pump(Duration(milliseconds: step));
            ms += step;
            record(phase, ms);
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
        }

        record('properties-open', 0);
        final grip = find.byKey(const ValueKey('toolbar-drag-handle'));
        final drag = await tester.startGesture(tester.getCenter(grip));
        await drag.moveBy(const Offset(20, 20));
        await frames('drag-start', 16);
        await drag.moveTo(const Offset(300, 340));
        await frames('turn-exit', 80);
        await capture('-turn-exit80');
        await frames('turn-mid', 200);
        await capture('-turn-mid280');
        await frames('turn-mid280', 80);
        await capture('-turn-mid360');
        await frames('turn-mid360', 80);
        await capture('-turn-mid440');
        await settleFrames('turn-settle');
        final turned = tester.widget<FloatingToolbar>(
          find.byType(FloatingToolbar),
        );
        final turnedSurface =
            turned.geometry!.surfaceKey.currentContext!.findRenderObject()!
                as RenderBox;
        expect(
          turnedSurface.size.height,
          greaterThan(turnedSurface.size.width),
        );
        await capture('-turned-vertical');
        await drag.moveTo(const Offset(140, 70));
        await frames('turn-reverse', 80);
        await capture('-turn-reverse80');
        await drag.moveTo(const Offset(300, 340));
        await frames('turn-back', 80);
        await capture('-turn-back80');
        await drag.up();
        await tester.pump();
        record('release-before-redrag', 0);
        final redrag = await tester.startGesture(tester.getCenter(grip));
        await redrag.moveBy(const Offset(-20, -20));
        await frames('immediate-redrag-start', 16);
        await redrag.moveTo(const Offset(140, 70));
        await frames('immediate-redrag-reverse', 80);
        await redrag.moveTo(const Offset(300, 340));
        await frames('immediate-redrag-back', 80);
        await redrag.up();
        await settleFrames('immediate-redrag-release');
        checkSource();
        await capture('-turn-settled');
      }
      await tester.tap(find.byTooltip('收起工具属性'));
      await tester.pump(const Duration(milliseconds: 80));
      await capture('-close80');
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byTooltip('更多工具'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('更多工具'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('更多工具'));
      await tester.pumpAndSettle();
      final grip = find.byKey(const ValueKey('toolbar-drag-handle'));
      await tester.drag(grip, const Offset(0, 90));
      await tester.pumpAndSettle();
      expect(grip.hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      await repo.close();
    });
  }
}
