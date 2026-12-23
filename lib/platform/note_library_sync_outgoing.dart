part of 'note_sync_business.dart';

class _LibrarySourceNote {
  const _LibrarySourceNote(this.revision, this.previous);
  final NoteSyncRevision revision;
  final NoteSyncRevision? previous;
  String get objectId => 'notebook/${revision.noteId}';
}

class _LibrarySourceFolder {
  const _LibrarySourceFolder(this.revision, this.previous);
  final NoteFolderSyncRevision revision;
  final NoteFolderSyncRevision? previous;
  String get objectId => 'folder/${revision.folderId}';
}

class _LibrarySourceGroup {
  _LibrarySourceGroup(this.id, this.notes, this.folders);
  final String id;
  final List<_LibrarySourceNote> notes;
  final List<_LibrarySourceFolder> folders;
}

/// Owned saved business input. The shared SDK, not this value, admits tasks and
/// owns their target plans, retry state and delivery acknowledgements.
class NoteLibraryPreparedOutgoing {
  NoteLibraryPreparedOutgoing._(this.businessEpoch, this._groups);
  final String businessEpoch;
  final List<_LibrarySourceGroup> _groups;

  Map<String, String> get headContentIds => Map.unmodifiable({
    for (final group in _groups) ...{
      for (final note in group.notes) note.objectId: note.revision.contentId,
      for (final folder in group.folders)
        folder.objectId: folder.revision.contentId,
    },
  });

  Map<String, NativeArchivedRevision> get revisionMetadata => Map.unmodifiable({
    ...nativeNoteRevisionMetadata([
      for (final g in _groups)
        for (final p in g.notes) p.revision,
      for (final g in _groups)
        for (final p in g.notes)
          if (p.previous != null) p.previous!,
    ]),
    ...nativeFolderRevisionMetadata([
      for (final g in _groups)
        for (final p in g.folders) p.revision,
      for (final g in _groups)
        for (final p in g.folders)
          if (p.previous != null) p.previous!,
    ]),
  });

  /// Supply only SDK-proven knowledge for the original target. Without it,
  /// complete snapshots are emitted; a delta never guesses a remote baseline.
  NoteLibrarySyncMessage message({
    bool Function(String objectId, Map<String, int> version)? targetHasVersion,
  }) {
    final transactions = <NoteLibraryTransaction>[];
    for (final g in _groups) {
      final notebooks = [
        for (final p in g.notes)
          if (!(targetHasVersion?.call(
                p.objectId,
                p.revision.message.version,
              ) ??
              false))
            NoteSyncPreparedOutgoing._(
              p.revision,
              p.previous,
              businessEpoch,
            ).message(
              targetHasPrevious:
                  p.previous != null &&
                  (targetHasVersion?.call(
                        p.objectId,
                        p.previous!.message.version,
                      ) ??
                      false),
            ),
      ];
      final folders = [
        for (final p in g.folders)
          if (!(targetHasVersion?.call(
                p.objectId,
                p.revision.message.version,
              ) ??
              false))
            p.revision.message,
      ];
      if (notebooks.isNotEmpty || folders.isNotEmpty) {
        transactions.add(
          NoteLibraryTransaction(
            id: g.id,
            notebooks: notebooks,
            folders: folders,
          ),
        );
      }
    }
    return NoteLibrarySyncMessage(transactions: transactions);
  }

  Map<String, Uint8List> attachments(NoteLibrarySyncMessage message) {
    final result = <String, Uint8List>{};
    for (final t in message.transactions) {
      for (final note in t.notebooks) {
        for (final a in note.outgoingAttachments.entries) {
          if (result.containsKey(a.key) &&
              !listEquals(result[a.key], a.value)) {
            throw const FormatException('资料库快照中的资源身份不一致');
          }
          result[a.key] = a.value;
        }
      }
    }
    return Map.unmodifiable(result);
  }
}

