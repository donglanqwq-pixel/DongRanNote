@TestOn('vm')
library;

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/text_fonts.dart';

import 'support/font_fixtures.dart';

Future<Uint8List> _glyph(String text, String family) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  final painter = TextPainter(
    text: TextSpan(
      text: text,
      style: noteTextStyle(
        storedFamily: family,
        fontSize: 64,
        color: const Color(0xff000000),
      ),
    ),
    textDirection: TextDirection.ltr,
  )..layout();
  painter.paint(canvas, const Offset(8, 8));
  painter.dispose();
  final picture = recorder.endRecording();
  final image = await picture.toImage(100, 100);
  final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  image.dispose();
  picture.dispose();
  return Uint8List.fromList(data!.buffer.asUint8List());
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('host fixtures cache bytes and register generic aliases with real CJK glyphs', () async {
    for (final path in noteFontAssets.values) {
      final loads = await Future.wait([
        loadFontFixture(path),
        loadFontFixture(path),
      ]);
      expect(identical(loads.first, loads.last), isTrue);
    }
    for (final family in ['sans-serif', 'serif', 'monospace']) {
      final first = await _glyph('永', family);
      final second = await _glyph('汉', family);
      var ink = 0, different = 0;
      for (var i = 0; i < first.length; i += 4) {
        if (first[i + 3] > 0) ink++;
        if (first[i + 3] != second[i + 3]) different++;
      }
      print('$family: ink=$ink distinctGlyphPixels=$different');
      expect(ink, greaterThan(100), reason: family);
      expect(
        different,
        greaterThan(100),
        reason: '$family must not render identical tofu',
      );
    }
  });
}
