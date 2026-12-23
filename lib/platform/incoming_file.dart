import 'dart:typed_data';

class IncomingFile {
  const IncomingFile({required this.name, required this.bytes});
  final String name;
  final Uint8List bytes;

  factory IncomingFile.fromMap(Map<dynamic, dynamic> map) {
    final data = map['data'];
    if (data is! Uint8List || data.isEmpty || data.length > 128 * 1024 * 1024) {
      throw const FormatException('传入文件为空、格式异常或超过 128 MiB 限制');
    }
    var name = (map['name'] as String? ?? '导入文件').split(RegExp(r'[/\\]')).last;
    name = name.replaceAll(RegExp(r'[\x00-\x1f\x7f]'), '').trim();
    if (name.isEmpty) name = '导入文件';
    if (name.length > 240) name = name.substring(name.length - 240);
    return IncomingFile(name: name, bytes: data);
  }
}

class ClipboardImageException implements Exception {
  const ClipboardImageException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// The platform has no clipboard content reader. Unlike permission denial,
/// this lets an existing application-only clipboard remain directly usable.
class ClipboardUnavailableException extends ClipboardImageException {
  const ClipboardUnavailableException(super.message);
}
