import 'package:crypto/crypto.dart';

import 'library_models.dart';
import 'note_sync_message.dart';
import 'note_sync_projection.dart';

/// Provider-owned complete immutable content, independently of the SDK graph.
class NoteSyncRevision {
  NoteSyncRevision._(this.message, this.projection);

  factory NoteSyncRevision.fromMessage(
    NoteSyncMessage message, {
    NoteSyncProjection? projection,
  }) {
    if (message.kind == NoteSyncMessageKind.delete) {
      if (projection != null) throw ArgumentError('删除修订不能携带投影');
      return NoteSyncRevision._(message, null);
    }
    if (projection == null || projection.noteId != message.noteId) {
      throw ArgumentError('修订需要同一本笔记的完整投影');
    }
    projection.toSnapshot();
    return NoteSyncRevision._(
      NoteSyncMessage.snapshot(
        projection: projection,
        revisionId: message.revisionId,
        version: message.version,
        parents: message.parents,
      ),
      projection,
    );
  }

  static String contentIdFor(String noteId, String revisionId) {
    if (noteId.isEmpty || revisionId.isEmpty) {
      throw const FormatException('修订身份不能为空');
    }
    return 'note-revision-v1:${sha256.convert(encodeJson([noteId, revisionId]))}';
  }

  final NoteSyncMessage message;
  final NoteSyncProjection? projection;
  String get contentId => contentIdFor(noteId, message.revisionId);
  String get noteId => message.noteId;
  bool get deleted => message.kind == NoteSyncMessageKind.delete;

  /// A simultaneous merge is redundant only if both inputs and the full
  /// result match. A missing baseline by itself never authorizes a merge.
  bool isIdenticalMergeOf(NoteSyncRevision other) {
    if (noteId != other.noteId ||
        deleted ||
        other.deleted ||
        message.parents.length != 2 ||
        other.message.parents.length != 2) {
      return false;
    }
    for (var i = 0; i < 2; i++) {
      final a = message.parents[i], b = other.message.parents[i];
      if (a.length != b.length || a.keys.any((key) => a[key] != b[key])) {
        return false;
      }
    }
    final delta = NoteSyncDelta.between(projection!, other.projection!);
    return delta.upserts.isEmpty &&
        delta.removed.isEmpty &&
        delta.attachmentWrites.isEmpty;
  }

  String joinedRevisionId(NoteSyncRevision other) {
    final inputs = [contentId, other.contentId]..sort();
    return 'join_${sha256.convert(encodeJson(inputs))}';
  }
}

class NoteSyncHead {
  NoteSyncHead({
    required this.noteId,
    required this.businessEpoch,
    required this.contentId,
  }) {
    if (noteId.isEmpty ||
        businessEpoch.isEmpty ||
        !RegExp(r'^note-revision-v1:[a-f0-9]{64}$').hasMatch(contentId)) {
      throw const FormatException('同步当前修订身份无效');
    }
  }
  final String noteId, businessEpoch, contentId;
  Map<String, dynamic> toJson() => {
    'schemaVersion': 1,
    'noteId': noteId,
    'businessEpoch': businessEpoch,
    'contentId': contentId,
  };
  factory NoteSyncHead.fromJson(Map<String, dynamic> json) {
    if (json.length != 4 ||
        json['schemaVersion'] is! int ||
        json['schemaVersion'] != 1 ||
        json['noteId'] is! String ||
        json['businessEpoch'] is! String ||
        json['contentId'] is! String) {
      throw const FormatException('同步当前修订记录损坏');
    }
    return NoteSyncHead(
      noteId: json['noteId'] as String,
      businessEpoch: json['businessEpoch'] as String,
      contentId: json['contentId'] as String,
    );
  }
}

class NoteSyncRevisionUpdate {
  const NoteSyncRevisionUpdate({
    required this.revision,
    required this.expectedHead,
    required this.selectHead,
  });
  final NoteSyncRevision revision;
  final NoteSyncHead? expectedHead;
  final bool selectHead;
}
