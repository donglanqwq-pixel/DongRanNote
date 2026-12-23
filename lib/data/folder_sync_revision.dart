import 'package:crypto/crypto.dart';

import 'library_models.dart';
import 'library_sync_message.dart';

/// Complete provider-owned folder metadata, independent of the SDK graph.
class NoteFolderSyncRevision {
  NoteFolderSyncRevision.fromMessage(this.message);

  final NoteFolderSyncMessage message;
  String get folderId => message.folderId;
  bool get deleted => message.deleted;
  String get contentId => contentIdFor(folderId, message.revisionId);

  static String contentIdFor(String folderId, String revisionId) {
    if (folderId.isEmpty || revisionId.isEmpty) {
      throw const FormatException('文件夹修订身份不能为空');
    }
    return 'folder-revision-v1:${sha256.convert(encodeJson([folderId, revisionId]))}';
  }
}

class NoteFolderSyncHead {
  NoteFolderSyncHead({
    required this.folderId,
    required this.businessEpoch,
    required this.contentId,
  }) {
    if (folderId.isEmpty ||
        businessEpoch.isEmpty ||
        !RegExp(r'^folder-revision-v1:[a-f0-9]{64}$').hasMatch(contentId)) {
      throw const FormatException('文件夹同步当前修订身份无效');
    }
  }

  final String folderId, businessEpoch, contentId;

  Map<String, dynamic> toJson() => {
    'schemaVersion': 1,
    'folderId': folderId,
    'businessEpoch': businessEpoch,
    'contentId': contentId,
  };

  factory NoteFolderSyncHead.fromJson(Map<String, dynamic> json) {
    if (json.length != 4 ||
        json['schemaVersion'] is! int ||
        json['schemaVersion'] != 1 ||
        json['folderId'] is! String ||
        json['businessEpoch'] is! String ||
        json['contentId'] is! String) {
      throw const FormatException('文件夹同步当前修订记录损坏');
    }
    return NoteFolderSyncHead(
      folderId: json['folderId'] as String,
      businessEpoch: json['businessEpoch'] as String,
      contentId: json['contentId'] as String,
    );
  }
}

class NoteFolderSyncRevisionUpdate {
  const NoteFolderSyncRevisionUpdate({
    required this.revision,
    required this.expectedHead,
    required this.selectHead,
  });

  final NoteFolderSyncRevision revision;
  final NoteFolderSyncHead? expectedHead;
  final bool selectHead;
}
