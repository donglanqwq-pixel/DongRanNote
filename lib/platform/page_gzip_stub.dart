import 'dart:typed_data';

Future<Uint8List> inflateWebPage(
  Uint8List bytes,
  int expectedLength,
  int maxLength,
) => Future.error(const FormatException('当前平台不支持网页解压'));
