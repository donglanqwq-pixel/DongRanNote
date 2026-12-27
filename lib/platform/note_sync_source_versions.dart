import '../data/library_models.dart' show decodeJsonMap;
import '../data/note_sync_commit.dart';
import 'native_sync_sdk.dart';
import 'note_sync_business_port.dart';

/// An authenticated sender already has the revisions it sent. Keep this
/// separate from the versions the receiver selected or created while merging.
class NoteSyncSourceVersions {
  NoteSyncSourceVersions({
    required this.instanceId,
    required this.groupId,
    required this.spaceId,
  });

  final String instanceId, groupId, spaceId;
  final _known = <(String, String, String), Set<String>>{};
  String? _epoch;

  // Replacing a library invalidates all knowledge from the previous one.
  void useEpoch(String epoch) {
    if (_epoch == epoch) return;
    _known.clear();
    _epoch = epoch;
  }

  Iterable<String> forTarget(NativeDispatchTarget target) {
    if (target.spaceId != spaceId) return const [];
    return _known[(
          target.deviceId,
          target.applicationId,
          target.installationId,
        )] ??
        const [];
  }

  bool _inGroup(NativeInboundBatchSource source) =>
      source.instanceId == instanceId && source.groupId == groupId;

  void remember(
    NativeInboundBatchSource source,
    NoteSyncCommitReceipt receipt,
  ) {
    final key = receipt.key;
    if (!_inGroup(source) ||
        key.spaceId != spaceId ||
        key.sourceReplicaId != source.replicaId ||
        key.batchId != source.batchId ||
        (_epoch != null && key.businessEpoch != _epoch)) {
      return;
    }
    final ids = <String>[];
    try {
      final proof = decodeJsonMap(receipt.receipt);
      if (proof['format'] != 'dongrannote.library-applied' ||
          proof['sourceDeviceId'] != source.deviceId) {
        return;
      }
      for (final transaction in proof['transactions'] as List) {
        for (final object in (transaction as Map)['objects'] as List) {
          ids.add((object as Map)['remoteContentId'] as String);
        }
      }
    } on FormatException {
      // An unreadable proof cannot suppress an outgoing revision.
      return;
    } on TypeError {
      return;
    }
    _epoch ??= key.businessEpoch;
    final peer = (source.deviceId, source.applicationId, source.installationId);
    _known.putIfAbsent(peer, () => <String>{}).addAll(ids);
  }

  // The SDK records a source once, at first durable receipt. Keep only
  // installation identities for subsequent grant refreshes, never bodies or
  // a presumption that an earlier sender is still reachable.
  final _senders = <(String, String, String)>{};
  int _through = 0;

  void _recordSenders(List<NativeInboundBatchSource> page) {
    for (final source in page.where(_inGroup)) {
      _senders.add((
        source.deviceId,
        source.applicationId,
        source.installationId,
      ));
    }
  }

  Iterable<(String, String, String)> senders(
    int through,
    Iterable<List<NativeInboundBatchSource>> Function(int after) readPages,
  ) {
    if (_through < through) {
      for (final page in readPages(_through)) {
        _recordSenders(page);
      }
      // Advance only after the entire bounded scan succeeded.
      _through = through;
    }
    return _senders;
  }

  /// First publication can precede listener recovery, including when there
  /// is no network. Join the original SDK sources with local commit receipts
  /// at session startup. A repository read under the outgoing epoch pin can
  /// deadlock against a full-library restore waiting for that pin.
  Future<void> restore(
    NoteSyncBusinessClient client,
    Iterable<List<NativeInboundBatchSource>> pages, {
    required int throughSequence,
  }) async {
    final epoch = await client.currentEpoch();
    useEpoch(epoch);
    for (final page in pages) {
      _recordSenders(page);
      final sources = {
        for (final source in page)
          if (_inGroup(source)) (source.replicaId, source.batchId): source,
      };
      if (sources.isEmpty) continue;
      final receipts = await client.sourceReceipts(
        epoch,
        sources.keys.toList(),
      );
      for (final receipt in receipts) {
        final source =
            sources[(receipt.key.sourceReplicaId, receipt.key.batchId)];
        if (source != null) remember(source, receipt);
      }
    }
    if (throughSequence > _through) _through = throughSequence;
  }
}

Iterable<List<NativeInboundBatchSource>> noteSyncSourcePages(
  NativeBatchStore store,
  int through, {
  int after = 0,
}) sync* {
  while (true) {
    final page = store.recoveryInbound(
      afterSequence: after,
      throughSequence: through,
      scanLimit: 128,
    );
    yield [
      for (final batch in page.entries)
        ?store.inboundSource(
          sourceReplicaId: batch.sourceReplicaId,
          batchId: batch.batchId,
        ),
    ];
    if (!page.hasMore) break;
    after = page.nextSequence;
  }
}
