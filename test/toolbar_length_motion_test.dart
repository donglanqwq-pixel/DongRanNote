import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/ui/floating_toolbar.dart';
import 'package:lightweight_notes/ui/toolbar_geometry.dart';

class _Harness extends StatefulWidget {
  const _Harness({super.key, this.dock = 'top', this.property = false});
  final String dock;
  final bool property;
  @override
  State<_Harness> createState() => _HarnessState();
}

class _HarnessState extends State<_Harness> {
  bool extra = true, compact = true;
  final geometry = FloatingToolbarGeometry();
  final anchor = GlobalKey();
  int presses = 0;
  void change({bool? extra, bool? compact}) => setState(() {
    this.extra = extra ?? this.extra;
    this.compact = compact ?? this.compact;
  });
  @override
  void dispose() {
    geometry.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    home: MediaQuery(
      data: MediaQueryData(size: const Size(1100, 900)),
      child: Scaffold(
        body: Stack(
          children: [
            FloatingToolbar(
              dock: widget.dock,
              compact: compact,
              geometry: geometry,
              onPlacementChanged: (_) {},
              propertyAnchorKey: anchor,
              properties: widget.property
                  ? const SizedBox(
                      width: 230,
                      height: 90,
                      child: Text('Properties'),
                    )
                  : null,
              secondaryChildren: widget.property
                  ? const []
                  : [
                      for (var i = 0; i < 8; i++)
                        IconButton(
                          key: ValueKey('secondary-$i'),
                          onPressed: () {},
                          icon: const Icon(LucideIcons.settings),
                        ),
                    ],
              children: [
                for (var i = 0; i < 7; i++)
                  IconButton(
                    key: i == 0 ? anchor : ValueKey('action-$i'),
                    tooltip: 'action-$i',
                    onPressed: () => presses++,
                    icon: const Icon(LucideIcons.penLine),
                  ),
                if (extra)
                  IconButton(
                    key: const ValueKey('capability'),
                    tooltip: 'full',
                    onPressed: () => presses++,
                    icon: const Icon(LucideIcons.maximize),
                  ),
                IconButton(
                  key: const ValueKey('more'),
                  tooltip: 'more',
                  onPressed: () => presses++,
                  icon: const Icon(LucideIcons.ellipsis),
                ),
              ],
            ),
          ],
        ),
      ),
    ),
  );
}

