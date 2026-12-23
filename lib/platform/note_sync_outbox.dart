import 'dart:convert';
import 'dart:io';

import '../core/models.dart' show newId;
import '../data/key_value_store.dart' show contentDigest;
import '../data/library_models.dart' show encodeJson, decodeJsonMap;
import '../data/library_sync_message.dart';
import 'native_sync_sdk.dart';
import 'note_sync_business.dart';
import 'note_sync_content_holds.dart';

typedef _PendingDelivery = (
  NativeOutboundRecoveryEntry,
  NativeDispatchPlan,
  List<NativeDispatchTarget>,
);

class NoteSyncSubmission {
  const NoteSyncSubmission(this.message, this.batchId, this.attachmentCount);
  final NoteLibrarySyncMessage message;
  final String? batchId;
  final int attachmentCount;
  bool get noChanges => batchId == null;
}

/// Local SDK custody on the serial SDK executor. The caller prepares the
/// library on its existing business owner and keeps its short epoch pin until
/// this returns. There are no network calls or business-owner RPCs here.
class NoteSyncOutbox {
  NoteSyncOutbox({
    required this.sdk,
    required this.store,
    required this.stagingDirectory,
    this.receivedFrom,
  });
  final GlobalSendNative sdk;
  final NativeBatchStore store;
  final Directory stagingDirectory;
  final Iterable<String> Function(NativeDispatchTarget target)? receivedFrom;

  Future<NoteSyncSubmission> submit(
    NoteLibraryPreparedOutgoing prepared,
    NativeDispatchPlan plan, {
    Future<void> Function(String batchId, int totalBytes)? beforeAdmission,
  }) async {
    if (plan.targets.isEmpty) throw StateError('请先选择同步目标');
    final protection = sdk.supportsContentHolds
        ? NoteSyncContentHolds(store)
        : null;
    final heads = prepared.headContentIds;
    protection?.heads({prepared.businessEpoch: heads});
    final (proofs, pending) = _deliveryHistory(plan);
    // A new recipient can need a full snapshot even if the other recipients
    // already have every head. Do not put those recipients back in the queue.
    final needed = plan.targets
        .where((target) => !proofs[target]!.containsAll(heads.values))
        .toList();
    if (needed.isEmpty) {
      return NoteSyncSubmission(
        NoteLibrarySyncMessage(transactions: const []),
        null,
        0,
      );
    }
    if (needed.length != plan.targets.length) plan = _subset(plan, needed);
    final metadata = prepared.revisionMetadata;
    Set<String> sharedProofs(Iterable<NativeDispatchTarget> targets) =>
        targets.map((t) => proofs[t]!).reduce((a, b) => a.intersection(b));

    NoteLibrarySyncMessage messageFor(Set<String> known) => prepared.message(
      targetHasVersion: (object, version) => metadata.entries.any(
        (entry) =>
            known.contains(entry.key) &&
            entry.value.objectId == object &&
            sdk.compare(entry.value.version, version) ==
                NativeCausalOrder.equal,
      ),
    );

    final known = sharedProofs(needed);
    final message = messageFor(known);
    if (message.transactions.isEmpty) {
      return NoteSyncSubmission(message, null, 0);
    }
    final payload = message.encode();
    final encoded = base64Encode(payload);
    final originalBatchId = await _batchId(encoded, plan);
    var batchId = originalBatchId;
    var retry = 0;
    while (true) {
      final original = store.dispatchPlan(batchId);
      if (original == null) break;
      final cancelled = original.targets
          .where(
            (target) =>
                store.progress(batchId, target.deviceId)?.cancelled == true,
          )
          .toList();
      if (cancelled.isEmpty) {
        // The SDK already owns this exact payload and route. A cold automatic
        // publish only needs to wake that task, not stage every attachment again.
        if (beforeAdmission == null) {
          for (final (batch, _, _) in pending) {
            if (batch.batchId == batchId) {
              return NoteSyncSubmission(message, batchId, batch.attachmentCount);
            }
          }
        }
        break;
      }
      if (cancelled.length < original.targets.length) {
        // A new attempt belongs only to explicitly reselected, cancelled
        // routes. Never resubmit the other targets of the accepted batch.
        return submit(
          prepared,
          _subset(
            plan,
            plan.targets
                .where(
                  (desired) =>
                      cancelled.any((target) => _sameTarget(target, desired)),
                )
                .toList(),
          ),
          beforeAdmission: beforeAdmission,
        );
      }
      // Cancelled SDK IDs stay cancelled. Reuse the first non-cancelled retry
      // ID on replay or restart, rather than reviving an old batch.
      batchId = '$originalBatchId:r${++retry}';
    }

    // Reconstruct the original task ID, not just the new recipients' payload:
    // the earlier group could use a delta while a new device needs a snapshot.
    // Only original receipts can authorize a delta. Pending work is never proof.
    if (pending.isNotEmpty && store.dispatchPlan(batchId) == null) {
      final remaining = needed.toSet();
      final ids = {jsonEncode(_route(plan)): originalBatchId};
      for (final (batch, previous, recipients) in pending) {
        if (!recipients.any(remaining.contains)) continue;
        final route = jsonEncode(_route(previous));
        if (!ids.containsKey(route)) {
          final peers = proofs.keys.where(
            (target) => previous.targets.any((t) => _sameTarget(t, target)),
          );
          final priorKnown = peers.length == previous.targets.length
              ? sharedProofs(peers)
              : const <String>{};
          final same =
              priorKnown.length == known.length &&
              priorKnown.containsAll(known);
          if (same && batch.payloadBytes != payload.length) continue;
          final body = same
              ? encoded
              : base64Encode(messageFor(priorKnown).encode());
          ids[route] = await _batchId(body, previous);
        }
        final id = ids[route]!;
        if (batch.batchId == id || batch.batchId.startsWith('$id:r')) {
          remaining.removeAll(recipients);
        }
      }
      if (remaining.isEmpty) return NoteSyncSubmission(message, null, 0);
      if (remaining.length != needed.length) {
        return submit(
          prepared,
          _subset(plan, remaining.toList()),
          beforeAdmission: beforeAdmission,
        );
      }
    }
    protection?.ensure(NoteSyncContentHolds.taskOwner(batchId), metadata.keys);
    await stagingDirectory.create(recursive: true);
    final files = <File>[], attachments = <NativeBatchAttachment>[];
    var canRelease = true;
    try {
      for (final entry in prepared.attachments(message).entries) {
        final file = File(
          '${stagingDirectory.path}/${newId('attachment-stage')}',
        );
        files.add(file);
        await file.writeAsBytes(entry.value, flush: true);
        attachments.add(
          NativeBatchAttachment(
            attachmentId: entry.key,
            absolutePath: file.absolute.path,
            byteLength: entry.value.length,
          ),
        );
      }
      if (beforeAdmission != null) {
        await beforeAdmission(
          batchId,
          payload.length +
              attachments.fold<int>(0, (sum, a) => sum + a.byteLength),
        );
      }
      canRelease = false;
      try {
        store.submitDispatched(
          batchId: batchId,
          payload: payload,
          targets: plan.targets.map((target) => target.deviceId).toList(),
          plan: plan,
          revisions: metadata.values.toList(),
          attachments: attachments,
          expectedSequence: store.metadataSequence,
        );
        canRelease = true;
      } on GlobalSendNativeException catch (error) {
        if (error.callStatus != NativeCallStatus.recoveryRequired) {
          canRelease = true;
          rethrow;
        }
        // A thrown reconciliation leaves the original ID and staging files
        // intact. A definite false means custody was not accepted.
        final accepted = store.reconcile(batchId);
        canRelease = true;
        if (!accepted) rethrow;
      }
      return NoteSyncSubmission(message, batchId, attachments.length);
    } finally {
      if (canRelease) {
        for (final file in files) {
          if (await file.exists()) await file.delete();
        }
      }
    }
  }

