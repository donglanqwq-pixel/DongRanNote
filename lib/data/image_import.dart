import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;

class PreparedImageImport {
  const PreparedImageImport(this.bytes, this.filename);
  final Uint8List bytes;
  final String filename;
}

/// Normalize BMP before any Flutter/browser preview. Stored PNGs also work in
/// thumbnails, PDF exports and browsers that cannot decode BMP themselves.
Future<PreparedImageImport> prepareImageImport(
  Uint8List bytes,
  String filename,
) async {
  final isBmp = bytes.length >= 2 && bytes[0] == 0x42 && bytes[1] == 0x4d;
  if (!isBmp) {
    if (filename.toLowerCase().endsWith('.bmp')) {
      throw const FormatException('BMP 文件内容无效');
    }
    return PreparedImageImport(bytes, filename);
  }
  _validateBmp(bytes);
  final png = await compute(
    _bmpToPng,
    bytes,
    debugLabel: 'image.bmp.normalize',
  );
  final dot = filename.lastIndexOf('.');
  return PreparedImageImport(
    png,
    '${dot > 0 ? filename.substring(0, dot) : filename}.png',
  );
}

void _validateBmp(Uint8List bytes) {
  if (bytes.length > 16 * 1024 * 1024) {
    throw const FormatException('BMP 图片超过 16 MiB 上限');
  }
  if (bytes.length < 54) throw const FormatException('BMP 文件不完整');
  final b = ByteData.sublistView(bytes);
  int u(int offset) => b.getUint32(offset, Endian.little);
  final header = u(14);
  // The decoder supports Windows DIB headers, not OS/2 or compressed RLE.
  if (![40, 56, 108, 124].contains(header) || bytes.length < 14 + header) {
    throw const FormatException('暂不支持此 BMP 头格式，请转为 PNG');
  }
  final width = b.getInt32(18, Endian.little);
  final height = b.getInt32(22, Endian.little).abs();
  if (width < 1 ||
      height < 1 ||
      width > 4096 ||
      height > 4096 ||
      width * height > 8000000) {
    throw const FormatException('BMP 尺寸上限为单边 4096、总计 800 万像素');
  }
  final bits = b.getUint16(28, Endian.little);
  final compression = u(30);
  if (b.getUint16(26, Endian.little) != 1 ||
      ![1, 4, 8, 16, 24, 32].contains(bits) ||
      ![0, 3].contains(compression) ||
      (compression != 0 && bits != 16 && bits != 32)) {
    throw const FormatException('暂不支持此 BMP 编码，请转为 PNG');
  }
  final colors = u(46);
  if (colors > 256 || (bits <= 8 && colors > (1 << bits))) {
    throw const FormatException('BMP 调色板无效');
  }
  final paletteBytes = bits <= 8 ? (colors == 0 ? 1 << bits : colors) * 4 : 0;
  final maskBytes = header == 40 && compression == 3 ? 12 : 0;
  final offset = u(10);
  final rowBytes = ((width * bits + 31) ~/ 32) * 4;
  if (offset < 14 + header + maskBytes + paletteBytes ||
      offset > bytes.length ||
      rowBytes * height > bytes.length - offset) {
    throw const FormatException('BMP 像素数据不完整');
  }
}

Uint8List _bmpToPng(Uint8List bytes) {
  _validateBmp(bytes);
  try {
    final image = img.decodeBmp(bytes);
    if (image == null) throw const FormatException('BMP 图片无法解码');
    final header = ByteData.sublistView(bytes);
    // A missing alpha mask means opaque RGB, not transparent black. Some DIB
    // variants are decoded with four channels and alpha=0 by package:image.
    // Repair only headers that explicitly contain a zero alpha-mask field;
    // preserve all actual alpha values when a nonzero mask is supplied.
    if (header.getUint32(14, Endian.little) > 40 &&
        header.getUint32(66, Endian.little) == 0 &&
        image.numChannels == 4) {
      for (final pixel in image) {
        pixel.a = 255;
      }
    }
    // PNG preserves alpha; BMP bottom-up/top-down orientation is handled by
    // the decoder. Fast lossless compression avoids costly level-9 encoding.
    return Uint8List.fromList(img.encodePng(image, level: 1));
  } catch (_) {
    throw const FormatException('BMP 图片损坏或编码不受支持');
  }
}
