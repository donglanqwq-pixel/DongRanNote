import 'dart:typed_data';

const noteGlobalSendApplicationId = 'dev.globalsend.globalsend';

class NoteFileRecipient {
  const NoteFileRecipient({
    required this.deviceId,
    required this.name,
    required this.platform,
    required this.applicationId,
    required this.installationId,
  });
  factory NoteFileRecipient.fromJson(Map<String, dynamic> value) =>
      NoteFileRecipient(
        deviceId: value['deviceId'] as String,
        name: value['name'] as String? ?? value['deviceId'] as String,
        platform: value['platform'] as String? ?? '',
        applicationId: value['applicationId'] as String,
        installationId: value['installationId'] as String,
      );
  final String deviceId, name, platform, applicationId, installationId;
  bool isRemoteFrom(String? localDeviceId) => deviceId != localDeviceId;
  String get key => '$deviceId/$applicationId/$installationId';
  String get applicationName => applicationId == noteGlobalSendApplicationId
      ? 'GlobalSend'
      : applicationId;
}

enum NoteFileDeliveryStage {
  queued,
  received,
  saved,
  applied,
  cancelled,
  recovery,
}

class NoteFileTransfer {
  const NoteFileTransfer({
    required this.requestId,
    required this.recipient,
    required this.stage,
    this.fileCount = 1,
    this.activity,
  });
  final String requestId;
  final NoteFileRecipient recipient;
  final NoteFileDeliveryStage stage;
  // A live observation, never used as a durable receipt or retry permission.
  final String? activity;
  final int fileCount;
  bool get canCancel =>
      stage == NoteFileDeliveryStage.queued ||
      stage == NoteFileDeliveryStage.received;
}

/// Export bytes are not a sync projection. The SDK admits the stable file and
/// owns its original request, exact recipient, custody and network retry.
abstract interface class NoteFileDeliveryController {
  bool get supportsFileDelivery;
  Future<List<NoteFileRecipient>> fileRecipients();
  Future<List<NoteFileTransfer>> fileTransfers();
  Future<NoteFileTransfer?> fileTransfer(String requestId);
  Future<NoteFileTransfer> sendFile({
    required String requestId,
    required NoteFileRecipient recipient,
    required Uint8List bytes,
    required String filename,
    required String mimeType,
  });
  Future<void> cancelFileTransfer(String requestId);
}
