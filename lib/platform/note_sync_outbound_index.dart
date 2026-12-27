import 'native_sync_sdk.dart';

/// Session-local view of the append-only outbox. Acceptance rows keep their
/// sequence; later events can only advance nonterminal targets.
class NoteSyncOutboundIndex {
  NoteSyncOutboundIndex(this.store);

  final NativeBatchStore store;
  final _plans = <String, NativeDispatchPlan>{};
  int _sequence = 0;
  List<NativeOutboundRecoveryEntry> _entries = const [];
  List<NativeOutboundRecoveryEntry>? _pendingEntries;

  NativeDispatchPlan? plan(String batchId) {
    final cached = _plans[batchId];
    if(cached!=null) return cached;
    final plan=store.dispatchPlan(batchId);
    if(plan!=null && !plan.deviceDefault) _plans[batchId]=plan;
    return plan;
  }

  List<NativeOutboundRecoveryEntry> get all {
    final through = store.metadataSequence;
    if (_sequence == through) return _entries;
    // A new receipt must not evict every large notebook from the native
    // metadata cache. Refresh outstanding acceptances at their exact cursors,
    // then read the new tail. Publish neither half if a native call fails.
    final rows = <NativeOutboundRecoveryEntry>[];
    for (final entry in _entries) {
      if (!_pending(entry)) {
        rows.add(entry);
        continue;
      }
      final refreshed = store
          .recoveryOutbound(
            afterSequence: entry.sequence - 1,
            throughSequence: entry.sequence,
            scanLimit: 1,
            pendingOnly: false,
          )
          .entries
          .single;
      if (refreshed.batchId != entry.batchId) {
        throw StateError('出站批次与原记录不符');
      }
      rows.add(refreshed);
    }
    var after = _sequence;
    while (after < through) {
      final page = store.recoveryOutbound(
        afterSequence: after,
        throughSequence: through,
        scanLimit: 256,
        pendingOnly: false,
      );
      rows.addAll(page.entries);
      if (!page.hasMore) break;
      after = page.nextSequence;
    }
    _entries = List.unmodifiable(rows);
    _pendingEntries = null;
    _sequence = through;
    return _entries;
  }

  static bool _pending(NativeOutboundRecoveryEntry entry) => entry.targets.any(
    (t) => !t.cancelled && t.stage != NativeBatchStage.applied,
  );

  Iterable<NativeOutboundRecoveryEntry> get pending {
    final entries = all;
    return _pendingEntries ??= List.unmodifiable(entries.where(_pending));
  }

}
