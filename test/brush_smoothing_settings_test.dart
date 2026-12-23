import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/ui/brush_popover.dart';

void main() {
  testWidgets('smoothing applies immediately and survives properties remount', (
    tester,
  ) async {
    var preset = const BrushPreset();
    final control = find.byWidgetPredicate(
      (widget) => widget is Slider && widget.label == '平滑',
    );
    Future<Slider> open() async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 340,
              child: BrushProperties(
                initial: preset,
                recentColors: const [],
                onChanged: (value) => preset = value,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(control);
      await tester.pumpAndSettle();
      return tester.widget<Slider>(control);
    }

    var slider = await open();
    expect(slider.value, 1);
    expect(find.text('应用'), findsNothing);
    expect(find.text('取消'), findsNothing);
    slider.onChanged!(.35);
    await tester.pump();
    expect(preset.smoothing, .35);
    expect(tester.widget<Slider>(control).value, .35);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    expect(find.byType(BrushProperties), findsNothing);
    expect(preset.smoothing, .35);
    slider = await open();
    expect(slider.value, .35);
    slider.onChanged!(0);
    await tester.pump();
    expect(preset.smoothing, 0);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    expect(preset.smoothing, 0);
    slider = await open();
    expect(slider.value, 0);
    expect(tester.takeException(), isNull);
  });
}
