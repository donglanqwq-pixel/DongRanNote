import 'dart:typed_data';

import 'package:image/image.dart' as img;

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/platform/external_drop_payload.dart';

void main() {
  test(
    'drop BMP normalizes with shared decoder and keeps its drop position',
    () async {
      final bmp = Uint8List.fromList(
        img.encodeBmp(img.Image(width: 2, height: 3, numChannels: 4)),
      );
      final result = await ExternalDropPayload.prepareImage(
        bmp,
        const Offset(12, 34),
      );
      expect(result.position, const Offset(12, 34));
      expect(result.name, endsWith('.png'));
      expect(ExternalDropPayload.imageExtension(result.bytes!), 'png');
      final decoded = img.decodePng(result.bytes!);
      expect(decoded?.width, 2);
      expect(decoded?.height, 3);
    },
  );
  test(
    'drop refuses malformed and excessive BMP dimensions before UI insertion',
    () async {
      final malformed = Uint8List(54)
        ..[0] = 0x42
        ..[1] = 0x4d;
      await expectLater(
        ExternalDropPayload.prepareImage(malformed, Offset.zero),
        throwsA(isA<FormatException>()),
      );
      final huge = Uint8List.fromList(
        img.encodeBmp(img.Image(width: 2, height: 3, numChannels: 4)),
      );
      ByteData.sublistView(huge).setInt32(18, 100000, Endian.little);
      await expectLater(
        ExternalDropPayload.prepareImage(huge, Offset.zero),
        throwsA(isA<FormatException>()),
      );
    },
  );
  test('drop uses signatures, rejects SVG, HTML and arbitrary bytes', () {
    expect(
      ExternalDropPayload.imageExtension(
        Uint8List.fromList([137, 80, 78, 71, 13, 10, 26, 10]),
      ),
      'png',
    );
    expect(
      ExternalDropPayload.imageExtension(Uint8List.fromList([255, 216, 255])),
      'jpg',
    );
    for (final value in ['<svg/>', '<html/>', 'data:image/png;base64,test']) {
      expect(
        () => ExternalDropPayload.imageExtension(
          Uint8List.fromList(value.codeUnits),
        ),
        throwsFormatException,
      );
    }
  });
  test('BMP classified by signature; truncated and oversized BMP rejected', () {
    final bmp = Uint8List(54)
      ..[0] = 0x42
      ..[1] = 0x4d;
    expect(ExternalDropPayload.imageExtension(bmp), 'bmp');
    expect(
      () =>
          ExternalDropPayload.imageExtension(Uint8List.fromList([0x42, 0x4d])),
      throwsFormatException,
    );
    final huge = Uint8List(ExternalDropPayload.maxImageBytes + 1)
      ..[0] = 0x42
      ..[1] = 0x4d;
    expect(
      () => ExternalDropPayload.imageExtension(huge),
      throwsFormatException,
    );
    // Classification is not decoding: malformed headers must still pass the
    // common safe image importer before any asset or note object is created.
  });
  test('empty and oversized imports rejected before decode', () {
    expect(
      () => ExternalDropPayload.imageExtension(Uint8List(0)),
      throwsFormatException,
    );
    expect(
      () => ExternalDropPayload.imageExtension(
        Uint8List(ExternalDropPayload.maxImageBytes + 1),
      ),
      throwsFormatException,
    );
    expect(() => ExternalDropPayload.validateText('  '), throwsFormatException);
    expect(
      () => ExternalDropPayload.validateText('x' * 100001),
      throwsFormatException,
    );
    expect(ExternalDropPayload.validateText('hello\n冬冉'), 'hello\n冬冉');
  });
}
