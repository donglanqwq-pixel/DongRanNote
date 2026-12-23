import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/floating_toolbar.dart';

class _CollapseHarness extends StatefulWidget {
  const _CollapseHarness({
    super.key,
    this.dock = 'top',
    this.auxiliary = false,
    this.properties = false,

    this.dark = false,
  });
  final String dock;
  final bool auxiliary, properties, dark;
  @override
  State<_CollapseHarness> createState() => _CollapseHarnessState();
}

class _CollapseHarnessState extends State<_CollapseHarness> {
  bool collapsed = false;
  int presses = 0;
  final anchor = GlobalKey();
  void collapse(bool value) => setState(() => collapsed = value);
  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: buildNoteTheme(widget.dark ? Brightness.dark : Brightness.light),
    home: MediaQuery(
      data: MediaQueryData(
        size: const Size(900, 850),

        padding: const EdgeInsets.only(top: 24, bottom: 16),
      ),
      child: Scaffold(
        body: Stack(
          children: [
            FloatingToolbar(
              collapsed: collapsed,
              dock: widget.dock,
              position: const Offset(.2, .3),
              onPlacementChanged: (_) {},
              onExpand: () => collapse(false),
              propertyAnchorKey: anchor,
              properties: widget.properties
                  ? const SizedBox(
                      key: ValueKey('collapse-property'),
                      width: 220,
                      height: 80,
                      child: Center(
                        child: Icon(LucideIcons.palette, color: Colors.white),
                      ),
                    )
                  : null,
              secondaryChildren: widget.auxiliary
                  ? [
                      for (var i = 0; i < 8; i++)
                        IconButton(
                          key: ValueKey('aux-$i'),
                          onPressed: () => presses++,
                          icon: const Icon(LucideIcons.settings),
                        ),
                    ]
                  : const [],
              children: [
                for (var i = 0; i < 4; i++)
                  IconButton(
                    key: i == 0 ? anchor : ValueKey('main-$i'),
                    onPressed: () => presses++,
                    icon: const Icon(LucideIcons.penLine),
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
  Future<GlobalKey<_CollapseHarnessState>> mount(
    WidgetTester tester, {
    String dock = 'top',
    bool auxiliary = false,
    bool properties = false,

    bool dark = false,
  }) async {
    tester.view.physicalSize = const Size(900, 850);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      await (FontLoader('packages/lucide_icons_flutter/Lucide')..addFont(
            rootBundle.load('packages/lucide_icons_flutter/assets/lucide.ttf'),
          ))
          .load();
    });
    final key = GlobalKey<_CollapseHarnessState>();
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: _CollapseHarness(
          key: key,
          dock: dock,
          auxiliary: auxiliary,
          properties: properties,

          dark: dark,
        ),
      ),
    );
    await tester.pumpAndSettle();
    return key;
  }

  Rect bar(WidgetTester tester) =>
      tester.getRect(find.byKey(const ValueKey('floating-toolbar')));
  double alpha(WidgetTester tester, String key) {
    final found = find.byKey(ValueKey(key));
    return found.evaluate().isEmpty ? 0 : tester.widget<Opacity>(found).opacity;
  }

  Future<void> shot(WidgetTester tester, String name) async {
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
        quality: 76,
      );
      final file = File(
        'artifacts/reports/verification/toolbar-collapse-20261116/$name.jpg',
      );
      await file.parent.create(recursive: true);
      await file.writeAsBytes(jpg);
      frame.dispose();
    });
  }

  const expandedKey = 'toolbar-collapse-expanded-opacity';
  const bubbleKey = 'toolbar-collapse-bubble-opacity';