  static bool _sameTarget(NativeDispatchTarget a, NativeDispatchTarget b) =>
      a.deviceId == b.deviceId &&
      a.applicationId == b.applicationId &&
      a.installationId == b.installationId &&
      a.spaceId == b.spaceId;

  static NativeDispatchPlan _subset(
    NativeDispatchPlan plan,
    List<NativeDispatchTarget> targets,
  ) => NativeDispatchPlan(
    instanceId: plan.instanceId,
    groupId: plan.groupId,
    service: plan.service,
    targets: targets,
  );

  static List<Object> _route(NativeDispatchPlan plan) => [
    plan.instanceId,
    plan.groupId,
    for (final t in plan.targets)
      [t.deviceId, t.applicationId, t.installationId, t.spaceId],
  ];

  static Future<String> _batchId(
    String encoded,
    NativeDispatchPlan plan,
  ) async =>
      'note-library:${await contentDigest(encodeJson([encoded, _route(plan)]))}';

  (Map<NativeDispatchTarget, Set<String>>, List<_PendingDelivery>)
  _deliveryHistory(NativeDispatchPlan plan) {
    final pending = <_PendingDelivery>[];
    final perTarget = {
      for (final target in plan.targets)
        target: <String>{...?receivedFrom?.call(target)},
    };
    final through = store.metadataSequence;
    var after = 0;
    while (true) {
      final page = store.recoveryOutbound(
        afterSequence: after,
        throughSequence: through,
        scanLimit: 256,
        pendingOnly: false,
      );
      for (final batch in page.entries) {
        final original = store.dispatchPlan(batch.batchId);
        if (original == null ||
            original.service != 'syncBatch' ||
            original.instanceId != plan.instanceId ||
            original.groupId != plan.groupId) {
          continue;
        }
        final recipients = <NativeDispatchTarget>[];
        for (final desired in plan.targets) {
          if (!original.targets.any((t) => _sameTarget(t, desired))) continue;
          if (batch.batchId.startsWith('note-library:') &&
              batch.targets.any(
                (t) =>
                    t.deviceId == desired.deviceId &&
                    !t.cancelled &&
                    t.stage != NativeBatchStage.applied,
              )) {
            recipients.add(desired);
            continue;
          }
          final receipt = store.applicationReceipt(
            batch.batchId,
            desired.deviceId,
          );
          if (receipt == null) continue;
          final proof = decodeJsonMap(receipt);
          if (proof['format'] == 'dongrannote.library-applied' ||
              proof['format'] == 'dongrannote.applied') {
            perTarget[desired]!.addAll(
              (proof['revisionContentIds'] as List).cast<String>(),
            );
          }
        }
        if (recipients.isNotEmpty) pending.add((batch, original, recipients));
      }
      if (!page.hasMore) break;
      after = page.nextSequence;
    }
    return (perTarget, pending);
  }
}