void main() {
  final boundary = GlobalKey();
  Future<GlobalKey<_HarnessState>> mount(
    WidgetTester tester, {
    String dock = 'top',

    bool property = false,
    double width = 1100,
  }) async {
    tester.view.physicalSize = Size(width, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      await (FontLoader('packages/lucide_icons_flutter/Lucide')..addFont(
            rootBundle.load('packages/lucide_icons_flutter/assets/lucide.ttf'),
          ))
          .load();
    });
    final key = GlobalKey<_HarnessState>();
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: _Harness(key: key, dock: dock, property: property),
      ),
    );
    await tester.pumpAndSettle();
    return key;
  }

  Rect toolbar(WidgetTester tester) =>
      tester.getRect(find.byKey(const ValueKey('floating-toolbar')));
  Future<void> capture(WidgetTester tester, String name) async {
    await tester.runAsync(() async {
      final frame =
          await (boundary.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary)
              .toImage();
      final rgba = await frame.toByteData(format: ui.ImageByteFormat.rawRgba);
      final jpg = img.encodeJpg(
        img.Image.fromBytes(
          width: frame.width,
          height: frame.height,
          bytes: rgba!.buffer,
          numChannels: 4,
        ),
        quality: 72,
      );
      final file = File('artifacts/reports/verification/toolbar-length-20261116/$name.jpg');
      await file.parent.create(recursive: true);
      await file.writeAsBytes(jpg);
      frame.dispose();
    });
  }

  for (final dock in ['top', 'bottom', 'left', 'right']) {
    testWidgets(
      'actual toolbar length and trailing icon animate without jumps $dock',
      (tester) async {
        final key = await mount(tester, dock: dock);
        final vertical = dock == 'left' || dock == 'right';
        double length(Rect r) => vertical ? r.height : r.width;
        double slot() {
          final r = toolbar(tester),
              p = tester.getCenter(find.byKey(const ValueKey('more')));
          return vertical ? p.dy - r.top : p.dx - r.left;
        }

        final start = length(toolbar(tester)), startSlot = slot();
        key.currentState!.change(extra: false);
        await tester.pump();
        expect(length(toolbar(tester)), closeTo(start, .01));
        expect(slot(), closeTo(startSlot, .01));
        var previous = start;
        for (var frame = 1; frame <= 14; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
          final current = length(toolbar(tester));
          expect(current, lessThanOrEqualTo(previous + .01));
          expect(previous - current, lessThan(16));
          if (frame == 4) {
            expect(current, inExclusiveRange(start - 44, start));
            expect(slot(), inExclusiveRange(startSlot - 44, startSlot));
          }
          previous = current;
        }
        await tester.pumpAndSettle();
        expect(length(toolbar(tester)), closeTo(start - 44, .01));
        expect(slot(), closeTo(startSlot - 44, .01));
        expect(
          key.currentState!.geometry
              .boundsIn(tester.renderObject(find.byType(Stack).first))!
              .size,
          toolbar(tester).size,
        );
        key.currentState!.change(extra: true);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 64));
        expect(length(toolbar(tester)), inExclusiveRange(start - 44, start));
        await tester.pumpAndSettle();
        expect(length(toolbar(tester)), closeTo(start, .01));
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      },
    );
  }
  testWidgets(
    'length retargets continuously with properties open and blocks moving actions',
    (tester) async {
      final key = await mount(tester, property: true);
      final start = toolbar(tester).width;
      key.currentState!.change(extra: false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 64));
      final middle = toolbar(tester).width;
      await capture(tester, 'shrinking-with-properties');
      await tester.tap(find.byKey(const ValueKey('more')), warnIfMissed: false);
      expect(key.currentState!.presses, 0);
      key.currentState!.change(extra: true);
      await tester.pump();
      expect(toolbar(tester).width, closeTo(middle, .01));
      await tester.pump(const Duration(milliseconds: 64));
      expect(toolbar(tester).width, inExclusiveRange(middle, start));
      await capture(tester, 'growing-with-properties');
      await tester.pumpAndSettle();
      expect(toolbar(tester).width, closeTo(start, .01));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets('compact sizing and length changes retain full animation', (
    tester,
  ) async {
    var key = await mount(tester);
    final start = toolbar(tester).width;
    key.currentState!.change(compact: false);
    await tester.pump();
    expect(toolbar(tester).width, closeTo(start, .01));
    await tester.pump(const Duration(milliseconds: 64));
    expect(toolbar(tester).width, inExclusiveRange(start, start + 40));
    await tester.pumpAndSettle();
    expect(toolbar(tester).width, closeTo(start + 40, .01));
    await tester.pumpWidget(const SizedBox());
    key = await mount(tester);
    key.currentState!.change(extra: false);
    await tester.pump();
    expect(toolbar(tester).width, closeTo(start, .01));
    await tester.pump(const Duration(milliseconds: 64));
    expect(toolbar(tester).width, inExclusiveRange(start - 44, start));
    await tester.pumpAndSettle();
    expect(toolbar(tester).width, closeTo(start - 44, .01));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'narrow density boundary never drops an entire column mid-animation',
    (tester) async {
      final key = await mount(tester, width: 390);
      final start = toolbar(tester).width;
      expect(start, closeTo(364, .01));
      key.currentState!.change(compact: false);
      await tester.pump();
      expect(toolbar(tester).width, closeTo(start, .01));
      var previous = start;
      for (var i = 0; i < 14; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        final current = toolbar(tester).width;
        expect(current, inInclusiveRange(348.0 - .01, 364.0 + .01));
        expect(
          (current - previous).abs(),
          lessThan(8),
          reason: 'frame $i must not lose one 44+ cell',
        );
        previous = current;
      }
      await tester.pumpAndSettle();
      expect(toolbar(tester).width, closeTo(348, .01));
      key.currentState!.change(compact: true);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 64));
      final middle = toolbar(tester).width;
      key.currentState!.change(compact: false);
      await tester.pump();
      expect(toolbar(tester).width, closeTo(middle, .01));
      await tester.pumpAndSettle();
      expect(toolbar(tester).width, closeTo(348, .01));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
