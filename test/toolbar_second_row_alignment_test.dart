import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/ui/floating_toolbar.dart';

const _out = 'artifacts/reports/verification/external-toolbar-right-20261116/shots';
const _extent = 44.0;

void main() {
  setUpAll(() async {
    await (FontLoader('packages/lucide_icons_flutter/Lucide')..addFont(
          rootBundle.load('packages/lucide_icons_flutter/assets/lucide.ttf'),
        ))
        .load();
  });

  for (final dock in ['top', 'bottom', 'left', 'right']) {
    for (final reversed in [false, true]) {
      for (final dark in [false, true]) {
        testWidgets(
          'secondary fixed pitch and end alignment $dock reversed=$reversed dark=$dark',
          (tester) async {
            final boundary = GlobalKey();
            await _pumpToolbar(
              tester,
              width: 1100,
              height: 844,
              dock: dock,
              reversed: reversed,
              dark: dark,
              boundary: boundary,
            );
            await _expectCompactEnd(tester, dock: dock, reversed: reversed);
            await _capture(
              tester,
              boundary,
              'wide-$dock-${reversed ? 'left' : 'right'}-${dark ? 'dark' : 'light'}.jpg',
            );
          },
        );
      }
    }
  }

  for (final dock in ['top', 'bottom', 'left', 'right']) {
    for (final reversed in [false, true]) {
      testWidgets(
        'narrow secondary all eight reachable $dock reversed=$reversed',
        (tester) async {
          final boundary = GlobalKey();
          await _pumpToolbar(
            tester,
            width: 320,
            height: 844,
            dock: dock,
            reversed: reversed,
            dark: false,
            boundary: boundary,
          );
          await _expectCompactEnd(tester, dock: dock, reversed: reversed);
          await _capture(
            tester,
            boundary,
            'narrow-$dock-${reversed ? 'left' : 'right'}.jpg',
          );
        },
      );
    }
  }

  testWidgets('short vertical secondary scrolls all eight into view', (
    tester,
  ) async {
    final boundary = GlobalKey();
    await _pumpToolbar(
      tester,
      width: 390,
      height: 360,
      dock: 'left',
      reversed: false,
      dark: false,
      boundary: boundary,
      tightPadding: true,
    );
    await _expectCompactEnd(tester, dock: 'left', reversed: false);
    await _capture(tester, boundary, 'short-left.jpg');
  });
}

Future<void> _pumpToolbar(
  WidgetTester tester, {
  required double width,
  required double height,
  required String dock,
  required bool reversed,
  required bool dark,
  required GlobalKey boundary,
  bool tightPadding = false,
}) async {
  tester.view.physicalSize = Size(width, height);
  tester.view.devicePixelRatio = 1;
  tester.view.padding = FakeViewPadding(
    top: tightPadding ? 24 : 44,
    bottom: tightPadding ? 16 : 34,
  );
  tester.view.viewPadding = tester.view.padding;
  tester.platformDispatcher.textScaleFactorTestValue = 1.6;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(brightness: dark ? Brightness.dark : Brightness.light),
      home: RepaintBoundary(
        key: boundary,
        child: Scaffold(
          backgroundColor: dark
              ? const Color(0xff16171b)
              : const Color(0xfff9f8f5),
          body: Stack(
            children: [
              FloatingToolbar(
                dock: dock,
                reversed: reversed,
                onPlacementChanged: (_) {},
                secondaryChildren: [
                  for (var i = 0; i < 8; i++)
                    IconButton(
                      key: ValueKey('secondary-$i'),
                      tooltip: 'secondary-$i',
                      onPressed: () {},
                      icon: const Icon(LucideIcons.square),
                    ),
                ],
                children: [
                  for (var i = 0; i < 10; i++)
                    IconButton(
                      key: ValueKey('primary-$i'),
                      tooltip: 'primary-$i',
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
}

Future<void> _expectCompactEnd(
  WidgetTester tester, {
  required String dock,
  required bool reversed,
}) async {
  final vertical = dock == 'left' || dock == 'right';
  final row = tester.getRect(
    find.byKey(const ValueKey('toolbar-secondary-actions')),
  );
  final rowStart = vertical ? row.top : row.left;
  final rowEnd = vertical ? row.bottom : row.right;
  final rowExtent = vertical ? row.height : row.width;
  final visualOrder = reversed
      ? [for (var i = 7; i >= 0; i--) 'secondary-$i']
      : [for (var i = 0; i < 8; i++) 'secondary-$i'];
  final centers = [
    for (final key in visualOrder)
      tester.getCenter(find.byKey(ValueKey(key))),
  ];
  double axis(Offset point) => vertical ? point.dy : point.dx;
  for (final key in visualOrder) {
    final size = tester.getSize(find.byKey(ValueKey(key)));
    expect(size.width, greaterThanOrEqualTo(_extent - .01), reason: key);
    expect(size.height, greaterThanOrEqualTo(_extent - .01), reason: key);
  }
  for (var i = 1; i < centers.length; i++) {
    expect(
      axis(centers[i]) - axis(centers[i - 1]),
      closeTo(_extent, .01),
      reason: 'fixed pitch between ${visualOrder[i - 1]} and ${visualOrder[i]}',
    );
  }
  const contentExtent = 8 * _extent;
  if (rowExtent >= contentExtent - .01) {
    expect(
      axis(centers.last),
      closeTo(rowEnd - _extent / 2, .01),
      reason: 'last cell is flush with the end of the bounded viewport',
    );
    expect(
      axis(centers.first) - rowStart,
      closeTo(rowExtent - contentExtent + _extent / 2, .01),
      reason: 'all spare room stays on the leading side',
    );
  } else {
    expect(
      axis(centers.first),
      closeTo(rowStart + _extent / 2, .01),
      reason: 'overflowing row starts at the leading edge',
    );
    final rowFinder = find.byKey(
      const ValueKey('toolbar-secondary-actions'),
    );
    await tester.drag(
      rowFinder,
      vertical ? const Offset(0, -4000) : const Offset(-4000, 0),
    );
    await tester.pumpAndSettle();
    final ended = [
      for (final key in visualOrder)
        tester.getCenter(find.byKey(ValueKey(key))),
    ];
    expect(
      axis(ended.last),
      closeTo(rowEnd - _extent / 2, .01),
      reason: 'the last cell can be scrolled flush with the end',
    );
    expect(
      find.byKey(ValueKey(visualOrder.last)).hitTestable(),
      findsOneWidget,
    );
    await tester.drag(
      rowFinder,
      vertical ? const Offset(0, 4000) : const Offset(4000, 0),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(ValueKey(visualOrder.first)).hitTestable(),
      findsOneWidget,
    );
  }
}

Future<void> _capture(
  WidgetTester tester,
  GlobalKey boundary,
  String name,
) async {
  await tester.runAsync(() async {
    final image =
        await (boundary.currentContext!.findRenderObject()!
                as RenderRepaintBoundary)
            .toImage();
    try {
      final rgba = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      final pixels = img.Image.fromBytes(
        width: image.width,
        height: image.height,
        bytes: rgba.buffer,
        bytesOffset: rgba.offsetInBytes,
        numChannels: 4,
        order: img.ChannelOrder.rgba,
      );
      final file = File('$_out/$name');
      await file.parent.create(recursive: true);
      await file.writeAsBytes(img.encodeJpg(pixels, quality: 85));
    } finally {
      image.dispose();
    }
  });
}
