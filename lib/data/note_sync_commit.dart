import 'dart:convert';
import 'dart:typed_data';

/// Business-side identity persisted with the exact Note transaction. This is
/// separate from the SDK SQLite acknowledgement and survives lost replies.
class NoteSyncCommitKey {
  NoteSyncCommitKey({
    required this.applicationId,
    required this.spaceId,
    required this.replicaId,
    required this.businessEpoch,
    required this.sourceReplicaId,
    required this.batchId,
    required Uint8List contentDigest,
  }) : contentDigest = Uint8List.fromList(contentDigest).asUnmodifiableView() {
    if (contentDigest.length != 32 ||
        [
          applicationId,
          spaceId,
          replicaId,
          businessEpoch,
          sourceReplicaId,
          batchId,
        ].any((value) => value.isEmpty)) {
      throw const FormatException('同步应用身份无效');
    }
  }

  final String applicationId, spaceId, replicaId, businessEpoch;
  final String sourceReplicaId, batchId;
  final Uint8List contentDigest;

  /// Epoch and digest are intentionally absent from the lookup address: a
  /// conflicting replay must return its original key, not appear uncommitted.
  List<String> get lookupAddress =>
      address(applicationId, spaceId, replicaId, sourceReplicaId, batchId);

  static List<String> address(
    String applicationId,
    String spaceId,
    String replicaId,
    String sourceReplicaId,
    String batchId,
  ) => [applicationId, spaceId, replicaId, sourceReplicaId, batchId];

  Map<String, dynamic> toJson() => {
    'applicationId': applicationId,
    'spaceId': spaceId,
    'replicaId': replicaId,
    'businessEpoch': businessEpoch,
    'sourceReplicaId': sourceReplicaId,
    'batchId': batchId,
    'contentDigest': base64Encode(contentDigest),
  };

  factory NoteSyncCommitKey.fromJson(Map<String, dynamic> json) =>
      NoteSyncCommitKey(
        applicationId: json['applicationId'] as String,
        spaceId: json['spaceId'] as String,
        replicaId: json['replicaId'] as String,
        businessEpoch: json['businessEpoch'] as String,
        sourceReplicaId: json['sourceReplicaId'] as String,
        batchId: json['batchId'] as String,
        contentDigest: base64Decode(json['contentDigest'] as String),
      );
}

class NoteSyncCommitReceipt {
  NoteSyncCommitReceipt({required this.key, required Uint8List receipt})
    : receipt = Uint8List.fromList(receipt).asUnmodifiableView() {
    if (receipt.isEmpty) throw const FormatException('同步应用凭据不能为空');
  }
  final NoteSyncCommitKey key;
  final Uint8List receipt;

  Map<String, dynamic> toJson() => {
    'version': 1,
    'key': key.toJson(),
    'receipt': base64Encode(receipt),
  };

  factory NoteSyncCommitReceipt.fromJson(Map<String, dynamic> json) {
    if (json['version'] != 1) throw const FormatException('不支持的同步凭据版本');
    return NoteSyncCommitReceipt(
      key: NoteSyncCommitKey.fromJson(
        Map<String, dynamic>.from(json['key'] as Map),
      ),
      receipt: base64Decode(json['receipt'] as String),
    );
  }
}
