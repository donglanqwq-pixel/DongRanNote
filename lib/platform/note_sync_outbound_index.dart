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

  // A transaction ID binds all its current revision IDs, including any
  // structurally related objects. This is not evidence of remote application.
  final _transactions = <String, (String, Set<String>)>{};

  void rememberTransactions(
    String batchId,
    String epoch,
    Iterable<String> ids,
  ) {
    _transactions[batchId] = (epoch, ids.toSet());
  }

  bool hasTransactions(String batchId, String epoch) =>
      _transactions[batchId]?.$1 == epoch;

  bool containsTransaction(String batchId, String epoch, String id) {
    final known = _transactions[batchId];
    return known != null && known.$1 == epoch && known.$2.contains(id);
  }

  NativeDispatchPlan? plan(String batchId) {
    final cached = _plans[batchId];
    if (cached != null) return cached;
    final plan = store.dispatchPlan(batchId);
    // A file's device-default route may acquire a bound destination later.
    if (plan != null && !plan.deviceDefault && plan.service == 'syncBatch') {
      _plans[batchId] = plan;
    }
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
    if (_transactions.isNotEmpty) {
      final live = rows.where(_pending).map((row) => row.batchId).toSet();
      _transactions.removeWhere((id, _) => !live.contains(id));
    }
    return _entries;
  }

  static bool _pending(NativeOutboundRecoveryEntry entry) => entry.targets.any(
    (t) => !t.cancelled && t.stage != NativeBatchStage.applied,
  );

  Iterable<NativeOutboundRecoveryEntry> get pending {
    final entries = all;
    return _pendingEntries ??= List.unmodifiable(entries.where(_pending));
  }

  // Acceptance rows are append-only. Keep positions for outstanding tasks,
  // not a second copy of every completed batch or its receipts.
  int _reviewed = 0;
  final _unsettled = <int>{};

  void reviewTaskHolds(
    bool Function(NativeOutboundRecoveryEntry) settled, {
    required bool releaseOnly,
  }) {
    final rows = all;
    if (!releaseOnly) {
      _reviewed = 0;
      _unsettled.clear();
    }
    bool review(int i) {
      final row = rows[i];
      if (releaseOnly && _pending(row)) return false;
      return settled(row);
    }

    _unsettled.removeWhere(review);
    while (_reviewed < rows.length) {
      // Only advance after the SDK read and any required release succeeded.
      if (!review(_reviewed)) _unsettled.add(_reviewed);
      _reviewed++;
    }
  }
}