extension NoteLibrarySyncOutgoing on NoteSyncBusiness {
  /// Capture the latest committed library, retaining explicit tombstones for
  /// previously prepared objects. Intermediate unsent edits are coalesced;
  /// related structural changes are grouped from their original parent bodies.
  /// [accept] only persists owned input into the SDK's local store. No network
  /// or repository RPC may run under the short epoch pin.
  Future<T> withPreparedLibrary<T>(
    Future<T> Function(NoteLibraryPreparedOutgoing prepared) accept, {
    bool saveEditors = true,
  }) async {
    final repo = repository;
    Future<NoteLibraryPreparedOutgoing> capture() async {
      final catalog = await repo.captureSyncCatalog();
      final heads = await repo.readLibrarySyncHeads();
      final grouping = await repo.readLibrarySyncGrouping();
      final notes = <_LibrarySourceNote>[], folders = <_LibrarySourceFolder>[];
      final noteChanges = <LibrarySyncNoteChange>[],
          folderChanges = <LibrarySyncFolderChange>[];
      final noteIds = {
        ...catalog.notebooks.keys,
        ...heads.notebooks.keys,
      }.toList()..sort();
      final folderIds = {
        ...catalog.folders.keys,
        ...heads.folders.keys,
      }.toList()..sort();
      for (final id in noteIds) {
        final read = catalog.notebooks.containsKey(id)
            ? await repo.readCommittedSyncNote(id, shouldContinue: () => true)
            : null;
        if (read == null && catalog.notebooks.containsKey(id)) {
          throw const StoreConflictException(message: '资料库源快照已变化');
        }
        final projection = await _projection(read);
        final head = heads.notebooks[id];
        final old = head == null
            ? null
            : await repo.readSyncRevision(head.contentId);
        if (head != null && old == null) {
          throw const FormatException('源笔记修订正文缺失');
        }
        final unchanged =
            old != null &&
            head!.businessEpoch == catalog.businessEpoch &&
            _sameNotebookContent(old.projection, projection);
        final body = unchanged ? old : _newSourceNote(id, old, projection);
        final previous = unchanged
            ? (body.message.parents.length == 1
                  ? await repo.readSyncRevisionVersion(
                      id,
                      body.message.parents.single,
                    )
                  : null)
            : old;
        notes.add(_LibrarySourceNote(body, previous));
        if (!unchanged) {
          noteChanges.add(
            LibrarySyncNoteChange(
              update: NoteSyncRevisionUpdate(
                revision: body,
                expectedHead: head,
                selectHead: true,
              ),
              localRead: read,
              applyToLibrary: false,
            ),
          );
        }
      }
      for (final id in folderIds) {
        final local = catalog.folders[id], head = heads.folders[id];
        final old = head == null
            ? null
            : await repo.readSyncFolderRevision(head.contentId);
        if (head != null && old == null) {
          throw const FormatException('源文件夹修订正文缺失');
        }
        final unchanged =
            old != null &&
            head!.businessEpoch == catalog.businessEpoch &&
            _sameFolder(old.message.folder, local);
        final body = unchanged ? old : _newSourceFolder(id, old, local);
        final previous = unchanged
            ? (body.message.parents.length == 1
                  ? await repo.readSyncFolderRevisionVersion(
                      id,
                      body.message.parents.single,
                    )
                  : null)
            : old;
        folders.add(_LibrarySourceFolder(body, previous));
        if (!unchanged) {
          folderChanges.add(
            LibrarySyncFolderChange(
              update: NoteFolderSyncRevisionUpdate(
                revision: body,
                expectedHead: head,
                selectHead: true,
              ),
              applyToLibrary: false,
            ),
          );
        }
      }
      final groups = await _sourceGroups(notes, folders, grouping.groups);
      await repo.retainLibrarySyncRevisions(
        checkpoint: catalog,
        notebooks: noteChanges,
        folders: folderChanges,
        grouping: grouping,
        groups: [
          for (final g in groups)
            [
              for (final p in g.notes) p.objectId,
              for (final p in g.folders) p.objectId,
            ],
        ],
      );
      return NoteLibraryPreparedOutgoing._(catalog.businessEpoch, groups);
    }

    // Automatic publication consumes only already committed data. Manual
    // synchronization explicitly drains editors; it retains the original API.
    final prepared = saveEditors
        ? await NoteSyncEditorGuard.forRepository(repo)
              .withAllSavedEditors(capture)
        : await capture();
    final pin = await repo.acquireSyncEpochLease();
    try {
      if (pin.epoch != prepared.businessEpoch) {
        throw const StoreConflictException(message: '资料库已恢复，需要重新准备发送');
      }
      return await accept(prepared);
    } finally {
      pin.close();
    }
  }

