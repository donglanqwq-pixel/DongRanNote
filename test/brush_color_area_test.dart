import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/ui/brush_popover.dart';

void main() {
  const initial = BrushPreset();

  Future<void> openProperties(
    WidgetTester tester,
    ValueChanged<BrushPreset> onChanged, {
    List<int> recentColors = const [],
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 340,
            child: BrushProperties(
              initial: initial,
              recentColors: recentColors,
              onChanged: onChanged,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('upper HSL is the only color adjustment area', (tester) async {
    await openProperties(tester, (_) {});
    expect(find.bySemanticsLabel('HSL 饱和度与亮度色彩区域'), findsNothing);
    expect(find.byKey(const ValueKey('brush-detailed-hue')), findsNothing);
    for (final name in ['hue', 'saturation', 'lightness']) {
      expect(find.byKey(ValueKey('brush-$name')), findsOneWidget);
    }
    expect(find.text('平滑'), findsOneWidget);
    expect(find.byType(Slider), findsNWidgets(6));
  });

  testWidgets('gray recent swatch preserves hue for upper HSL saturation', (
    tester,
  ) async {
    var preset = initial;
    await openProperties(
      tester,
      (value) => preset = value,
      recentColors: const [0xff808080],
    );
    final hueControl = find.byKey(const ValueKey('brush-hue'));
    tester.widget<Slider>(hueControl).onChanged!(120);
    await tester.pump();
    final gray = find.bySemanticsLabel('颜色 #808080');
    await tester.ensureVisible(gray);
    await tester.pumpAndSettle();
    await tester.tap(gray);
    await tester.pump();
    expect(preset.color, 0xff808080);
    expect(tester.widget<Slider>(hueControl).value, closeTo(120, 1));
    final saturation = find.byKey(const ValueKey('brush-saturation'));
    tester.widget<Slider>(saturation).onChanged!(1);
    await tester.pump();
    final hsl = HSLColor.fromColor(Color(preset.color));
    expect(hsl.hue, closeTo(120, 1));
    expect(hsl.saturation, closeTo(1, .02));
    expect(tester.takeException(), isNull);
  });

  testWidgets('external brush changes A B A leave no stale HSL state', (
    tester,
  ) async {
    var current = initial;
    BrushPreset? latest;
    late StateSetter setExternal;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) {
              setExternal = setState;
              return BrushProperties(
                initial: initial,
                current: current,
                recentColors: const [],
                onChanged: (value) => latest = value,
              );
            },
          ),
        ),
      ),
    );
    final hueControl = find.byKey(const ValueKey('brush-hue'));
    final lightControl = find.byKey(const ValueKey('brush-lightness'));
    double hue() => tester.widget<Slider>(hueControl).value;

    setExternal(() => current = initial.copyWith(color: 0xffff0000));
    await tester.pump();
    expect(hue(), closeTo(0, 1));
    setExternal(() => current = current.copyWith(color: 0xff0000ff));
    await tester.pump();
    expect(hue(), closeTo(240, 1));
    setExternal(() => current = current.copyWith(color: 0xffff0000));
    await tester.pump();
    expect(hue(), closeTo(0, 1));

    tester.widget<Slider>(lightControl).onChanged!(.8);
    await tester.pump();
    expect(latest, isNotNull);
    expect(HSLColor.fromColor(Color(latest!.color)).hue, closeTo(0, 1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('HSL controls apply immediately and unmount keeps it', (
    tester,
  ) async {
    var preset = initial;
    final changes = <BrushPreset>[];
    await openProperties(tester, (value) {
      preset = value;
      changes.add(value);
    });
    Color swatch(String label) =>
        (tester
                    .widget<Container>(
                      find.descendant(
                        of: find.bySemanticsLabel(label),
                        matching: find.byType(Container),
                      ),
                    )
                    .decoration!
                as BoxDecoration)
            .color!;

    expect(find.text('应用'), findsNothing);
    expect(find.text('取消'), findsNothing);
    final hueControl = find.byKey(const ValueKey('brush-hue'));
    tester.widget<Slider>(hueControl).onChanged!(120);
    await tester.pump();
    expect(changes, isNotEmpty);
    expect(HSLColor.fromColor(Color(preset.color)).hue, closeTo(120, 1));
    expect(swatch('新颜色'), Color(preset.color));
    expect(swatch('原颜色'), Color(initial.color));

    tester
        .widget<Slider>(find.byKey(const ValueKey('brush-saturation')))
        .onChanged!(.6);
    await tester.pump();
    tester
        .widget<Slider>(find.byKey(const ValueKey('brush-lightness')))
        .onChanged!(.4);
    await tester.pump();
    final hsl = HSLColor.fromColor(Color(preset.color));
    expect(hsl.hue, closeTo(120, 1));
    expect(hsl.saturation, closeTo(.6, .02));
    expect(hsl.lightness, closeTo(.4, .02));

    final applied = preset.color;
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    expect(find.byType(BrushProperties), findsNothing);
    expect(preset.color, applied);
    expect(changes.last.color, applied);
    expect(tester.takeException(), isNull);
  });
}
