import 'dart:typed_data';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:image/image.dart' as img;
import 'package:lightweight_notes/data/encoded_image_size.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final encoders = <String, Uint8List Function(img.Image)>{
    'PNG': (image) => Uint8List.fromList(img.encodePng(image)),
    'JPEG': (image) => Uint8List.fromList(img.encodeJpg(image)),
    'GIF': (image) => Uint8List.fromList(img.encodeGif(image)),
    'BMP': (image) =>
        Uint8List.fromList(img.encodeBmp(image.convert(numChannels: 4))),
  };
  for (final encoder in encoders.entries) {
    test(
      '${encoder.key} header dimensions and real platform decode agree',
      () async {
        final source = img.Image(width: 37, height: 19);
        source.setPixelRgb(0, 0, 200, 50, 100);
        final bytes = encoder.value(source);
        expect(rasterImageHeaderSize(bytes), (width: 37, height: 19));
        expect(await encodedImageSize(bytes), (width: 37, height: 19));
        final codec = await ui.instantiateImageCodec(
          await imageDecodeBytes(bytes),
          targetWidth: 18,
          targetHeight: 9,
          allowUpscaling: false,
        );
        try {
          final frame = await codec.getNextFrame();
          expect(frame.image.width, 18);
          expect(frame.image.height, 9);
          frame.image.dispose();
        } finally {
          codec.dispose();
        }
      },
    );
  }

  test(
    'JPEG orientation swaps dimensions before display target calculation',
    () async {
      final source = img.Image(width: 40, height: 20);
      for (final orientation in [1, 3, 6, 8]) {
        source.exif.imageIfd.orientation = orientation;
        final bytes = Uint8List.fromList(img.encodeJpg(source));
        final expected = orientation >= 5
            ? (width: 20, height: 40)
            : (width: 40, height: 20);
        expect(rasterImageHeaderSize(bytes), expected);
        final codec = await ui.instantiateImageCodec(
          bytes,
          allowUpscaling: false,
        );
        try {
          final frame = await codec.getNextFrame();
          expect((
            width: frame.image.width,
            height: frame.image.height,
          ), expected);
          frame.image.dispose();
        } finally {
          codec.dispose();
        }
      }
    },
  );

  test('PNG eXIf dimensions agree with the real platform codec', () async {
    // Synthetic 40x20 PNG, TIFF orientation6, produced by the independent review.
    final bytes = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAACgAAAAUCAIAAABwJOjsAAAAGmVYSWZNTQAqAAAACAABARIAAwAAAAEABgAAAAAAANZnS2kAAAAzSURBVHic7c1BAQAwDAIxin/P6xsD18eIgczTDR+9aowxV6XGGHNVaowxV6XGGHOVPo8XMKcBJwleza0AAAAASUVORK5CYII=',
    );
    expect(rasterImageHeaderSize(bytes), (width: 20, height: 40));
    final size = await encodedImageSize(bytes);
    final codec = await ui.instantiateImageCodec(bytes, allowUpscaling: false);
    try {
      final frame = await codec.getNextFrame();
      expect(size, (width: frame.image.width, height: frame.image.height));
      if (kIsWeb) expect(size, (width: 20, height: 40));
      frame.image.dispose();
    } finally {
      codec.dispose();
    }
  });

  test('unsupported, empty and truncated headers fail explicitly', () {
    for (final bytes in [
      Uint8List(0),
      Uint8List.fromList([1, 2, 3]),
      Uint8List.fromList([137, 80, 78, 71, 13, 10, 26, 10]),
    ]) {
      expect(() => rasterImageHeaderSize(bytes), throwsFormatException);
    }
  });
}
