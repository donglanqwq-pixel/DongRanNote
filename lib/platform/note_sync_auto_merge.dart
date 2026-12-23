import '../data/library_repository.dart';
import '../data/note_sync_merge.dart';
import '../data/note_sync_editor_guard.dart';
import '../data/note_sync_projection.dart';
import 'native_sync_sdk.dart';
import 'note_sync_business.dart';
import 'note_sync_controller.dart';

/// Prepares only. Confirmation still rechecks editor contents, head and epoch
/// on the original owner before any body or resolution is published.
Future<({NoteSyncProjection local, NoteSyncProjection merged})?>
prepareAutomaticNoteMerge({
  required LibraryRepository repository,
  required NoteSyncBusiness business,
  required NoteSyncConflict conflict,
}) async {
  if (conflict.type != 'note-structured' ||
      !conflict.objectId.startsWith('notebook/')) {
    return null;
  }
  final noteId = conflict.objectId.substring('notebook/'.length);
  if (NoteSyncEditorGuard.forRepository(repository).isOpenOrOpening(noteId)) {
    return null;
  }
  final remote = await repository.readSyncRevision(conflict.remoteRevision);
  if (remote == null || remote.projection == null || remote.noteId != noteId) {
    return null;
  }
  final head = await repository.syncHead(remote.noteId);
  if (head == null) return null;
  final selected = await repository.readSyncRevision(head.contentId);
  if (selected?.projection == null ||
      head.businessEpoch != await business.currentEpoch()) {
    return null;
  }
  // A newer resolution may already include this old branch. Do not replay its
  // old three-way inputs over a causally later selected version.
  if (business.sdk.compare(selected!.message.version, remote.message.version) !=
      NativeCausalOrder.concurrent) {
    return null;
  }
  // Both editors can finish the very same merge before hearing back. Their
  // two common parents are equally recent: there is no single baseline.
  final twins = selected.isIdenticalMergeOf(remote);
  final base = conflict.baseRevision == null
      ? null
      : await repository.readSyncRevision(conflict.baseRevision!);
  if (!twins) {
    if (base == null || base.projection == null || base.noteId != noteId) {
      return null;
    }
    for (final side in [selected, remote]) {
      final order = business.sdk.compare(
        base.message.version,
        side.message.version,
      );
      if (order != NativeCausalOrder.before &&
          order != NativeCausalOrder.equal) {
        return null;
      }
    }
  }
  final local = await business.readMergeLocal(
    conflict.id,
    conflict.objectId,
    deferOpenEditors: true,
  );
  if (twins) {
    final changes = NoteSyncDelta.between(selected.projection!, local);
    if (changes.upserts.isNotEmpty ||
        changes.removed.isNotEmpty ||
        changes.attachmentWrites.isNotEmpty) {
      return null;
    }
    return (local: local, merged: local);
  }
  final plan = NoteMergePlan(
    local: local,
    remote: remote.projection!,
    base: base!.projection,
  );
  if (plan.conflicts.isNotEmpty) return null;
  return (local: local, merged: plan.resolve({}));
}
