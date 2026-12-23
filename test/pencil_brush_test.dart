import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/ui/brush_popover.dart';

import 'support/font_fixtures.dart';

void main() {
  setUpAll(() async {
    final text = FontLoader('PencilVerification')
      ..addFont(loadFontFixture('assets/fonts/NotoSansSC-Regular.ttf'));
    await text.load();
    final icons = FontLoader('packages/lucide_icons_flutter/Lucide');
    icons.addFont(
      rootBundle.load('packages/lucide_icons_flutter/assets/lucide.ttf'),
    );
    await icons.load();
  });
  testWidgets(
    'brush glass keeps pen types, one recent row, HSL rails and immediate edits',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final capture = GlobalKey();
      final changes = <BrushPreset>[];
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(fontFamily: 'PencilVerification'),
          home: Scaffold(
            backgroundColor: const Color(0xfffbfaf6),
            body: Center(
              child: RepaintBoundary(
                key: capture,
                child: SizedBox(
                  width: 340,
                  child: Material(
                    color: const Color(0xf2ffffff),
                    borderRadius: BorderRadius.circular(26),
                    child: BrushProperties(
                      inline: true,
                      initial: const BrushPreset(color: 0xff3b82f6),
                      recentColors: const [0xffff0000, 0xff0000ff],
                      onChanged: changes.add,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final palette = find.byKey(const ValueKey('brush-primary-palette'));
      expect(tester.getSize(palette), const Size(308, 115.5));
      expect(
        tester.getSize(find.byKey(const ValueKey('brush-hsl-card'))),
        const Size(308, 136),
      );
      expect(find.text('最近颜色'), findsOneWidget);
      expect(find.bySemanticsLabel('HSL 饱和度与亮度色彩区域'), findsNothing);
      for (final key in ['brush-hue', 'brush-saturation', 'brush-lightness']) {
        expect(find.byKey(ValueKey(key)), findsOneWidget);
      }
      expect(find.byType(ChoiceChip), findsNWidgets(BrushKind.values.length));
      await tester.tap(find.text('铅笔'));
      await tester.pump();
      expect(changes.last.kind, BrushKind.pencil);
      expect(find.text('应用'), findsNothing);
      tester.widget<Slider>(find.byKey(const ValueKey('brush-hue'))).onChanged!(
        320,
      );
      await tester.pump();
      expect(
        HSLColor.fromColor(Color(changes.last.color)).hue,
        closeTo(320, 1),
      );
      tester.widget<Slider>(find.byKey(const ValueKey('brush-hue'))).onChanged!(
        220,
      );
      tester
          .widget<Slider>(find.byKey(const ValueKey('brush-width')))
          .onChanged!(8);
      tester
          .widget<Slider>(find.byKey(const ValueKey('brush-opacity')))
          .onChanged!(.4);
      await tester.pumpAndSettle();
      expect(changes.last.width, 8);
      expect(changes.last.opacity, closeTo(.4, .0001));
      expect(changes.last.pressureEnabled, const BrushPreset().pressureEnabled);
      final boundary =
          capture.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      await tester.runAsync(() async {
        final raster = await boundary.toImage(pixelRatio: 2);
        final bytes = await raster.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        );
        final jpg = image.encodeJpg(
          image.Image.fromBytes(
            width: raster.width,
            height: raster.height,
            bytes: bytes!.buffer,
            numChannels: 4,
          ),
          quality: 85,
        );
        raster.dispose();
        final directory = Directory('artifacts/reports/verification/pencil/components');
        await directory.create(recursive: true);
        await File('${directory.path}/brush-properties.jpg').writeAsBytes(jpg);
      });
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'HSL and opacity rails expose true values and correct thumb direction',
    (tester) async {
      final semanticsHandle = tester.ensureSemantics();
      try {
        BrushPreset? changed;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 340,
                height: 560,
                child: BrushProperties(
                  inline: true,
                  initial: BrushPreset(
                    color: HSLColor.fromAHSL(
                      1,
                      220,
                      .4,
                      .6,
                    ).toColor().toARGB32(),
                    opacity: .3,
                  ),
                  recentColors: const [],
                  onChanged: (value) => changed = value,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        SemanticsNode control(String key) {
          final nodes = <SemanticsNode>[];
          bool visit(SemanticsNode node) {
            if (node.getSemanticsData().flagsCollection.isSlider) {
              nodes.add(node);
            }
            node.visitChildren(visit);
            return true;
          }

          visit(tester.getSemantics(find.byKey(ValueKey(key))));
          expect(nodes, hasLength(1));
          return nodes.single;
        }

        for (final entry in [
          ('brush-saturation', 'S', .4),
          ('brush-lightness', 'L', .6),
          ('brush-opacity', '不透明度', .3),
        ]) {
          final finder = find.byKey(ValueKey(entry.$1));
          await tester.ensureVisible(finder);
          await tester.pumpAndSettle();
          final slider = tester.widget<Slider>(finder);
          final node = control(entry.$1);
          expect(node.getSemanticsData().label, entry.$2);
          expect(
            node.getSemanticsData().value,
            '${entry.$2} ${entry.$3.toStringAsFixed(2)}',
          );
          final thumb = SemanticsBinding.instance
              .getRectOfSemanticsNodeInViewCoordinates(
                tester.view.viewId,
                node.id,
              )!;
          final track = tester.getRect(finder);
          const inset = 12.0;
          final fraction = entry.$1 == 'brush-opacity'
              ? slider.value
              : 1 - slider.value;
          expect(
            thumb.center.dx,
            closeTo(
              track.left + inset + (track.width - 2 * inset) * fraction,
              .1,
            ),
          );
          tester.binding.performSemanticsAction(
            ui.SemanticsActionEvent(
              type: ui.SemanticsAction.increase,
              viewId: tester.view.viewId,
              nodeId: node.id,
            ),
          );
          await tester.pumpAndSettle();
          final actual = entry.$1 == 'brush-opacity'
              ? changed!.opacity
              : entry.$1 == 'brush-saturation'
              ? HSLColor.fromColor(Color(changed!.color)).saturation
              : HSLColor.fromColor(Color(changed!.color)).lightness;
          expect(actual, greaterThan(slider.value));
          expect(
            tester.widget<Slider>(finder).value,
            greaterThan(slider.value),
          );
        }
        expect(find.byTooltip('笔触与精确色值'), findsNothing);
        expect(find.bySemanticsLabel('HSL 饱和度与亮度色彩区域'), findsNothing);
        tester
            .widget<Slider>(find.byKey(const ValueKey('brush-hue')))
            .onChanged!(130);
        await tester.pumpAndSettle();
        expect(
          tester.widget<Slider>(find.byKey(const ValueKey('brush-hue'))).value,
          130,
        );
        expect(HSLColor.fromColor(Color(changed!.color)).hue, closeTo(130, 1));
        expect(find.byTooltip('关闭笔设置'), findsNothing);
        expect(tester.takeException(), isNull);
      } finally {
        semanticsHandle.dispose();
      }
    },
  );

  testWidgets(
    'narrow large-type properties keep HSL rails and smoothing reachable',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          home: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(2)),
            child: Scaffold(
              body: SizedBox(
                width: 280,
                height: 480,
                child: BrushProperties(
                  inline: true,
                  initial: const BrushPreset(),
                  recentColors: const [0xffff0000],
                  onChanged: (_) {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      for (final key in ['brush-hue', 'brush-saturation', 'brush-lightness']) {
        final slider = find.byKey(ValueKey(key));
        await tester.ensureVisible(slider);
        await tester.pumpAndSettle();
        expect(slider.hitTestable(), findsOneWidget);
      }
      expect(find.byTooltip('笔触与精确色值'), findsNothing);
      expect(find.bySemanticsLabel('HSL 饱和度与亮度色彩区域'), findsNothing);
      await tester.scrollUntilVisible(
        find.text('平滑'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('平滑').hitTestable(), findsOneWidget);
      expect(find.text('倾角与侧锋'), findsNothing);
      expect(find.text('压感'), findsNothing);
      expect(find.text('速度变化'), findsNothing);
      expect(find.text('常用颜色'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
