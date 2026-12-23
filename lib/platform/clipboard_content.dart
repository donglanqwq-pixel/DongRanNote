import 'incoming_file.dart';

/// One clipboard generation, read by a single user-requested operation.
class ClipboardContent {
  const ClipboardContent({
    this.image,
    this.text,
    this.revision,
    this.ownerToken,
  });

  final IncomingFile? image;
  final String? text;
  final String? revision;
  final String? ownerToken;

  bool get isEmpty =>
      image == null && (text == null || text!.isEmpty) && ownerToken == null;

  factory ClipboardContent.fromMap(Map<dynamic, dynamic> map) {
    String? string(String key, int limit) {
      final value = map[key];
      if (value == null) return null;
      if (value is! String || value.length > limit) {
        throw FormatException('剪贴板 $key 格式无效或超过长度限制');
      }
      return value;
    }

    IncomingFile? image;
    final imageMap = map['image'];
    if (imageMap != null) {
      if (imageMap is! Map) throw const FormatException('剪贴板图片格式无效');
      image = IncomingFile.fromMap(imageMap);
      if (image.bytes.length > 64 * 1024 * 1024) {
        throw const FormatException('剪贴板图片超过 64 MiB 限制');
      }
    }
    return ClipboardContent(
      image: image,
      text: string('text', 100000),
      revision: string('revision', 256),
      ownerToken: string('ownerToken', 128),
    );
  }
}
