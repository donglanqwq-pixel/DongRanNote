part of 'note_sync_business.dart';

class _MergeRead {
  const _MergeRead(this.epoch, this.head, this.projection);
  final String epoch;
  final NoteSyncHead? head;
  final NoteSyncProjection projection;
}

extension NoteSyncMergeBusiness on NoteSyncBusiness {
  Future<T> _withMergeEditor<T>(
    String noteId,
    bool deferOpenEditors,
    Future<T> Function() action,
  ) {
    final guard = NoteSyncEditorGuard.forRepository(repository);
    return deferOpenEditors
        ? guard.withUnopenedNote(noteId, action)
        : guard.withSavedEditor(noteId, action);
  }

  Future<NoteSyncProjection> readMergeLocal(
    String conflictId,
    String objectId, {
    bool deferOpenEditors = false,
  }) async {
    if (!objectId.startsWith('notebook/')) {
      throw UnsupportedError('文件夹冲突请保留版本，暂不支持内容合并');
    }
    final noteId = objectId.substring('notebook/'.length);
    return _withMergeEditor(noteId, deferOpenEditors, () async {
      final epoch = await currentEpoch();
      final read = await repository.readCommittedSyncNote(
        noteId,
        shouldContinue: () => true,
      );
      final projection = await _projection(read);
      if (projection == null) {
        throw StateError('本机笔记已永久删除，可展开导出对方版本');
      }
      _mergeReads[conflictId] = _MergeRead(
        epoch,
        await repository.syncHead(noteId),
        projection,
      );
      return projection;
    });
  }

  Future<NoteSyncMergeCommit> commitMerge({
    required String conflictId,
    required String objectId,
    required String localRevision,
    required String remoteRevision,
    required NoteSyncProjection expectedLocal,
    required NoteSyncProjection merged,
    bool deferOpenEditors = false,
  }) async {
    final prior = await repository.syncMergeCommit(conflictId);
    if (prior != null) {
      if (prior.businessEpoch != await currentEpoch() ||
          prior.replicaId != replicaId ||
          prior.objectId != objectId ||
          prior.localRevision != localRevision ||
          prior.remoteRevision != remoteRevision) {
        throw const StoreConflictException(message: '合并凭据不属于当前资料库或冲突');
      }
      return prior;
    }
    if (!objectId.startsWith('notebook/') ||
        objectId != 'notebook/${merged.noteId}' ||
        merged.noteId != expectedLocal.noteId) {
      throw UnsupportedError('只支持同一本普通笔记的内容合并');
    }
    final noteId = merged.noteId;
    return _withMergeEditor(noteId, deferOpenEditors, () async {
      final prepared = _mergeReads[conflictId];
      final epoch = await currentEpoch();
      final head = await repository.syncHead(noteId);
      if (prepared == null ||
          prepared.epoch != epoch ||
          prepared.head?.contentId != head?.contentId ||
          prepared.head?.businessEpoch != head?.businessEpoch ||
          !await _sameProjection(prepared.projection, expectedLocal)) {
        throw const StoreConflictException(message: '本机修订已变化，请重新打开合并');
      }
      final read = await repository.readCommittedSyncNote(
        noteId,
        shouldContinue: () => true,
      );
      final current = await _projection(read);
      if (read == null || !await _sameProjection(current, expectedLocal)) {
        throw const StoreConflictException(message: '本机内容已变化，请重新合并');
      }
      final local = await repository.readSyncRevision(localRevision);
      final remote = await repository.readSyncRevision(remoteRevision);
      final selected = head == null
          ? null
          : await repository.readSyncRevision(head.contentId);
      if (local?.noteId != noteId ||
          remote?.noteId != noteId ||
          local!.deleted ||
          remote!.deleted ||
          selected == null ||
          selected.deleted ||
          head!.businessEpoch != epoch) {
        throw StateError('合并输入版本缺失或包含删除，保留双方版本');
      }
      if (sdk.compare(selected.message.version, local.message.version) ==
              NativeCausalOrder.before ||
          sdk.compare(selected.message.version, local.message.version) ==
              NativeCausalOrder.concurrent) {
        throw const StoreConflictException(message: '本机分支已改变，请重新查看冲突');
      }
      NoteSyncRevision? retained;
      var parent = selected;
      if (!await _sameProjection(selected.projection, current)) {
        final version = {...selected.message.version};
        final next = (version[replicaId] ?? 0) + 1;
        if (next > 9007199254740991) throw StateError('同步副本计数已达上限');
        version[replicaId] = next;
        retained = NoteSyncRevision.fromMessage(
          NoteSyncMessage.snapshot(
            projection: current!,
            revisionId: newId('revision'),
            version: version,
            parents: [selected.message.version],
          ),
          projection: current,
        );
        parent = retained;
      }
      final version = {...parent.message.version};
      for (final entry in remote.message.version.entries) {
        if (entry.value > (version[entry.key] ?? 0)) {
          version[entry.key] = entry.value;
        }
      }
      // Acknowledge two identical concurrent merges with the same causal
      // union on both devices. Adding a new local edit here would loop.
      final join =
          deferOpenEditors &&
          retained == null &&
          parent.isIdenticalMergeOf(remote) &&
          await _sameProjection(parent.projection, merged) &&
          sdk.compare(parent.message.version, remote.message.version) ==
              NativeCausalOrder.concurrent;
      if (!join) {
        final next = (version[replicaId] ?? 0) + 1;
        if (next > 9007199254740991) throw StateError('同步副本计数已达上限');
        version[replicaId] = next;
      }
      final revision = NoteSyncRevision.fromMessage(
        NoteSyncMessage.snapshot(
          projection: merged,
          revisionId: join
              ? parent.joinedRevisionId(remote)
              : newId('revision'),
          version: version,
          parents: [parent.message.version, remote.message.version],
        ),
        projection: merged,
      );
      final result = NoteSyncMergeCommit(
        conflictId: conflictId,
        objectId: objectId,
        localRevision: localRevision,
        remoteRevision: remoteRevision,
        businessEpoch: epoch,
        replicaId: replicaId,
        mergedContentId: revision.contentId,
        revisionContentIds: {
          localRevision,
          remoteRevision,
          selected.contentId,
          parent.contentId,
          revision.contentId,
        }.toList(),
      );
      await repository.commitSyncMerge(
        result: result,
        update: NoteSyncRevisionUpdate(
          revision: revision,
          expectedHead: head,
          selectHead: true,
        ),
        retainedLocal: retained,
        localRead: read,
      );
      _mergeReads.remove(conflictId);
      return result;
    });
  }

  Future<
    ({
      NoteSyncMergeCommit commit,
      Map<String, NativeArchivedRevision> revisions,
    })?
  >
  mergeCommitMetadata(String conflictId) async {
    final result = await repository.syncMergeCommit(conflictId);
    if (result == null ||
        result.businessEpoch != await currentEpoch() ||
        result.replicaId != replicaId) {
      return null;
    }
    final revisions = <NoteSyncRevision>[];
    for (final id in result.revisionContentIds) {
      final revision = await repository.readSyncRevision(id);
      if (revision == null ||
          'notebook/${revision.noteId}' != result.objectId) {
        throw const FormatException('已确认合并的完整修订缺失');
      }
      revisions.add(revision);
    }
    return (commit: result, revisions: nativeNoteRevisionMetadata(revisions));
  }
}
