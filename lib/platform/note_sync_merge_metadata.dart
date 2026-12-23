import 'dart:convert';

import '../data/library_repository.dart';
import '../data/note_sync_version.dart';
import 'native_sync_sdk.dart';
import 'note_sync_content_holds.dart';

/// Reconciles the original local business confirmation after either store has
/// committed. Never invents a second application receipt or reopens a conflict.
void reconcileNoteSyncMerge({
  required NativeBatchStore store,
  required String catalogId,
  required NativeConflictRecord record,
  required NoteSyncMergeCommit commit,
  required Map<String, NativeArchivedRevision> revisions,
}) {
  final old = record.metadata;
  if (old.conflictId != commit.conflictId ||
      old.objectId != commit.objectId ||
      old.localRevision != commit.localRevision ||
      old.remoteRevision != commit.remoteRevision ||
      revisions.length != commit.revisionContentIds.length ||
      !commit.revisionContentIds.every(revisions.containsKey) ||
      !revisions.containsKey(commit.mergedContentId)) {
    throw const FormatException('合并确认与原冲突身份不符');
  }
  for (final revision in revisions.values) {
    store.revisionRecord(revision, expectedSequence: store.metadataSequence);
  }
  NoteSyncContentHolds(store).heads({
    commit.businessEpoch: {commit.objectId: commit.mergedContentId},
  });
  if (old.state == NativeConflictState.resolved) return;
  _update(store, catalogId, record, 'note-merge:${commit.mergedContentId}');
}

/// A later merge (including one made on another device) may already have
/// incorporated several older branch pairs. Follow the selected head's actual
/// parents; neither a newer timestamp nor a similar-looking page is evidence.
void reconcileCoveredNoteConflicts({
  required NativeBatchStore store,
  required String catalogId,
  required Map<String, String> heads,
}) {
  final byNote = <String, List<NativeConflictRecord>>{};
  for (final record
      in store.conflictsList(catalogId)?.conflicts ??
          const <NativeConflictRecord>[]) {
    final row = record.metadata;
    final head = heads[row.objectId];
    if (row.state != NativeConflictState.open ||
        row.type != 'note-structured' ||
        !row.objectId.startsWith('notebook/') ||
        head == null ||
        (row.baseRevision != null &&
            (head == row.localRevision || head == row.remoteRevision))) {
      continue;
    }
    (byNote[row.objectId] ??= []).add(record);
  }
  for (final entry in byNote.entries) {
    final history = _history(store, entry.key);
    final head = history[heads[entry.key]];
    if (head == null || head.deleted) continue;
    final ancestors = _ancestors(history.values, head);
    for (final record in entry.value) {
      final row = record.metadata;
      if (ancestors.contains(row.localRevision) &&
          ancestors.contains(row.remoteRevision)) {
        _update(store, catalogId, record, 'note-covered:${row.conflictId}');
        continue;
      }
      // A descendant can arrive before its parents. Give the original pair
      // another chance once the SDK has an unambiguous common revision.
      if (row.baseRevision != null) continue;
      final local = history[row.localRevision];
      final remote = history[row.remoteRevision];
      if (local == null || remote == null) continue;
      final base = store.revisionCommonBaseline(
        entry.key,
        local.version,
        remote.version,
        traversalBudget: 4096,
      );
      final String? id;
      if (base.status == NativeCommonBaselineStatus.unique) {
        id = base.maximalCommonAncestors.single.contentId;
      } else if (base.status == NativeCommonBaselineStatus.incomplete &&
          !base.budgetExhausted) {
        id = _sharedDirectParent(history.values, local, remote)?.contentId;
      } else {
        continue;
      }
      if (id != null && id != row.localRevision && id != row.remoteRevision) {
        _update(
          store,
          catalogId,
          record,
          'note-base:${row.conflictId}',
          base: id,
        );
      }
    }
  }
}

/// Both branches have exactly the same single, archived parent. Every path
/// from either branch enters that parent before any older history can be
/// missing, so the missing history cannot introduce another maximal baseline.
/// Multiple parents or an unknown side branch do not provide this proof.
NativeArchivedRevision? _sharedDirectParent(
  Iterable<NativeArchivedRevision> history,
  NativeArchivedRevision local,
  NativeArchivedRevision remote,
) {
  if (local.parents.length != 1 || remote.parents.length != 1) return null;
  String key(Map<String, int> version) => jsonEncode(ownSyncVersion(version));
  final parent = key(local.parents.single);
  if (parent != key(remote.parents.single)) return null;
  for (final revision in history) {
    if (!revision.deleted && key(revision.version) == parent) return revision;
  }
  return null;
}

Map<String, NativeArchivedRevision> _history(
  NativeBatchStore store,
  String objectId,
) {
  // Read only the SDK's compact revision graph, once per affected notebook.
  final archive = <String, NativeArchivedRevision>{};
  var after = 0;
  while (true) {
    final page = store.revisionHistory(objectId, afterSequence: after);
    for (final entry in page.entries) {
      final revision = entry.revision;
      if (revision.contentId case final id?) archive[id] = revision;
    }
    if (!page.hasMore) break;
    after = page.nextSequence;
  }
  return archive;
}

Set<String> _ancestors(
  Iterable<NativeArchivedRevision> history,
  NativeArchivedRevision selected,
) {
  String key(Map<String, int> version) => jsonEncode(ownSyncVersion(version));
  final archive = {
    for (final revision in history) key(revision.version): revision,
  };
  final pending = selected.parents.toList();
  final result = <String>{};
  while (pending.isNotEmpty) {
    final revision = archive.remove(key(pending.removeLast()));
    if (revision == null) continue;
    if (revision.contentId case final id?) result.add(id);
    pending.addAll(revision.parents);
  }
  return result;
}

void _update(
  NativeBatchStore store,
  String catalogId,
  NativeConflictRecord record,
  String operation, {
  String? base,
}) {
  final old = record.metadata;
  final updated = NativeConflictMetadata(
    conflictId: old.conflictId,
    objectId: old.objectId,
    type: old.type,
    baseRevision: base ?? old.baseRevision,
    localRevision: old.localRevision,
    remoteRevision: old.remoteRevision,
    sourceDevice: old.sourceDevice,
    timestampMillis: old.timestampMillis,
    state: base == null
        ? NativeConflictState.resolved
        : NativeConflictState.open,
  );
  if (base != null) NoteSyncContentHolds(store).conflict(catalogId, updated);
  store.conflictsPut(
    catalogId,
    operation,
    updated,
    expectedRevision: record.revision,
    expectedSequence: store.metadataSequence,
  );
}
