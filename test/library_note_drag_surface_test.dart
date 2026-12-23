import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/ui/library_note_drag.dart';

void main() {
  for (final color in [
    const Color(0xfffffdf8),
    const Color(0xff101114),
    const Color(0xffead8bb),
  ]) {
    testWidgets(
      'drag PNG keeps paper $color with transparent rounded corners',
      (tester) async {
        final coordinator = LibraryNoteDragCoordinator(
          enabled: () => true,
          onStart: (_) {},
          onEnd: () {},
          onHover: (_) {},
        );
        final key = GlobalKey();
        final capture = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: capture,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              home: Scaffold(
                backgroundColor: const Color(0xffa9b0bb),
                body: Center(
                  child: SizedBox(
                    width: 140,
                    height: 210,
                    child: LibraryNoteDragSource(
                      key: key,
                      id: 'paper',
                      enabled: true,
                      coordinator: coordinator,
                      aspectRatio: 2 / 3,
                      revision: 1,
                      builder: (previewKey, ready) =>
                          LibraryDragPreviewBoundary(
                            key: previewKey,
                            onPaintReady: ready,
                            child: ColoredBox(color: color),
                          ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        for (var i = 0; i < 5; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 15)),
          );
          await tester.pump();
        }
        final pointer = await tester.startGesture(
          tester.getCenter(find.byKey(key)),
          kind: PointerDeviceKind.mouse,
        );
        await pointer.moveBy(const Offset(50, 0));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        final preview = find.byKey(const ValueKey('library-drag-preview'));
        expect(preview, findsOneWidget);
        final image = tester
            .widget<RawImage>(
              find.descendant(of: preview, matching: find.byType(RawImage)),
            )
            .image!;
        await tester.runAsync(() async {
          final rgba = await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          );
          final bytes = rgba!.buffer.asUint8List(
            rgba.offsetInBytes,
            rgba.lengthInBytes,
          );
          expect(
            bytes[3],
            0,
            reason: 'No opaque platform backing at rounded corners',
          );
          final middle =
              ((image.height ~/ 2) * image.width + image.width ~/ 2) * 4;
          expect(bytes.sublist(middle, middle + 4), [
            (color.toARGB32() >> 16) & 255,
            (color.toARGB32() >> 8) & 255,
            color.toARGB32() & 255,
            255,
          ]);
          final output = Platform.environment['NOTE_DRAG_CAPTURE'];
          if (output != null) {
            final shot =
                await (capture.currentContext!.findRenderObject()!
                        as RenderRepaintBoundary)
                    .toImage();
            try {
              final pixels = await shot.toByteData(
                format: ui.ImageByteFormat.rawRgba,
              );
              final raster = img.Image.fromBytes(
                width: shot.width,
                height: shot.height,
                bytes: pixels!.buffer,
                numChannels: 4,
                order: img.ChannelOrder.rgba,
              );
              await File(
                '$output/paper-${color.toARGB32().toRadixString(16)}.jpg',
              ).writeAsBytes(img.encodeJpg(raster, quality: 90));
            } finally {
              shot.dispose();
            }
          }
        });
        await pointer.cancel();
        await tester.pumpAndSettle();
        await tester.pumpWidget(const SizedBox());
      },
    );
  }
}
