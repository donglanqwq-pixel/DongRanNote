import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/paper_appearance.dart';
import 'package:lightweight_notes/data/pdf_lightness.dart';

Future<ui.Image> solid(int argb) async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawRect(
    const ui.Rect.fromLTWH(0, 0, 4, 4),
    ui.Paint()..color = ui.Color(argb),
  );
  final picture = recorder.endRecording();
  try {
    return await picture.toImage(4, 4);
  } finally {
    picture.dispose();
  }
}

Future<List<int>> rgba(ui.Image image) async {
  final bytes = (await image.toByteData(
    format: ui.ImageByteFormat.rawStraightRgba,
  ))!;
  return List.generate(4, bytes.getUint8);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'HSL reversal keeps warm hue rather than producing its RGB complement',
    () async {
      final source = await solid(0xffcc9966);
      final result = await applyPdfLightness(source, PdfLightness.inverted);
      try {
        expect(await rgba(source), [204, 153, 102, 255]);
        expect(await rgba(result), [153, 102, 51, 255]);
        expect(identical(source, result), isFalse);
        expect(source.debugDisposed, isFalse);
      } finally {
        result.dispose();
        source.dispose();
      }
    },
  );

  test(
    'partial alpha is unchanged through straight/premultiplied conversion',
    () async {
      final source = await solid(0x80cc9966);
      final before = await rgba(source);
      final result = await applyPdfLightness(source, PdfLightness.inverted);
      try {
        final after = await rgba(result);
        expect(after[3], before[3]);
        for (final (i, channel) in [153, 102, 51].indexed) {
          expect(after[i], closeTo(channel, 3));
        }
      } finally {
        result.dispose();
        source.dispose();
      }
    },
  );

  test(
    'original and already matching tone return caller-owned source',
    () async {
      final light = await solid(0xffffffff);
      final dark = await solid(0xff000000);
      try {
        expect(
          await applyPdfLightness(light, PdfLightness.original),
          same(light),
        );
        expect(await applyPdfLightness(light, PdfLightness.light), same(light));
        expect(await applyPdfLightness(dark, PdfLightness.dark), same(dark));
        expect(light.debugDisposed, isFalse);
        expect(dark.debugDisposed, isFalse);
      } finally {
        light.dispose();
        dark.dispose();
      }
    },
  );

  test('working memory is rejected before pixel read; failure retains caller ownership', () async {
    final source = await solid(0xffcc9966);
    try {
      await expectLater(
        applyPdfLightness(
          source,
          PdfLightness.inverted,
          maxWorkingBytes: 4 * 4 * 4 * pdfLightnessWorkingCopies - 1,
        ),
        throwsA(isA<FormatException>()),
      );
      expect(source.debugDisposed, isFalse);
      expect(await rgba(source), [204, 153, 102, 255]);
    } finally {
      source.dispose();
    }
  });
}
