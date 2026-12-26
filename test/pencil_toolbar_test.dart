import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:lightweight_notes/ui/common.dart';
import 'package:lightweight_notes/ui/floating_toolbar.dart';
import 'package:lightweight_notes/ui/input_tool_button.dart';
import 'package:lightweight_notes/ui/brush_popover.dart';
import 'package:lightweight_notes/core/models.dart';

import 'support/font_fixtures.dart';

void main() {
  final captureKey = GlobalKey();
  Future<void> mount(
    WidgetTester tester, {
    String dock = 'top',
    bool expanded = true,
    bool collapsed = false,
    bool dark = false,
    Size size = const Size(1100, 850),
    Widget? properties,
    GlobalKey? anchor,
    Offset? position,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          fontFamily: 'PencilVerification',
          brightness: dark ? Brightness.dark : Brightness.light,
        ),
        home: RepaintBoundary(
          key: captureKey,
          child: Scaffold(
            backgroundColor: dark
                ? const Color(0xff17181c)
                : const Color(0xfffbfaf6),
            body: FloatingToolbar(
              dock: dock,
              position: position,
              properties: properties,
              propertyAnchorKey: anchor,
              collapsed: collapsed,
              onExpand: () {},
              onPlacementChanged: (_) {},
              secondaryChildren: expanded
                  ? [
                      for (final icon in [
                        LucideIcons.square,
                        LucideIcons.clipboard,
                        LucideIcons.type,
                        LucideIcons.imagePlus,
                        LucideIcons.folder,
                        LucideIcons.panelsTopLeft,
                        LucideIcons.eyeOff,
                        LucideIcons.settings,
                      ])
                        ToolButton(
                          icon: icon,
                          label: icon.codePoint.toString(),
                          onPressed: () {},
                        ),
                    ]
                  : const [],
              children: [
                ToolButton(
                  icon: LucideIcons.arrowLeft,
                  label: '返回',
                  onPressed: () {},
                ),
                const ToolButton(icon: LucideIcons.undo2, label: '撤销'),
                ToolButton(
                  icon: LucideIcons.redo2,
                  label: '重做',
                  onPressed: () {},
                ),
                InputToolButton(
                  key: anchor,
                  icon: LucideIcons.penLine,
                  label: '笔',
                  fingerSelected: false,
                  pencilSelected: true,
                  propertiesActive: properties != null,
                  onSelected: (_) {},
                  onLongPress: () {},
                ),
                for (final icon in [
                  LucideIcons.eraser,
                  LucideIcons.lassoSelect,
                  LucideIcons.move,
                  LucideIcons.palette,
                  LucideIcons.ellipsis,
                ])
                  ToolButton(
                    icon: icon,
                    label: icon.codePoint.toString(),
                    onPressed: () {},
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> capture(WidgetTester tester, String name) async {
    final boundary =
        captureKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1.5);
      final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!
          .buffer
          .asUint8List();
      image.dispose();
      final directory = Directory(
        'artifacts/reports/verification/pencil/components',
      );
      await directory.create(recursive: true);
      await File('${directory.path}/$name.png').writeAsBytes(bytes);
    });
  }

  testWidgets(
    'pen panel recovers after constrained viewport and position grow',
    (tester) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final anchor = GlobalKey();
      final properties = BrushProperties(
        key: const ValueKey('inline-pen-properties'),
        inline: true,
        initial: const BrushPreset(color: 0xff3b82f6),
        recentColors: const [],
        onChanged: (_) {},
      );
      await mount(
        tester,
        expanded: false,
        size: const Size(390, 400),
        anchor: anchor,
        properties: properties,
      );
      final panel = find.byKey(const ValueKey('toolbar-property-bar'));
      final shortHeight = tester.getSize(panel).height;
      expect(shortHeight, lessThan(416));
      tester.view.physicalSize = const Size(390, 844);
      await tester.pumpAndSettle();
      expect(tester.getSize(panel).height, greaterThan(shortHeight));
      expect(tester.getSize(panel).height, 520);
      await capture(tester, 'pen-panel-resized-tall');
      await mount(
        tester,
        expanded: false,
        size: const Size(390, 844),
        position: const Offset(.5, .5),
        anchor: anchor,
        properties: properties,
      );
      final constrainedPositionHeight = tester.getSize(panel).height;
      expect(constrainedPositionHeight, lessThan(416));
      await mount(
        tester,
        expanded: false,
        size: const Size(390, 844),
        position: const Offset(.5, 0),
        anchor: anchor,
        properties: properties,
      );
      expect(
        tester.getSize(panel).height,
        greaterThan(constrainedPositionHeight),
      );
      expect(tester.getSize(panel).height, 520);
      expect(tester.takeException(), isNull);
    },
  );

  setUpAll(() async {
    final text = FontLoader('PencilVerification')
      ..addFont(loadFontFixture('assets/fonts/NotoSansSC-Regular.ttf'));
    await text.load();
    final loader = FontLoader('packages/lucide_icons_flutter/Lucide');
    loader.addFont(
      rootBundle.load('packages/lucide_icons_flutter/assets/lucide.ttf'),
    );
    await loader.load();
  });

  testWidgets(
    'secondary insertion retains primary render parent with live tool keys',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final anchor = GlobalKey();
        final primary = find.byKey(const ValueKey('toolbar-actions'));
        await mount(tester, expanded: false, anchor: anchor);
        final original = tester.renderObject(primary);
        final tool = anchor.currentContext!.findRenderObject();
        await mount(tester, expanded: true, anchor: anchor);
        expect(tester.renderObject(primary), same(original));
        expect(anchor.currentContext!.findRenderObject(), same(tool));
        expect(
          find.byKey(const ValueKey('toolbar-secondary-actions')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
        await mount(tester, expanded: false, anchor: anchor);
        expect(tester.renderObject(primary), same(original));
        expect(anchor.currentContext!.findRenderObject(), same(tool));
        expect(tester.takeException(), isNull);
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets(
    'glass toolbar renders four docks, dark, phone and circular collapsed states',
    (tester) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      for (final dock in ['top', 'bottom', 'left', 'right']) {
        await mount(tester, dock: dock);
        final primary = tester.getRect(
          find.byKey(const ValueKey('toolbar-actions')),
        );
        final secondary = tester.getRect(
          find.byKey(const ValueKey('toolbar-secondary-actions')),
        );
        if (dock == 'bottom') expect(secondary.bottom, lessThan(primary.top));
        if (dock == 'left') expect(primary.right, lessThan(secondary.left));
        if (dock == 'right') expect(secondary.right, lessThan(primary.left));
        await capture(tester, 'toolbar-$dock');
        expect(tester.takeException(), isNull);
      }
      await mount(tester, dark: true);
      await capture(tester, 'toolbar-dark');
      await mount(tester, dock: 'bottom', size: const Size(390, 844));
      await tester.drag(
        find.byKey(const ValueKey('toolbar-actions')),
        const Offset(-600, 0),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('toolbar-drag-handle')).hitTestable(),
        findsOneWidget,
      );
      await capture(tester, 'toolbar-phone');
      await mount(tester, collapsed: true);
      expect(
        tester.getSize(find.byKey(const ValueKey('floating-toolbar'))),
        const Size(44, 44),
      );
      await capture(tester, 'toolbar-collapsed');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'pen properties use an interior safe panel and contrasting active foreground and fill',
    (tester) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final anchor = GlobalKey();
      for (final dock in ['top', 'bottom', 'left', 'right']) {
        await mount(
          tester,
          dock: dock,
          expanded: false,
          anchor: anchor,
          properties: BrushProperties(
            key: ValueKey('inline-pen-properties'),
            inline: true,
            initial: const BrushPreset(color: 0xff3b82f6),
            recentColors: const [],
            onChanged: (_) {},
          ),
        );
        await tester.pumpAndSettle();
        final panel = tester.getRect(
          find.byKey(const ValueKey('toolbar-property-bar')),
        );
        expect(panel.left, greaterThanOrEqualTo(0));
        expect(panel.top, greaterThanOrEqualTo(0));
        expect(panel.right, lessThanOrEqualTo(1100));
        expect(panel.bottom, lessThanOrEqualTo(850));
        expect(panel.height, 520);
        final pen = tester.widget<IconButton>(
          find.descendant(
            of: find.byType(InputToolButton),
            matching: find.byType(IconButton),
          ),
        );
        final foreground = pen.style!.foregroundColor!.resolve({})!;
        final fill = pen.style!.backgroundColor!.resolve({})!;
        expect(fill.a, 1);
        final luminances = [foreground.computeLuminance(), fill.computeLuminance()]..sort();
        expect((luminances.last + .05) / (luminances.first + .05), greaterThanOrEqualTo(4.5));
        await capture(tester, 'pen-connection-$dock');
        final toolbar = tester.getRect(
          find.byKey(const ValueKey('floating-toolbar')),
        );
        final center = tester.getCenter(find.byType(InputToolButton));
        final neck = switch (dock) {
          'bottom' => Offset(center.dx, (panel.bottom + toolbar.top) / 2),
          'left' => Offset((toolbar.right + panel.left) / 2, center.dy),
          'right' => Offset((panel.right + toolbar.left) / 2, center.dy),
          _ => Offset(center.dx, (toolbar.bottom + panel.top) / 2),
        };
        final outside = switch (dock) {
          'bottom' => Offset(center.dx, panel.top - 40),
          'right' => Offset(panel.left - 40, center.dy),
          _ => const Offset(10, 10),
        };
        await tester.runAsync(() async {
          final image =
              await (captureKey.currentContext!.findRenderObject()!
                      as RenderRepaintBoundary)
                  .toImage();
          try {
            final rgba = (await image.toByteData())!.buffer.asUint8List();
            int red(Offset p) =>
                rgba[(p.dy.round() * image.width + p.dx.round()) * 4];
            expect(
              red(neck),
              lessThan(242),
              reason: '$dock neck must contain glass',
            );
            expect(
              red(outside),
              greaterThan(240),
              reason: '$dock must not paint an opposite tail',
            );
          } finally {
            image.dispose();
          }
        });
        expect(tester.takeException(), isNull);
      }
    },
  );
}
