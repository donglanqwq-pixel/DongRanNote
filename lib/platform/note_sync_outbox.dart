import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show compute;

import '../core/models.dart' show newId;
import '../data/library_models.dart' show decodeJsonMap;
import '../data/library_sync_message.dart';
import 'native_sync_sdk.dart';
import 'note_sync_business.dart';
import 'note_sync_content_holds.dart';
import 'note_sync_outbound_index.dart';

typedef _PendingDelivery = (
  NativeOutboundRecoveryEntry,
  NativeDispatchPlan,
  List<NativeDispatchTarget>,
);

// Preserve the original JSON bytes without materializing a payload-sized
// base64 string, JSON string and UTF-8 buffer. Full chunks are divisible by
// three, so only the last chunk can contain base64 padding.
String _batchDigest((Uint8List, List<Object>) input) {
  final (payload, route) = input;
  late Digest digest;
  final sink = sha256.startChunkedConversion(
    ChunkedConversionSink<Digest>.withCallback((values) {
      digest = values.single;
    }),
  );
  sink.add(const [91, 34]); // ["
  const chunkBytes = 48 * 1024;
  for (var offset = 0; offset < payload.length; offset += chunkBytes) {
    final end = (offset + chunkBytes).clamp(0, payload.length);
    sink.add(
      utf8.encode(base64Encode(Uint8List.sublistView(payload, offset, end))),
    );
  }
  sink.add(utf8.encode('",${jsonEncode(route)}]'));
  sink.close();
  return digest.toString();
}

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
    this.onPending,
    NoteSyncOutboundIndex? index,
  }) : _index = index ?? NoteSyncOutboundIndex(store);
  final NoteSyncOutboundIndex _index;
  final GlobalSendNative sdk;
  final NativeBatchStore store;
  final Directory stagingDirectory;
  final Iterable<String> Function(NativeDispatchTarget target)? receivedFrom;
  // A manual iOS send can extend execution for an already accepted task.
  // Keep the original batch and targets, without staging or admitting again.
  final Future<void> Function(String, List<NativeDispatchTarget>)? onPending;

  /// Preserve an existing combined delivery across an upgrade. A content hold
  /// is only a hint to try the original whole-library submission: [submit]
  /// still checks the actual payload, route, cancellation and receipts.
  Future<List<NoteLibraryPreparedOutgoing>> deliveryParts(
    NoteLibraryPreparedOutgoing prepared,
    NativeDispatchPlan plan,
  ) async {
    final parts = prepared.deliveryParts();
    if (parts.length == 1 || !sdk.supportsContentHolds) return parts;
    final heads = prepared.headContentIds.values;
    for (final batch in _index.pending) {
      final route = _index.plan(batch.batchId);
      if (route == null ||
          route.service != 'syncBatch' ||
          route.instanceId != plan.instanceId ||
          route.groupId != plan.groupId ||
          !route.targets.any(
            (old) => plan.targets.any((target) => _sameTarget(old, target)),
          )) {
        continue;
      }
      final held = store.contentHold(
        NoteSyncContentHolds.taskOwner(batch.batchId),
      );
      final contents = held.contentIds.toSet();
      if (contents.containsAll(heads)) return [prepared];
      if (_index.hasTransactions(batch.batchId, prepared.businessEpoch) ||
          contents.length < heads.length) {
        continue;
      }
      final prior = await prepared.priorSnapshot(contents);
      if (prior == null) continue;
      final bytes = prior.encode();
      if (bytes.length != batch.payloadBytes) continue;
      final id = await _batchId(bytes, route);
      if (batch.batchId == id || batch.batchId.startsWith('$id:r')) {
        _index.rememberTransactions(
          batch.batchId,
          prepared.businessEpoch,
          prior.transactions.map((t) => t.id),
        );
      }
    }
    return parts;
  }

  /// Plan each installation from its own confirmed revisions. Keep the full
  /// history while admitting subsets so pre-upgrade combined tasks still match
  /// their original payload and route after a cold reopen.
  Stream<NoteSyncSubmission> submitByInstallation(
    NoteLibraryPreparedOutgoing prepared,
    NativeDispatchPlan plan, {
    Future<void> Function(
      String batchId,
      int totalBytes,
      List<NativeDispatchTarget> targets,
    )?
    beforeAdmission,
  }) async* {
    if (plan.targets.isEmpty) throw StateError('请先选择同步目标');
    final history = _deliveryHistory(plan, prepared.headContentIds.values);
    final metadata = prepared.revisionMetadata;
    final groups = <String, List<NativeDispatchTarget>>{};
    for (final target in plan.targets) {
      // Only revisions present in the source can affect snapshot/delta choice.
      // Other historical receipts must not split otherwise identical baselines.
      final known = history.$1[target]!.where(metadata.containsKey).toList()
        ..sort();
      groups.putIfAbsent(jsonEncode(known), () => []).add(target);
    }
    for (final targets in groups.values) {
      yield await _submit(
        prepared,
        _subset(plan, targets),
        history: history,
        beforeAdmission: beforeAdmission,
        independent: true,
      );
    }
  }

  Future<NoteSyncSubmission> submit(
    NoteLibraryPreparedOutgoing prepared,
    NativeDispatchPlan plan, {
    Future<void> Function(String batchId, int totalBytes)? beforeAdmission,
  }) async {
    return _submit(
      prepared,
      plan,
      beforeAdmission: beforeAdmission == null
          ? null
          : (id, bytes, targets) => beforeAdmission(id, bytes),
    );
  }

  Future<NoteSyncSubmission> _submit(
    NoteLibraryPreparedOutgoing prepared,
    NativeDispatchPlan plan, {
    Future<void> Function(String, int, List<NativeDispatchTarget>)?
    beforeAdmission,
    (Map<NativeDispatchTarget, Set<String>>, List<_PendingDelivery>)? history,
    bool independent = false,
  }) async {
    if (plan.targets.isEmpty) throw StateError('请先选择同步目标');
    final protection = sdk.supportsContentHolds
        ? NoteSyncContentHolds(store)
        : null;
    final heads = prepared.headContentIds;
    protection?.heads({prepared.businessEpoch: heads});
    final (proofs, pending) = history ?? _deliveryHistory(plan, heads.values);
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
    // Skip encoding a standalone transaction already queued for all these
    // installations. Never remove individual objects or infer a delta base.
    if (message.transactions.length == 1 &&
        (beforeAdmission == null || independent)) {
      final transaction = message.transactions.single.id;
      final missing = needed.toSet();
      for (final (batch, route, recipients) in pending) {
        if (recipients.any(missing.contains) &&
            _index.containsTransaction(
              batch.batchId,
              prepared.businessEpoch,
              transaction,
            )) {
          if (onPending != null) {
            await onPending!(batch.batchId, route.targets);
          }
          missing.removeAll(recipients);
          if (missing.isEmpty) {
            return NoteSyncSubmission(message, null, 0);
          }
        }
      }
      if (missing.length != needed.length) {
        return _submit(
          prepared,
          _subset(plan, missing.toList()),
          history: history,
          independent: independent,
          beforeAdmission: beforeAdmission,
        );
      }
    }
    void remember(String id) {
      _index.rememberTransactions(
        id,
        prepared.businessEpoch,
        message.transactions.map((t) => t.id),
      );
    }

    final payload = message.encode();
    final originalBatchId = await _batchId(payload, plan);
    var batchId = originalBatchId;
    var retry = 0;
    while (true) {
      final original = _index.plan(batchId);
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
        if (beforeAdmission == null || independent) {
          for (final (batch, _, _) in pending) {
            if (batch.batchId == batchId) {
              if (onPending != null) {
                await onPending!(batchId, original.targets);
              }
              remember(batchId);
              return NoteSyncSubmission(
                message,
                batchId,
                batch.attachmentCount,
              );
            }
          }
        }
        break;
      }
      if (cancelled.length < original.targets.length) {
        // A new attempt belongs only to explicitly reselected, cancelled
        // routes. Never resubmit the other targets of the accepted batch.
        return _submit(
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
          history: history,
          independent: independent,
        );
      }
      // Cancelled SDK IDs stay cancelled. Reuse the first non-cancelled retry
      // ID on replay or restart, rather than reviving an old batch.
      batchId = '$originalBatchId:r${++retry}';
    }

    // Reconstruct the original task ID, not just the new recipients' payload:
    // the earlier group could use a delta while a new device needs a snapshot.
    // Only original receipts can authorize a delta. Pending work is never proof.
    if (pending.isNotEmpty && _index.plan(batchId) == null) {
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
          final body = same ? payload : messageFor(priorKnown).encode();
          ids[route] = await _batchId(body, previous);
        }
        final id = ids[route]!;
        if (batch.batchId == id || batch.batchId.startsWith('$id:r')) {
          if (onPending != null) {
            await onPending!(batch.batchId, previous.targets);
          }
          remaining.removeAll(recipients);
        }
      }
      if (remaining.isEmpty) return NoteSyncSubmission(message, null, 0);
      if (remaining.length != needed.length) {
        return _submit(
          prepared,
          _subset(plan, remaining.toList()),
          beforeAdmission: beforeAdmission,
          history: history,
          independent: independent,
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
          List.unmodifiable(plan.targets),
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
      remember(batchId);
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
    Uint8List payload,
    NativeDispatchPlan plan,
  ) async =>
      'note-library:${await compute(_batchDigest, (payload, _route(plan)), debugLabel: 'notes.sync.batch-id')}';

  (Map<NativeDispatchTarget, Set<String>>, List<_PendingDelivery>)
  _deliveryHistory(NativeDispatchPlan plan, Iterable<String> heads) {
    final pending = <_PendingDelivery>[];
    final perTarget = {
      for (final target in plan.targets)
        target: <String>{...?receivedFrom?.call(target)},
    };
    // Stop only when ALL destinations have every current revision. Otherwise
    // reconstructing a pending multi-device route can need older parent IDs.
    final missing = {
      for (final target in plan.targets)
        target: heads.toSet()..removeAll(perTarget[target]!),
    };
    for (final batch in _index.all.reversed) {
      if (missing.values.every((ids) => ids.isEmpty)) break;
      final original = _index.plan(batch.batchId);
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
        final ids = _acknowledgedRevisions(receipt);
        perTarget[desired]!.addAll(ids);
        missing[desired]!.removeAll(ids);
      }
      if (recipients.isNotEmpty) pending.add((batch, original, recipients));
    }
    return (perTarget, pending.reversed.toList());
  }

  // Old or unreadable business receipts are not proof. Send the snapshot
  // rather than blocking unrelated notes or guessing a delta baseline.
  static Iterable<String> _acknowledgedRevisions(Uint8List receipt) {
    try {
      final proof = decodeJsonMap(receipt);
      final ids = proof['revisionContentIds'];
      if ((proof['format'] == 'dongrannote.library-applied' ||
              proof['format'] == 'dongrannote.applied') &&
          ids is List &&
          ids.every((id) => id is String)) {
        return ids.cast<String>();
      }
    } on FormatException {
      return const [];
    } on TypeError {
      return const [];
    }
    return const [];
  }
}