  Map<String, int> _nextSourceVersion(Map<String, int>? old) {
    final version = <String, int>{...?old};
    final next = (version[replicaId] ?? 0) + 1;
    if (next > 9007199254740991) throw StateError('同步副本计数已达上限');
    version[replicaId] = next;
    return version;
  }

  NoteSyncRevision _newSourceNote(
    String id,
    NoteSyncRevision? old,
    NoteSyncProjection? projection,
  ) {
    final version = _nextSourceVersion(old?.message.version);
    final parents = [if (old != null) old.message.version];
    final revisionId = newId('revision');
    return NoteSyncRevision.fromMessage(
      projection == null
          ? NoteSyncMessage.delete(
              noteId: id,
              revisionId: revisionId,
              version: version,
              parents: parents,
            )
          : NoteSyncMessage.snapshot(
              projection: projection,
              revisionId: revisionId,
              version: version,
              parents: parents,
            ),
      projection: projection,
    );
  }

  NoteFolderSyncRevision _newSourceFolder(
    String id,
    NoteFolderSyncRevision? old,
    NoteFolder? folder,
  ) {
    final version = _nextSourceVersion(old?.message.version);
    final parents = [if (old != null) old.message.version];
    final revisionId = newId('folder-revision');
    return NoteFolderSyncRevision.fromMessage(
      folder == null
          ? NoteFolderSyncMessage.delete(
              folderId: id,
              revisionId: revisionId,
              version: version,
              parents: parents,
            )
          : NoteFolderSyncMessage.upsert(
              folder: folder,
              revisionId: revisionId,
              version: version,
              parents: parents,
            ),
    );
  }

  Future<List<_LibrarySourceGroup>> _sourceGroups(
    List<_LibrarySourceNote> notes,
    List<_LibrarySourceFolder> folders,
    List<List<String>> previousGroups,
  ) async {
    final objectGroups = <String, Set<String>>{};
    final byRelation = <String, String>{};
    void add(String object, Iterable<String?> relations) {
      objectGroups[object] = {object};
      for (final relation in relations.whereType<String>()) {
        final related = byRelation[relation];
        if (related != null) {
          final union = {...objectGroups[object]!, ...objectGroups[related]!};
          for (final item in union) {
            objectGroups[item] = union;
          }
        }
        byRelation[relation] = object;
      }
    }

    for (final p in folders) {
      final a = p.previous?.message.folder, b = p.revision.message.folder;
      final structural =
          p.previous == null ||
          p.previous!.deleted != p.revision.deleted ||
          a?.parentId != b?.parentId ||
          a?.deletedAt != b?.deletedAt;
      add(
        p.objectId,
        structural ? [p.revision.folderId, a?.parentId, b?.parentId] : [],
      );
    }
    for (final p in notes) {
      final a = p.previous?.projection?.toSnapshot().notebooks.single;
      final b = p.revision.projection?.toSnapshot().notebooks.single;
      final structural =
          p.previous == null ||
          p.previous!.deleted != p.revision.deleted ||
          a?.folderId != b?.folderId ||
          a?.deletedAt != b?.deletedAt;
      add(p.objectId, structural ? [a?.folderId, b?.folderId] : []);
    }
    for (final previous in previousGroups) {
      if (previous.any((id) => !objectGroups.containsKey(id))) {
        throw const FormatException('源业务关联组引用的当前修订缺失');
      }
      final union = <String>{for (final id in previous) ...objectGroups[id]!};
      for (final id in union) {
        objectGroups[id] = union;
      }
    }
    final emitted = <String>{}, result = <_LibrarySourceGroup>[];
    for (final id in objectGroups.keys.toList()..sort()) {
      if (emitted.contains(id)) continue;
      final group = objectGroups[id]!;
      emitted.addAll(group);
      final n = notes.where((p) => group.contains(p.objectId)).toList();
      final f = folders.where((p) => group.contains(p.objectId)).toList();
      final references = [
        for (final p in n) p.revision.contentId,
        for (final p in f) p.revision.contentId,
      ]..sort();
      result.add(
        _LibrarySourceGroup(
          'library-tx:${await contentDigest(encodeJson(references))}',
          n,
          f,
        ),
      );
    }
    return List.unmodifiable(result);
  }
}
