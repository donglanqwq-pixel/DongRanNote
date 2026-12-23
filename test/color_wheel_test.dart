import 'dart:ui' show SemanticsAction;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/ui/color_wheel.dart';

void main() {
  testWidgets('wheel selects hue and saturation; brightness retains hue', (
    tester,
  ) async {
    Color selected = Colors.red;
    await tester.pumpWidget(
      MaterialApp(
        home: StatefulBuilder(
          builder: (context, update) => Scaffold(
            body: SizedBox(
              width: 300,
              child: ColorWheel(
                color: selected,
                onChanged: (color) => update(() => selected = color),
              ),
            ),
          ),
        ),
      ),
    );
    final wheel = find.byKey(const ValueKey('color-wheel'));
    final center = tester.getCenter(wheel);
    await tester.tapAt(center + const Offset(0, 90));
    await tester.pump();
    expect(HSVColor.fromColor(selected).hue, closeTo(90, 1));
    expect(HSVColor.fromColor(selected).saturation, closeTo(.9, .01));
    tester.widget<Slider>(find.byKey(const ValueKey('color-value'))).onChanged!(
      0,
    );
    await tester.pump();
    expect(selected, const Color(0xff000000));
    tester.widget<Slider>(find.byKey(const ValueKey('color-value'))).onChanged!(
      1,
    );
    await tester.pump();
    expect(HSVColor.fromColor(selected).hue, closeTo(90, 1));
    await tester.tapAt(center);
    await tester.pump();
    expect(selected, const Color(0xffffffff));
    final handle = tester.ensureSemantics();
    tester
        .widget<Slider>(find.byKey(const ValueKey('color-saturation')))
        .onChanged!(1);
    await tester.pump();
    final node = tester.getSemantics(find.bySemanticsLabel('色轮'));
    node.owner!.performAction(node.id, SemanticsAction.increase);
    await tester.pump();
    expect(HSVColor.fromColor(selected).hue, closeTo(5, 1));
    final drag = await tester.startGesture(center);
    await drag.moveTo(center + const Offset(-200, 0));
    await drag.up();
    await tester.pump();
    expect(HSVColor.fromColor(selected).saturation, closeTo(1, .01));
    expect(HSVColor.fromColor(selected).hue, closeTo(180, 1));
    handle.dispose();
    expect(tester.takeException(), isNull);
  });

  testWidgets('external A B A changes never reuse a stale wheel selection', (
    tester,
  ) async {
    Color selected = Colors.red;
    late StateSetter update;
    await tester.pumpWidget(
      MaterialApp(
        home: StatefulBuilder(
          builder: (context, set) {
            update = set;
            return Material(
              child: SizedBox(
                width: 300,
                child: ColorWheel(
                  color: selected,
                  onChanged: (color) => update(() => selected = color),
                ),
              ),
            );
          },
        ),
      ),
    );
    final wheel = find.byKey(const ValueKey('color-wheel'));
    await tester.tapAt(tester.getCenter(wheel) + const Offset(80, 0));
    await tester.pump();
    final a = selected;
    update(() => selected = Colors.blue);
    await tester.pump();
    update(() => selected = a);
    await tester.pump();
    tester.widget<Slider>(find.byKey(const ValueKey('color-value'))).onChanged!(
      .5,
    );
    await tester.pump();
    expect(HSVColor.fromColor(selected).hue, closeTo(0, 1));
  });
}
