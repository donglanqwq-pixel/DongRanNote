import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/ui/floating_toolbar.dart';

void main() {
  for (final dpr in [1.0, 1.5, 2.0]) {
    for (final dock in ['top', 'bottom', 'left', 'right']) {
      testWidgets('connected glass has no fractional seam $dock DPR=$dpr', (
        tester,
      ) async {
        tester.view.physicalSize = Size(900 * dpr, 700 * dpr);
        tester.view.devicePixelRatio = dpr;
        addTearDown(tester.view.reset);
        final boundary = GlobalKey(), anchor = GlobalKey();
        late StateSetter update;
        var visible = true;
        var position = const Offset(.373, .277);
        await tester.pumpWidget(
          MaterialApp(
            home: RepaintBoundary(
              key: boundary,
              child: StatefulBuilder(
                builder: (context, set) {
                  update = set;
                  return ColoredBox(
                    color: Colors.white,
                    child: FloatingToolbar(
                      key: ValueKey(position),
                      dock: dock,
                      position: position,
                      propertyAnchorKey: anchor,
                      onPlacementChanged: (_) {},
                      properties: visible
                          ? const SizedBox(width: 240, height: 150)
                          : null,
                      children: [
                        for (var i = 0; i < 5; i++)
                          SizedBox(
                            key: i == 2 ? anchor : null,
                            width: 44,
                            height: 44,
                          ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final side = dock == 'left' || dock == 'right';
        Rect toolbarBounds() => tester.getRect(
          find.byKey(const ValueKey('floating-toolbar')),
        );
        double edgeOf(Rect toolbar) => switch (dock) {
          'bottom' => toolbar.top,
          'left' => toolbar.right,
          'right' => toolbar.left,
          _ => toolbar.bottom,
        };
        final initialToolbar = toolbarBounds();
        final initialEdge = edgeOf(initialToolbar);
        final travel = side
            ? 900 - 16 - initialToolbar.width
            : 700 - 16 - initialToolbar.height;
        final halfPixelDelta =
            ((initialEdge * dpr).floor() + .5) / dpr - initialEdge;
        update(() {
          position += side
              ? Offset(halfPixelDelta / travel, 0)
              : Offset(0, halfPixelDelta / travel);
        });
        await tester.pumpAndSettle();
        final toolbar = toolbarBounds();
        final edge = edgeOf(toolbar);
        expect(
          ((edge * dpr) - (edge * dpr).round()).abs(),
          greaterThan(.01),
          reason: 'the regression must exercise fractional physical bounds',
        );
        Future<List<List<num>>> capture(String phase, String variant) async {
          final center = tester.getCenter(find.byKey(anchor));
          final seam = (edgeOf(toolbarBounds()) * dpr).round();
          final cross = ((side ? center.dy : center.dx) * dpr).round();
          return (await tester.runAsync(() async {
            final image = await (boundary.currentContext!.findRenderObject()!
                    as RenderRepaintBoundary)
                .toImage(pixelRatio: dpr);
            try {
              final bytes = (await image.toByteData(
                format: ui.ImageByteFormat.png,
              ))!.buffer.asUint8List();
              final pixels = img.decodePng(bytes)!;
              final file = File(
                'artifacts/reports/verification/page-workspace-20261117/glass-seam-$dock-$dpr-$phase-$variant.jpg',
              );
              await file.parent.create(recursive: true);
              await file.writeAsBytes(img.encodeJpg(pixels, quality: 88));
              return [
                for (var n = seam - 2; n <= seam + 2; n++)
                  for (var offset = -8; offset <= 8; offset++)
                    [
                      for (var channel = 0; channel < 3; channel++)
                        (side
                            ? pixels.getPixel(n, cross + offset)
                            : pixels.getPixel(cross + offset, n))[channel],
                    ],
              ];
            } finally {
              image.dispose();
            }
          }))!;
        }

        Future<List<List<List<num>>>> phases(String variant) async {
          final open = await capture('open', variant);
          update(() => visible = false);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 112));
          final closing = await capture('closing', variant);
          update(() => visible = true);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 48));
          final reopening = await capture('reopening', variant);
          await tester.pumpAndSettle();
          return [open, closing, reopening];
        }

        final candidate = await phases('candidate');
        // A pixel-aligned placement is the no-seam reference for the same
        // filters. Raster backends can include neighboring glass in a blur,
        // so uniform colors across the join are not a valid baseline.
        final delta = (edge * dpr).round() / dpr - edge;
        update(() {
          position += side ? Offset(delta / travel, 0) : Offset(0, delta / travel);
          visible = true;
        });
        await tester.pumpAndSettle();
        expect(
          edgeOf(toolbarBounds()) * dpr,
          closeTo((edge * dpr).round(), .0001),
        );
        final reference = await phases('reference');
        for (var phase = 0; phase < candidate.length; phase++) {
          for (var pixel = 0; pixel < candidate[phase].length; pixel++) {
            for (var channel = 0; channel < 3; channel++) {
              expect(
                candidate[phase][pixel][channel],
                closeTo(reference[phase][pixel][channel], 2),
                reason: 'fractional join matches aligned coverage '
                    'phase=$phase pixel=$pixel channel=$channel',
              );
            }
          }
        }
        expect(tester.takeException(), isNull);
      });
    }
  }
}
