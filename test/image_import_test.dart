import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:lightweight_notes/data/image_import.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';

Uint8List bitmap({bool topDown = false}) {
  final bytes = Uint8List(62);
  final b = ByteData.sublistView(bytes);
  bytes[0] = 66;
  bytes[1] = 77;
  b.setUint32(2, 62, Endian.little);
  b.setUint32(10, 54, Endian.little);
  b.setUint32(14, 40, Endian.little);
  b.setInt32(18, 1, Endian.little);
  b.setInt32(22, topDown ? -2 : 2, Endian.little);
  b.setUint16(26, 1, Endian.little);
  b.setUint16(28, 24, Endian.little);
  // top red, bottom blue, with four-byte row alignment.
  bytes[topDown ? 56 : 60] = 255;
  bytes[topDown ? 58 : 54] = 255;
  return bytes;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('normalizes bottom-up and top-down BMP into identical PNG', () async {
    for (final topDown in [false, true]) {
      final result = await prepareImageImport(
        bitmap(topDown: topDown),
        'photo.bmp',
      );
      expect(result.filename, 'photo.png');
      final image = img.decodePng(result.bytes)!;
      expect(image.width, 1);
      expect(image.height, 2);
      expect(image.getPixel(0, 0).r, 255);
      expect(image.getPixel(0, 1).b, 255);
    }
  });
  test('explicit alpha mask survives PNG conversion', () async {
    final bytes = Uint8List(74);
    final b = ByteData.sublistView(bytes);
    bytes[0] = 66;
    bytes[1] = 77;
    b.setUint32(2, 74, Endian.little);
    b.setUint32(10, 70, Endian.little);
    b.setUint32(14, 56, Endian.little);
    b.setInt32(18, 1, Endian.little);
    b.setInt32(22, 1, Endian.little);
    b.setUint16(26, 1, Endian.little);
    b.setUint16(28, 32, Endian.little);
    b.setUint32(30, 3, Endian.little);
    for (final pair in [
      [54, 0xff0000],
      [58, 0xff00],
      [62, 0xff],
      [66, 0xff000000],
    ]) {
      b.setUint32(pair[0], pair[1], Endian.little);
    }
    b.setUint32(70, 0x80ff0000, Endian.little);
    final result = await prepareImageImport(bytes, 'alpha.bmp');
    final pixel = img.decodePng(result.bytes)!.getPixel(0, 0);
    expect(pixel.r, 255);
    expect(pixel.a, 128);
  });
  test('DIB56 without alpha mask remains opaque', () async {
    final bytes = Uint8List(74);
    final b = ByteData.sublistView(bytes);
    bytes[0] = 66;
    bytes[1] = 77;
    b.setUint32(2, 74, Endian.little);
    b.setUint32(10, 70, Endian.little);
    b.setUint32(14, 56, Endian.little);
    b.setInt32(18, 1, Endian.little);
    b.setInt32(22, 1, Endian.little);
    b.setUint16(26, 1, Endian.little);
    b.setUint16(28, 32, Endian.little);
    b.setUint32(30, 3, Endian.little);
    for (final pair in [
      [54, 0xff0000],
      [58, 0xff00],
      [62, 0xff],
    ]) {
      b.setUint32(pair[0], pair[1], Endian.little);
    }
    b.setUint32(70, 0x00ff0000, Endian.little);
    final result = await prepareImageImport(bytes, 'opaque.bmp');
    final pixel = img.decodePng(result.bytes)!.getPixel(0, 0);
    expect(pixel.r, 255);
    expect(pixel.a, 255);
  });
  test('DIB40 alpha-bitfields is explicitly unsupported', () async {
    final bytes = bitmap();
    final b = ByteData.sublistView(bytes);
    b.setUint16(28, 32, Endian.little);
    b.setUint32(30, 6, Endian.little);
    await expectLater(
      prepareImageImport(bytes, 'alpha.bmp'),
      throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'message',
          contains('暂不支持此 BMP 编码'),
        ),
      ),
    );
  });
  test('media import stores PNG for render/export compatibility', () async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    final media = MediaService(repo);
    try {
      final object = await media.importImage(bitmap(), 'source.bmp');
      final stored = await repo.readAsset(object.assetId!);
      final png = img.decodePng(stored!)!;
      expect(png.width, 1);
      expect(png.height, 2);
      expect(object.height / object.width, 2);
    } finally {
      media.dispose();
      await repo.close();
    }
  });
  test('sniffs BMP independently of extension', () async {
    expect(
      (await prepareImageImport(bitmap(), 'image.bin')).filename,
      'image.png',
    );
  });
  test('non-BMP bytes preserved', () async {
    final bytes = Uint8List.fromList([1, 2, 3]);
    expect((await prepareImageImport(bytes, 'a.png')).bytes, same(bytes));
  });
  test('rejects bad signature and truncated bitmap', () async {
    await expectLater(
      prepareImageImport(Uint8List(60), 'bad.bmp'),
      throwsFormatException,
    );
    await expectLater(
      prepareImageImport(bitmap().sublist(0, 55), 'bad.bmp'),
      throwsFormatException,
    );
  });
  test('rejects allocation bomb and huge palette before decoder', () async {
    final huge = bitmap();
    ByteData.sublistView(huge).setInt32(18, 0x7fffffff, Endian.little);
    await expectLater(
      prepareImageImport(huge, 'bad.bmp'),
      throwsFormatException,
    );
    final palette = bitmap();
    ByteData.sublistView(palette).setUint32(46, 0xffffffff, Endian.little);
    await expectLater(
      prepareImageImport(palette, 'bad.bmp'),
      throwsFormatException,
    );
  });
  test('rejects compressed BMP with actionable failure', () async {
    final rle = bitmap();
    ByteData.sublistView(rle).setUint32(30, 1, Endian.little);
    await expectLater(
      prepareImageImport(rle, 'bad.bmp'),
      throwsFormatException,
    );
  });
}
