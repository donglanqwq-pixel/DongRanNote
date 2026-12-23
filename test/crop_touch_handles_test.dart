import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import 'support/font_fixtures.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/ui/crop_dialog.dart';
import 'package:lightweight_notes/ui/toolbar_popover.dart';

void main() {
  testWidgets('decoded crop preview grows with the normal size animation', (
    tester,
  ) async {
    final bytes = img.encodePng(img.Image(width: 360, height: 240));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: InheritedToolbarPopover(
              child: CropDialog(
                bytes: bytes,
                initial: const Rect.fromLTWH(0, 0, 1, 1),
              ),
            ),
          ),
        ),
      ),
    );
    final sizeSlot = find.byKey(const ValueKey('crop-preview-slot'));
    final before = tester.getSize(sizeSlot).height;
    final preview = find.byType(RawImage);
    for (var i = 0; i < 60 && preview.evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump();
    }
    expect(preview, findsOneWidget);
    for (final chip in tester.widgetList<ChoiceChip>(find.byType(ChoiceChip))) {
      expect(chip.showCheckmark, isFalse);
      expect(
        (chip.avatar as Icon?)?.icon,
        chip.selected ? LucideIcons.check : null,
      );
    }
    final animation = tester.widget<AnimatedSize>(
      find.descendant(of: sizeSlot, matching: find.byType(AnimatedSize)),
    );
    expect(animation.duration, const Duration(milliseconds: 220));
    final entering = tester.getSize(sizeSlot).height;
    await tester.pump(const Duration(milliseconds: 110));
    final middle = tester.getSize(sizeSlot).height;
    expect(middle, greaterThan(entering));
    await tester.pumpAndSettle();
    final decoded = tester.getSize(sizeSlot).height;
    expect(decoded, greaterThan(before));
    expect(decoded, greaterThan(middle));
    expect(decoded, closeTo(tester.getSize(preview).height + 44, .01));
    expect(tester.takeException(), isNull);
  });

  for (final width in [390.0, 280.0]) {
    for (final dark in [false, true]) {
      testWidgets('fixed corner touch wins scroll $width dark=$dark', (
        tester,
      ) async {
        tester.view.physicalSize = const Size(390, 1000);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.runAsync(() async {
          await (FontLoader('NotoSansSC')..addFont(
                loadFontFixture('assets/fonts/NotoSansSC-Regular.ttf'),
              ))
              .load();
        });
        final pixels = img.Image(width: 480, height: 320);
        for (var y = 0; y < pixels.height; y++) {
          for (var x = 0; x < pixels.width; x++) {
            final grid = x % 40 < 2 || y % 40 < 2;
            pixels.setPixelRgb(
              x,
              y,
              grid ? 255 : (x < 240 ? 48 : 232),
              grid ? 248 : (x < 240 ? 88 : 161),
              grid ? 239 : (x < 240 ? 120 : 90),
            );
          }
        }
        final bytes = Uint8List.fromList(img.encodeJpg(pixels, quality: 86));
        final source = File(
          'artifacts/reports/verification/crop-touch-20261117/source.jpg',
        );
        source.parent.createSync(recursive: true);
        source.writeAsBytesSync(bytes);
        final original = List<int>.of(bytes);
        final capture = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: capture,
            child: MaterialApp(
              theme: ThemeData(
                brightness: dark ? Brightness.dark : Brightness.light,
                fontFamily: 'NotoSansSC',
              ),
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(padding: const EdgeInsets.only(top: 44, bottom: 34)),
                child: child!,
              ),
              home: Scaffold(
                body: SafeArea(
                  child: Center(
                    child: SizedBox(
                      width: width,
                      height: 420,
                      child: MediaQuery(
                        data: const MediaQueryData(
                          size: Size(390, 1000),
                          padding: EdgeInsets.only(top: 44, bottom: 34),
                          textScaler: TextScaler.linear(1.6),
                        ),
                        child: InheritedToolbarPopover(
                          child: CropDialog(
                            bytes: bytes,
                            initial: const Rect.fromLTWH(0, 0, 1, 1),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 120)),
        );
        await tester.pumpAndSettle();
        final dynamic state = tester.state(find.byType(CropDialog));
        final scroll = tester
            .state<ScrollableState>(find.byType(Scrollable).first)
            .position;
        expect(scroll.maxScrollExtent, greaterThan(0));
        final imageFinder = find.byType(RawImage);
        final body = find.byType(Scrollable).first;
        final previewInsets = tester.getRect(imageFinder).inflate(22);
        final bodyBounds = tester.getRect(body);
        // On short panels the body scrolls independently of the fixed
        // actions. Bring the preview, including its outer hot zone, into it.
        scroll.jumpTo(
          (scroll.pixels + previewInsets.top - bodyBounds.top).clamp(
            scroll.minScrollExtent,
            scroll.maxScrollExtent,
          ),
        );
        await tester.pump();
        final image = tester.getRect(imageFinder);
        expect(tester.getRect(body).contains(image.topLeft), isTrue);
        expect(tester.getRect(body).contains(image.bottomRight), isTrue);
        Future<void> shot(String stage) => tester.runAsync(() async {
          final frame =
              await (capture.currentContext!.findRenderObject()
                      as RenderRepaintBoundary)
                  .toImage();
          final png = (await frame.toByteData(format: ui.ImageByteFormat.png))!
              .buffer
              .asUint8List();
          final file = File(
            'artifacts/reports/verification/crop-touch-20261117/$width-$dark-$stage.jpg',
          );
          await file.parent.create(recursive: true);
          await file.writeAsBytes(
            img.encodeJpg(img.decodePng(png)!, quality: 84),
          );
          frame.dispose();
        });
        expect(image.top - 22, greaterThanOrEqualTo(44));
        expect(image.bottom + 22, lessThanOrEqualTo(966));
        await shot('before');
        // All four image-edge handles retain their entire 44 logical pixel square.
        for (var i = 0; i < 4; i++) {
          for (final edge in [18.0, 21.0]) {
            for (final diagonal in [false, true]) {
              state.setState(
                () => state.crop = const Rect.fromLTWH(0, 0, 1, 1),
              );
              await tester.pump();
              final corners = [
                image.topLeft,
                image.topRight,
                image.bottomRight,
                image.bottomLeft,
              ];
              final left = i == 0 || i == 3;
              final top = i < 2;
              final point = corners[i] + Offset(left ? -edge : edge, 0);
              final offset = scroll.pixels;
              final gesture = await tester.startGesture(
                point,
                kind: PointerDeviceKind.touch,
              );
              await tester.pump();
              expect(state.handle, i);
              await gesture.moveBy(
                Offset(diagonal ? (left ? 24 : -24) : 0, top ? 28 : -28),
              );
              await tester.pump();
              final Rect crop = state.crop;
              expect(crop.height, lessThan(1));
              expect(scroll.pixels, offset);
              expect(left ? crop.right : crop.left, left ? 1 : 0);
              if (diagonal) expect(crop.width, lessThan(1));
              await gesture.up();
              await tester.pump();
              expect(state.start, isNull);
            }
          }
        }
        // Cancel restores the starting rectangle and releases the active handle.
        state.setState(() => state.crop = const Rect.fromLTWH(0, 0, 1, 1));
        await tester.pump();
        final cancelled = await tester.startGesture(
          image.topLeft + const Offset(-21, 0),
        );
        await cancelled.moveBy(const Offset(30, 28));
        await tester.pump();
        await cancelled.cancel();
        await tester.pump();
        expect(state.crop, const Rect.fromLTWH(0, 0, 1, 1));
        expect(state.start, isNull);
        expect(state.handle, -1);
        // Overlapping squares choose the closest corner, rather than list order.
        state.setState(
          () => state.crop = const Rect.fromLTWH(.3, .3, .03, .03),
        );
        await tester.pump();
        final near = Offset(
          image.left + image.width * .3,
          image.top + image.height * .3,
        );
        final overlap = await tester.startGesture(near);
        await tester.pump();
        expect(state.handle, 0);
        await overlap.cancel();
        await tester.pump();
        // Fixed ratio continues to use source-image coordinates.
        state.setState(() => state.crop = const Rect.fromLTWH(0, 0, 1, 1));
        state.setAspect(1.0);
        await tester.pump();
        final Rect ratioCrop = state.crop;
        final ratioPoint = Offset(
          image.left + ratioCrop.left * image.width,
          image.top + ratioCrop.top * image.height,
        );
        final ratioDrag = await tester.startGesture(
          ratioPoint + const Offset(-18, 0),
        );
        await ratioDrag.moveBy(const Offset(26, 30));
        await ratioDrag.up();
        await tester.pump();
        final Rect result = state.crop;
        expect(
          result.width * state.imageAspect / result.height,
          closeTo(1, 1e-8),
        );
        await shot('after');
        // Horizontal dragging inside the selection retains the move behavior.
        state.setState(() => state.crop = const Rect.fromLTWH(.2, .2, .6, .6));
        await tester.pump();
        final moving = await tester.startGesture(image.center);
        await moving.moveBy(const Offset(24, 0));
        await tester.pump();
        await moving.moveBy(const Offset(24, 0));
        await tester.pump();
        await moving.moveBy(const Offset(12, 0));
        await moving.up();
        await tester.pumpAndSettle();
        expect((state.crop as Rect).left, greaterThan(.2));
        expect((state.crop as Rect).width, closeTo(.6, 1e-8));
        expect((state.crop as Rect).height, closeTo(.6, 1e-8));
        // Vertical selection movement wins against the real parent scroll.
        state.setState(() => state.crop = const Rect.fromLTWH(.2, .2, .6, .6));
        await tester.pump();
        final verticalOffset = scroll.pixels;
        final vertical = await tester.startGesture(
          image.center,
          kind: PointerDeviceKind.touch,
        );
        await tester.pump();
        expect(state.start, const Rect.fromLTWH(.2, .2, .6, .6));
        expect(state.handle, -1);
        await vertical.moveBy(const Offset(0, -12));
        await tester.pump();
        final Rect moved = state.crop;
        expect(moved.top, closeTo(.2 - 12 / image.height, 1e-8));
        expect(moved.left, closeTo(.2, 1e-8));
        expect(moved.width, closeTo(.6, 1e-8));
        expect(moved.height, closeTo(.6, 1e-8));
        expect(scroll.pixels, verticalOffset);
        await vertical.up();
        await tester.pump();
        expect(state.start, isNull);
        // Cancelling an interior move restores its starting rectangle as well.
        state.setState(() => state.crop = const Rect.fromLTWH(.2, .2, .6, .6));
        await tester.pump();
        final interiorCancel = await tester.startGesture(image.center);
        await interiorCancel.moveBy(const Offset(0, 24));
        await tester.pump();
        await interiorCancel.cancel();
        await tester.pump();
        expect(state.crop, const Rect.fromLTWH(.2, .2, .6, .6));
        expect(state.start, isNull);
        expect(scroll.pixels, verticalOffset);
        // Image content outside the selection still scrolls the parent.
        final outside = image.topCenter + const Offset(0, 2);
        final outsideOffset = scroll.pixels;
        final Rect beforeOutside = state.crop;
        await tester.dragFrom(outside, const Offset(0, -70));
        await tester.pumpAndSettle();
        expect(scroll.pixels, greaterThan(outsideOffset));
        expect(state.crop, beforeOutside);
        scroll.jumpTo(0);
        await tester.pump();
        // The title also leaves the real parent scroll usable.
        final before = scroll.pixels;
        await tester.dragFrom(
          tester.getCenter(find.text('裁剪图片')),
          const Offset(0, -70),
        );
        await tester.pumpAndSettle();
        expect(scroll.pixels, greaterThan(before));
        expect(bytes, orderedEquals(original));
        expect(tester.takeException(), isNull);
      });
    }
  }
}
