import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../core/models.dart' show newId;
import 'native_sync_sdk.dart';
import 'note_file_delivery.dart';
import 'note_sync_outbound_index.dart';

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
    final source = File('${stagingDirectory.path}/${newId('export-stage')}');
    var canRelease = true;
    // This runs on the store isolate, never Flutter's UI isolate. Keep a
    // short export in one turn instead of queuing each file operation behind
    // another listener or publication. Large documents still yield during I/O.
    final small = bytes.length <= 128 * 1024;
    try {
      if (small) {
        stagingDirectory.createSync(recursive: true);
        source.writeAsBytesSync(bytes, flush: true);
      } else {
        await stagingDirectory.create(recursive: true);
        await source.writeAsBytes(bytes, flush: true);
      }
      void enqueue() => store.submitFiles(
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
      canRelease = false;
      try {
        enqueue();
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
      if (canRelease) {
        try {
          if (small) {
            source.deleteSync();
          } else {
            await source.delete();
          }
        } on FileSystemException {
          // A staging cleanup error must not suppress a durable admission
          // or replace the original file error.
        }
      }
    }
  }
}

/// Project only the authenticated original target and durable SDK progress.
/// saved:v1 is the ordinary receiver's opaque byte proof, not a JSON payload.
NoteFileTransfer? noteFileTransferSnapshot(
  NativeBatchStore store,
  String requestId, {
  int fileCount = 1,
  Map<String, NoteFileRecipient> labels = const {},
}) {
  final plan = store.dispatchPlan(requestId);
  if (plan == null || plan.service != 'fileTransfer' || plan.targets.isEmpty) {
    return null;
  }
  final target = plan.targets.single;
  final progress = store.progress(requestId, target.deviceId);
  if (progress == null) return null;
  // Only the terminal SDK stage has an application receipt.
  final stage = switch (progress.stage) {
    NativeBatchStage.applied => _appliedStage(
      store.applicationReceipt(requestId, target.deviceId),
    ),
    _ when progress.cancelled => NoteFileDeliveryStage.cancelled,
    NativeBatchStage.queued => NoteFileDeliveryStage.queued,
    NativeBatchStage.received => NoteFileDeliveryStage.received,
  };
  final key =
      '${target.deviceId}/${target.applicationId}/${target.installationId}';
  return NoteFileTransfer(
    requestId: requestId,
    fileCount: fileCount,
    stage: stage,
    activity: stage == NoteFileDeliveryStage.queued ||
            stage == NoteFileDeliveryStage.received
        ? _pendingActivity(store, requestId, target.deviceId)
        : null,
    recipient:
        labels[key] ??
        NoteFileRecipient(
          deviceId: target.deviceId,
          name: target.deviceId,
          platform: '',
          applicationId: target.applicationId,
          installationId: target.installationId,
        ),
  );
}

String? _pendingActivity(NativeBatchStore store, String id, String device) {
  // A missing observation must not undo the durable admission above.
  try {
    final evidence = store.dispatchEvidence(id, device);
    return switch (evidence?.activity) {
      NativeDispatchActivity.authorization => '等待接收端授权',
      NativeDispatchActivity.recovery => '等待恢复',
      NativeDispatchActivity.dispatching => '正在发送',
      NativeDispatchActivity.awaitingApplication => '对方已接收，等待保存回执',
      NativeDispatchActivity.awaitingAttachments => '等待对方取件',
      NativeDispatchActivity.paused => '已暂停',
      NativeDispatchActivity.retrying =>
        evidence?.lastAttempt?.attachmentUnreachable == true
            ? '对方取件失败，等待重试' : '连接未完成，等待重试',
      NativeDispatchActivity.directOnly => '等待直连',
      NativeDispatchActivity.relayOffer => '等待中继批准',
      NativeDispatchActivity.relayCapacity => '中继容量不足',
      NativeDispatchActivity.relayRegistered => '中继已接收，等待取件',
      NativeDispatchActivity.conflict => '等待处理冲突',
      _ => null,
    };
  } on GlobalSendNativeException {
    return null;
  }
}

NoteFileDeliveryStage _appliedStage(Uint8List? receipt) {
  final saved =
      receipt != null &&
      utf8.decode(receipt, allowMalformed: true) == 'saved:v1';
  return saved ? NoteFileDeliveryStage.saved : NoteFileDeliveryStage.applied;
}

List<NoteFileTransfer> noteFileTransferSnapshots(
  NativeBatchStore store, {
  Map<String, NoteFileRecipient> labels = const {},
  NoteSyncOutboundIndex? index,
}) {
  final active = <NoteFileTransfer>[], completed = <NoteFileTransfer>[];
  for (final original in (index ?? NoteSyncOutboundIndex(store)).all.reversed) {
    if (!original.batchId.startsWith('note-export_')) continue;
    // Recovery metadata can rule out old terminal rows, but cannot prove a
    // file was saved. Keep reading every potentially active original request.
    if (completed.length == 20 &&
        original.targets.isNotEmpty &&
        original.targets.every(
          (target) =>
              target.cancelled || target.stage == NativeBatchStage.applied,
        )) {
      continue;
    }
    final value = noteFileTransferSnapshot(
      store,
      original.batchId,
      fileCount: original.attachmentCount,
      labels: labels,
    );
    if (value == null) continue;
    if (value.canCancel) {
      active.add(value);
    } else if (completed.length < 20) {
      completed.add(value);
    }
  }
  return [...active, ...completed];
}
