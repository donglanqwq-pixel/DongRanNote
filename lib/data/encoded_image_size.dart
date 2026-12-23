import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:image/image.dart' as img;

import 'image_import.dart';

typedef EncodedImageSize = ({int width, int height});

/// Browser ImageDecoder does not accept every BMP variant. Normalize only the
/// decode copy with the existing bounded converter; originals remain untouched.
Future<Uint8List> imageDecodeBytes(Uint8List bytes) async {
  if (kIsWeb && bytes.length >= 2 && bytes[0] == 0x42 && bytes[1] == 0x4d) {
    return (await prepareImageImport(bytes, 'preview.bmp')).bytes;
  }
  return bytes;
}

/// Read dimensions before allocating decoded pixels. Web's encoded
/// ImageDescriptor does not expose width/height; use the existing header
/// decoders there, retaining native platform-format support elsewhere.
Future<EncodedImageSize> encodedImageSize(Uint8List bytes) async {
  if (kIsWeb) return rasterImageHeaderSize(bytes);
  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  ui.ImageDescriptor? descriptor;
  try {
    descriptor = await ui.ImageDescriptor.encoded(buffer);
    return _size(descriptor.width, descriptor.height);
  } finally {
    descriptor?.dispose();
    buffer.dispose();
  }
}

EncodedImageSize rasterImageHeaderSize(Uint8List bytes) {
  try {
    final decoder = img.findDecoderForData(bytes);
    final info = decoder?.startDecode(bytes);
    if (info == null) throw const FormatException('图片格式不受支持或文件损坏');
    var width = info.width, height = info.height;
    final orientation = decoder is img.JpegDecoder
        ? img.decodeJpgExif(bytes)?.imageIfd.orientation ?? 1
        : decoder is img.PngDecoder
        ? _pngOrientation(bytes)
        : 1;
    if (orientation >= 5 && orientation <= 8) {
      final swap = width;
      width = height;
      height = swap;
    }
    return _size(width, height);
  } on FormatException {
    rethrow;
  } catch (_) {
    throw const FormatException('图片头损坏或尺寸无效');
  }
}

int _pngOrientation(Uint8List bytes) {
  final data = ByteData.sublistView(bytes);
  // PNG eXIf carries a TIFF metadata payload. Skip other chunks without
  // copying/inflating pixels; package:image supplies the EXIF parser.
  for (var offset = 8; offset <= bytes.length - 12;) {
    final length = data.getUint32(offset, Endian.big);
    if (length > bytes.length - offset - 12) {
      throw const FormatException('PNG 数据块不完整');
    }
    if (bytes[offset + 4] == 101 &&
        bytes[offset + 5] == 88 &&
        bytes[offset + 6] == 73 &&
        bytes[offset + 7] == 102) {
      return img.ExifData.fromInputBuffer(
            img.InputBuffer(
              Uint8List.sublistView(bytes, offset + 8, offset + 8 + length),
            ),
          ).imageIfd.orientation ??
          1;
    }
    offset += length + 12;
  }
  return 1;
}

EncodedImageSize _size(int width, int height) {
  if (width < 1 || height < 1) throw const FormatException('图片尺寸无效');
  return (width: width, height: height);
}
