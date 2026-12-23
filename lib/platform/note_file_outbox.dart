import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../core/models.dart' show newId;
import 'native_sync_sdk.dart';

/// Local file custody only. Both services use the original provider store and
/// native dispatcher; export bytes never enter a Note business transaction.
class NoteFileOutbox {
  const NoteFileOutbox({required this.store, required this.stagingDirectory});
  final NativeBatchStore store;
  final Directory stagingDirectory;

  /// false means the original admission is still uncertain, not that a new
  /// request should be created. Keep its source until SDK reconciliation.
  Future<bool> submit({
    required String requestId,
    required Uint8List bytes,
    required String filename,
    required String mimeType,
    required NativeDispatchPlan plan,
  }) async {
    if (!requestId.startsWith('note-export_') ||
        plan.service != 'fileTransfer') {
      throw const FormatException('普通文件发送参数无效');
    }
    await stagingDirectory.create(recursive: true);
    final source = File('${stagingDirectory.path}/${newId('export-stage')}');
    var canRelease = true;
    try {
      await source.writeAsBytes(bytes, flush: true);
      canRelease = false;
      try {
        store.submitFiles(
          requestId: requestId,
          files: [
            NativeFileSource(
              fileId: 'export',
              displayName: filename,
              mediaType: mimeType,
              absolutePath: source.absolute.path,
              byteLength: bytes.length,
            ),
          ],
          plan: plan,
          expectedSequence: store.fileSequence,
        );
        canRelease = true;
        return true;
      } on GlobalSendNativeException catch (error) {
        if (error.callStatus != NativeCallStatus.recoveryRequired) {
          canRelease = true;
          rethrow;
        }
        try {
          final accepted = store.reconcile(requestId);
          canRelease = true;
          if (!accepted) throw StateError('该文件尚未接纳，可使用原请求重试');
          return true;
        } on GlobalSendNativeException catch (pending) {
          if (pending.callStatus == NativeCallStatus.recoveryRequired) {
            return false;
          }
          rethrow;
        }
      }
    } finally {
      if (canRelease && await source.exists()) await source.delete();
    }
  }
}

/// Project only the authenticated original target and durable SDK progress.
/// saved:v1 is the ordinary receiver's opaque byte proof, not a JSON payload.
Map<String, dynamic>? noteFileTransferSnapshot(
  NativeBatchStore store,
  String requestId, {
  int fileCount = 1,
  Map<String, Map<String, String>> labels = const {},
}) {
  final plan = store.dispatchPlan(requestId);
  if (plan == null || plan.service != 'fileTransfer' || plan.targets.isEmpty) {
    return null;
  }
  final target = plan.targets.single;
  final progress = store.progress(requestId, target.deviceId);
  if (progress == null) return null;
  final receipt = store.applicationReceipt(requestId, target.deviceId);
  final stage = progress.stage == NativeBatchStage.applied
      ? (receipt != null &&
                utf8.decode(receipt, allowMalformed: true) == 'saved:v1'
            ? 'saved'
            : 'applied')
      : progress.cancelled
      ? 'cancelled'
      : progress.stage.name;
  final key =
      '${target.deviceId}/${target.applicationId}/${target.installationId}';
  return {
    'requestId': requestId,
    'fileCount': fileCount,
    'stage': stage,
    'recipient': {
      ...?labels[key],
      'deviceId': target.deviceId,
      'applicationId': target.applicationId,
      'installationId': target.installationId,
    },
  };
}

List<Map<String, dynamic>> noteFileTransferSnapshots(
  NativeBatchStore store, {
  Map<String, Map<String, String>> labels = const {},
}) {
  final active = <Map<String, dynamic>>[], completed = <Map<String, dynamic>>[];
  final through = store.metadataSequence;
  var after = 0;
  while (true) {
    final page = store.recoveryOutbound(
      afterSequence: after,
      throughSequence: through,
      scanLimit: 256,
      pendingOnly: false,
    );
    for (final original in page.entries) {
      if (!original.batchId.startsWith('note-export_')) continue;
      final value = noteFileTransferSnapshot(
        store,
        original.batchId,
        fileCount: original.attachmentCount,
        labels: labels,
      );
      if (value == null) continue;
      if (value['stage'] == 'queued' || value['stage'] == 'received') {
        active.add(value);
      } else {
        completed.add(value);
        if (completed.length > 20) completed.removeAt(0);
      }
    }
    if (!page.hasMore) break;
    after = page.nextSequence;
  }
  return [...active.reversed, ...completed.reversed];
}
