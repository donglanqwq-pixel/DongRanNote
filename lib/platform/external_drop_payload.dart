import 'dart:typed_data';
import 'dart:ui';

import '../data/image_import.dart';

/// A user initiated external drop. Coordinates are Flutter-view logical pixels.
class ExternalDropPayload {
  const ExternalDropPayload({
    required this.position,
    this.text,
    this.bytes,
    this.name,
    this.document = false,
  });
  final Offset position;
  final String? text;
  final Uint8List? bytes;
  final String? name;
  final bool document;

  static const maxImageBytes = 16 * 1024 * 1024;
  static const maxImagePixels = 24000000;
  static const maxTextLength = 100000;
  static const maxDocumentBytes = 128 * 1024 * 1024;

  static String? documentExtension(String name) {
    final extension = name.split('.').last.toLowerCase();
    return const {'dlnote', 'pdf', 'md', 'markdown'}.contains(extension) &&
            name.contains('.')
        ? extension
        : null;
  }

  static bool isImageName(String name) =>
      RegExp(r'\.(png|jpe?g|webp|bmp)$', caseSensitive: false).hasMatch(name);

  static ExternalDropPayload prepareDocument(
    Uint8List data,
    String filename,
    Offset position,
  ) {
    final name = filename.split(RegExp(r'[/\\]')).last;
    if (documentExtension(name) == null ||
        data.isEmpty ||
        data.length > maxDocumentBytes) {
      throw const FormatException('拖入文件格式不受支持、为空或超过 128 MiB');
    }
    return ExternalDropPayload(
      position: position,
      bytes: data,
      name: name,
      document: true,
    );
  }

  /// Normalize BMP through the same bounded decoder used by file import.
  static Future<ExternalDropPayload> prepareImage(
    Uint8List data,
    Offset position, {
    String? name,
  }) async {
    final extension = imageExtension(data);
    final base = name
        ?.split(RegExp(r'[/\\]'))
        .last
        .replaceFirst(RegExp(r'\.[^.]+$'), '');
    final prepared = await prepareImageImport(
      data,
      '${base == null || base.isEmpty ? '拖入图片' : base}.$extension',
    );
    return ExternalDropPayload(
      position: position,
      bytes: prepared.bytes,
      name: prepared.filename,
    );
  }

  static String validateText(String value) {
    if (value.trim().isEmpty || value.length > maxTextLength) {
      throw const FormatException('拖入文字为空或超过 10 万字符');
    }
    return value;
  }

  /// Verify signatures rather than trusting extension or MIME. Full decode and
  /// dimension limits remain the importing media service's responsibility.
  static String imageExtension(Uint8List data) {
    if (data.isEmpty || data.length > maxImageBytes) {
      throw const FormatException('拖入图片为空或超过 16 MiB');
    }
    if (data.length >= 8 &&
        data[0] == 137 &&
        data[1] == 80 &&
        data[2] == 78 &&
        data[3] == 71 &&
        data[4] == 13 &&
        data[5] == 10 &&
        data[6] == 26 &&
        data[7] == 10) {
      return 'png';
    }
    if (data.length >= 3 &&
        data[0] == 255 &&
        data[1] == 216 &&
        data[2] == 255) {
      return 'jpg';
    }
    if (data.length >= 12 &&
        String.fromCharCodes(data.sublist(0, 4)) == 'RIFF' &&
        String.fromCharCodes(data.sublist(8, 12)) == 'WEBP') {
      return 'webp';
    }
    // Windows/OS2 BMP signature. Structural/dimension validation and PNG
    // normalization must use the same safe importer as ordinary image import.
    if (data.length >= 26 && data[0] == 0x42 && data[1] == 0x4d) {
      return 'bmp';
    }
    throw const FormatException('仅支持 PNG、JPEG、WebP 和 BMP 图片');
  }
}
