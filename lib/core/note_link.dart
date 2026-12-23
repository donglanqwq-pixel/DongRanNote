import 'dart:ui';

/// A stable document destination. The optional region uses page coordinates.
class NoteLink {
  NoteLink({required this.noteId, required this.pageId, this.region}) {
    for (final id in [noteId, pageId]) {
      if (id.trim().isEmpty || id.length > 256) {
        throw const FormatException('链接笔记和页面标识无效');
      }
    }
    final bounds = region;
    if (bounds != null &&
        (![
              bounds.left,
              bounds.top,
              bounds.right,
              bounds.bottom,
              bounds.width,
              bounds.height,
            ].every((value) => value.isFinite) ||
            bounds.width <= 0 ||
            bounds.height <= 0)) {
      throw const FormatException('链接区域必须是有限的正面积矩形');
    }
  }

  final String noteId;
  final String pageId;
  final Rect? region;

  Map<String, dynamic> toJson() => {
    'noteId': noteId,
    'pageId': pageId,
    if (region case final bounds?)
      'region': [bounds.left, bounds.top, bounds.right, bounds.bottom],
  };

  factory NoteLink.fromJson(Object? value) {
    if (value is! Map ||
        value['noteId'] is! String ||
        value['pageId'] is! String) {
      throw const FormatException('链接目标格式无效');
    }
    final raw = value['region'];
    Rect? region;
    if (raw != null) {
      if (raw is! List ||
          raw.length != 4 ||
          !raw.every(
            (coordinate) => coordinate is num && coordinate.isFinite,
          )) {
        throw const FormatException('链接区域格式无效');
      }
      region = Rect.fromLTRB(
        (raw[0] as num).toDouble(),
        (raw[1] as num).toDouble(),
        (raw[2] as num).toDouble(),
        (raw[3] as num).toDouble(),
      );
    }
    return NoteLink(
      noteId: value['noteId'] as String,
      pageId: value['pageId'] as String,
      region: region,
    );
  }
}
