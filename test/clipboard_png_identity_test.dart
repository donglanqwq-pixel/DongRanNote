import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:lightweight_notes/platform/clipboard_png_identity.dart';

void main() {
  test('PNG compression changes preserve dimensions and RGBA identity', () {
    final image = img.Image(width: 3, height: 2, numChannels: 4)
      ..setPixelRgba(0, 0, 20, 40, 60, 128);
    final original = img.encodePng(image, level: 0);
    final recompressed = img.encodePng(image, level: 9);
    expect(recompressed, isNot(orderedEquals(original)));
    final identity = clipboardPngIdentity(original);
    expect(identity, isNotNull);
    expect(clipboardPngIdentity(recompressed), identity);
    image.setPixelRgba(0, 0, 20, 40, 60, 129);
    expect(clipboardPngIdentity(img.encodePng(image)), isNot(identity));
    image.setPixelRgba(0, 0, 21, 40, 60, 128);
    expect(clipboardPngIdentity(img.encodePng(image)), isNot(identity));
    expect(
      clipboardPngIdentity(img.encodePng(img.Image(width: 2, height: 3))),
      isNot(identity),
    );
  });

  test(
    'ownership decode rejects invalid and oversized PNG before pixel decode',
    () {
      final png = img.encodePng(img.Image(width: 1, height: 1, numChannels: 4));
      expect(clipboardPngIdentity(Uint8List(0)), isNull);
      expect(clipboardPngIdentity(Uint8List.fromList([1, 2, 3])), isNull);
      expect(clipboardPngIdentity(Uint8List.sublistView(png, 0, 33)), isNull);
      final corrupt = Uint8List.fromList(png)..[29] ^= 1; // IHDR checksum.
      expect(clipboardPngIdentity(corrupt), isNull);
      final hugeHeader = Uint8List.fromList(png);
      ByteData.sublistView(hugeHeader)
          .setUint32(16, clipboardPngMaxDimension + 1);
      expect(clipboardPngIdentity(hugeHeader), isNull);
      final oversized = Uint8List(clipboardPngMaxBytes + 1)..setAll(0, png);
      expect(clipboardPngIdentity(oversized), isNull);
      final animated = Uint8List.fromList([
        ...png.sublist(0, 33),
        0, 0, 0, 8, 97, 99, 84, 76, // acTL cannot identify a static preview.
        0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0,
        ...png.sublist(33),
      ]);
      expect(clipboardPngIdentity(animated), isNull);
    },
  );
}
