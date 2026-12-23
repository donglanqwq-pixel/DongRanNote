import 'support/font_fixtures.dart';

import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/brand_watermark_icon.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/main.dart';

void main() {
  test('vector brand watermark preserves transparent background', () async {
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    paintWatermarkIcon(canvas, 128, 128, 1);
    final picture = recorder.endRecording();
    final image = await picture.toImage(128, 128);
    try {
      final pixels = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      int alpha(int x, int y) => pixels!.getUint8((y * 128 + x) * 4 + 3);
      expect(alpha(0, 0), 0);
      expect(alpha(127, 0), 0);
      expect(alpha(0, 127), 0);
      expect(alpha(127, 127), 0);
      expect(alpha(64, 64), 255);
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      final file = File(
        'artifacts/reports/verification/transparent-icon-20261124/vector-watermark.png',
      );
      await file.parent.create(recursive: true);
      await file.writeAsBytes(png!.buffer.asUint8List());
    } finally {
      image.dispose();
      picture.dispose();
    }
  });

  for (final theme in ['light', 'dark']) {
    testWidgets('approved brand artwork renders in $theme library header', (
      tester,
    ) async {
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
      tester.view.physicalSize = const Size(1100, 850);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.runAsync(() async {
        await (FontLoader('NotoSansSC')
              ..addFont(loadFontFixture('assets/fonts/NotoSansSC-Regular.ttf')))
            .load();
        await (FontLoader('packages/lucide_icons_flutter/Lucide')..addFont(
              rootBundle.load(
                'packages/lucide_icons_flutter/assets/lucide.ttf',
              ),
            ))
            .load();
      });
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      await repo.saveSettings({'theme': theme});
      final boundary = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: NotesApp(repository: repo),
        ),
      );
      await tester.pumpAndSettle();
      final brand = find.byKey(const ValueKey('app-brand-icon'));
      expect(brand, findsOneWidget);
      final widget = tester.widget<Image>(brand);
      expect(
        (widget.image as AssetImage).assetName,
        'assets/branding/app-icon.png',
      );
      // pumpAndSettle does not wait for async asset decoding. Exercise a cold
      // asset load and wait for that exact provider before capturing evidence.
      await tester.runAsync(
        () => precacheImage(widget.image, tester.element(brand)),
      );
      await tester.pumpAndSettle();
      final painted = tester.widget<RawImage>(
        find.descendant(of: brand, matching: find.byType(RawImage)),
      );
      expect(
        painted.image,
        isNotNull,
        reason: 'Brand asset must be decoded, not just laid out',
      );
      expect(painted.image!.width, 192);
      expect(tester.getSize(brand), const Size(40, 40));
      expect(tester.takeException(), isNull);
      await tester.runAsync(() async {
        final image =
            await (boundary.currentContext!.findRenderObject()!
                    as RenderRepaintBoundary)
                .toImage();
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        final file = File(
          'artifacts/reports/verification/donglan/approved-brand-$theme.png',
        );
        await file.parent.create(recursive: true);
        await file.writeAsBytes(data!.buffer.asUint8List());
        image.dispose();
      });
      await tester.pumpWidget(const SizedBox());
      await repo.close();
    });
  }
}