  for (final dock in ['top', 'bottom', 'left', 'right']) {
    testWidgets(
      'collapse fades intact icons before morph and expands without popping $dock',
      (tester) async {
        final key = await mount(tester, dock: dock, dark: dock == 'bottom');
        final original = bar(tester);
        key.currentState!.collapse(true);
        await tester.pump();
        expect(bar(tester), original);
        await tester.pump(const Duration(milliseconds: 56));
        expect(
          bar(tester),
          original,
          reason: 'full-sized glyphs fade before clipping starts',
        );
        expect(alpha(tester, expandedKey), inExclusiveRange(0, 1));
        await tester.tap(
          find.byKey(const ValueKey('main-1')),
          warnIfMissed: false,
        );
        expect(key.currentState!.presses, 0);
        if (dock == 'top') await shot(tester, '01-intact-fade');
        await tester.pump(const Duration(milliseconds: 84));
        expect(alpha(tester, expandedKey), 0);
        final middle = bar(tester);
        final originalLength = dock == 'left' || dock == 'right'
            ? original.height
            : original.width;
        final middleLength = dock == 'left' || dock == 'right'
            ? middle.height
            : middle.width;
        expect(middleLength, inExclusiveRange(44, originalLength));
        expect(alpha(tester, bubbleKey), 0);
        if (dock == 'top') await shot(tester, '02-hidden-content-morph');
        await tester.pumpAndSettle();
        expect(bar(tester).size, const Size.square(44));
        expect(find.byKey(const ValueKey('main-1')), findsNothing);
        expect(alpha(tester, bubbleKey), 1);
        if (dock == 'top') await shot(tester, '03-ball');
        final ball = bar(tester);
        await tester.tap(find.byTooltip('展开工具栏'));
        await tester.pump();
        expect(bar(tester), ball);
        await tester.pump(const Duration(milliseconds: 196));
        expect(bar(tester), original);
        expect(alpha(tester, expandedKey), inExclusiveRange(0, 1));
        if (dock == 'top') await shot(tester, '04-expanded-fade-in');
        await tester.pumpAndSettle();
        expect(bar(tester), original);
        expect(alpha(tester, expandedKey), 1);
        expect(find.byTooltip('展开工具栏'), findsNothing);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      },
    );
  }

  for (final properties in [false, true]) {
    testWidgets(
      'auxiliary layers finish retiring before main collapse properties=$properties',
      (tester) async {
        final key = await mount(
          tester,
          auxiliary: !properties,
          properties: properties,
        );
        final width = bar(tester).width;
        key.currentState!.collapse(true);
        await tester.pump();
        final retirement = properties ? 240 : 160;
        await tester.pump(Duration(milliseconds: retirement - 16));
        expect(bar(tester).width, closeTo(width, .01));
        expect(alpha(tester, expandedKey), 1);
        expect(alpha(tester, bubbleKey), 0);
        await tester.pump(const Duration(milliseconds: 32));
        await tester.pump(const Duration(milliseconds: 56));
        expect(bar(tester).width, closeTo(width, .01));
        expect(alpha(tester, expandedKey), inExclusiveRange(0, 1));
        await tester.pumpAndSettle();
        expect(bar(tester).size, const Size.square(44));
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      },
    );
  }

  testWidgets(
    'rapid reversals and staged collapse preserve continuous motion',
    (tester) async {
      var key = await mount(tester);
      final original = bar(tester);
      key.currentState!.collapse(true);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 196));
      final middle = bar(tester);
      key.currentState!.collapse(false);
      await tester.pump();
      expect(bar(tester), middle);
      await tester.pumpAndSettle();
      expect(bar(tester), original);
      key.currentState!.collapse(true);
      await tester.pump();
      key.currentState!.collapse(false);
      await tester.pump();
      await tester.pumpAndSettle();
      expect(
        bar(tester),
        original,
        reason: 'zero-frame reversal must not keep collapsing',
      );
      await tester.pumpWidget(const SizedBox());
      key = await mount(tester, auxiliary: true);
      key.currentState!.collapse(true);
      await tester.pump();
      expect(bar(tester).width, greaterThan(44));
      await tester.pump(const Duration(milliseconds: 80));
      expect(bar(tester).width, greaterThan(44));
      await tester.pumpAndSettle();
      expect(bar(tester).size, const Size.square(44));
      key.currentState!.collapse(false);
      await tester.pump();
      expect(bar(tester).size, const Size.square(44));
      await tester.pumpAndSettle();
      expect(bar(tester).width, greaterThan(44));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
