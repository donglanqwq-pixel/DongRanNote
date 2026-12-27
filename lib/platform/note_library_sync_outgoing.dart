part of 'note_sync_business.dart';

/// Session-local proof of a successfully retained source, never its body.
class _RetainedLibraryNote {
  _RetainedLibraryNote(
    this.entry,
    this.assets,
    this.epoch,
    this.restoreEpoch,
    this.contentId,
  );

  final NotebookCatalogEntry? entry;
  final Map<String, AssetRecord> assets;
  final String epoch, contentId;
  final int restoreEpoch;

  bool matches(LibrarySyncCatalog catalog, String id, NoteSyncHead? head) =>
      head != null &&
      head.businessEpoch == epoch &&
      head.contentId == contentId &&
      catalog.businessEpoch == epoch &&
      catalog.restoreEpoch == restoreEpoch &&
      identical(catalog.notebooks[id], entry) &&
      assets.entries.every((a) => identical(catalog.assets[a.key], a.value));
}

/// Only for subsequent auto-publishes to the same exact routes. The SDK owns
/// retrying already admitted work; this is never used as a delivery receipt.
class _PublishedLibrary {
  _PublishedLibrary(this.routes, this.notes, this.folders, this.folderHeads);
  final List<Object> routes;
  final Map<String, _RetainedLibraryNote> notes;
  final Map<String, NoteFolder> folders;
  final Map<String, String> folderHeads;

  // Reuse transaction boundaries only for edits within existing notebooks.
  // A move, deletion, new object or changed route takes the full grouping
  // path. A newly received head is re-read and its parent checked below.
  Set<String> unchangedGroups(
    List<Object> targets,
    LibrarySyncCatalog catalog,
    LibrarySyncHeads heads,
    LibrarySyncGrouping grouping,
  ) {
    if (!listEquals(routes, targets) ||
        !mapEquals(folders, catalog.folders) ||
        folderHeads.length != heads.folders.length ||
        heads.folders.entries.any(
          (e) => folderHeads[e.key] != e.value.contentId,
        ) ||
        notes.length != heads.notebooks.length ||
        !catalog.notebooks.keys.every(notes.containsKey)) {
      return {};
    }
    final changed = <String>{};
    for (final e in notes.entries) {
      final old = e.value;
      final entry = catalog.notebooks[e.key];
      final head = heads.notebooks[e.key];
      if (old.restoreEpoch != catalog.restoreEpoch ||
          old.epoch != catalog.businessEpoch ||
          head?.businessEpoch != old.epoch ||
          (old.entry == null) != (entry == null) ||
          old.entry?.folderId != entry?.folderId ||
          old.entry?.deletedAt != entry?.deletedAt) {
        return {};
      }
      if (!old.matches(catalog, e.key, head)) changed.add('notebook/${e.key}');
    }
    return {
      for (final group in grouping.groups)
        if (!group.any(changed.contains)) ...group,
    };
  }
}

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

  static Future<String> transactionId(List<String> references) async {
    references.sort();
    return 'library-tx:${await contentDigest(encodeJson(references))}';
  }

  static Future<_LibrarySourceGroup> create(
    List<_LibrarySourceNote> notes,
    List<_LibrarySourceFolder> folders,
  ) async {
    final references = [
      for (final p in notes) p.revision.contentId,
      for (final p in folders) p.revision.contentId,
    ];
    return _LibrarySourceGroup(await transactionId(references), notes, folders);
  }
}

/// Owned saved business input. The shared SDK, not this value, admits tasks and
/// owns their target plans, retry state and delivery acknowledgements.
class NoteLibraryPreparedOutgoing {
  NoteLibraryPreparedOutgoing._(this.businessEpoch, this._groups);
  final String businessEpoch;
  final List<_LibrarySourceGroup> _groups;
  final _olderNotes = <String, NoteSyncMessage>{};
  final _olderFolders = <String, NoteFolderSyncRevision>{};

  // Do this before pinning the epoch: the SDK worker cannot call back into
  // the repository while accepting a prepared library. Look up only held
  // revisions missing from the current/parent pairs, not the whole history.
  Future<void> _loadPriorSnapshots(
    LibraryRepository repo,
    List<Set<String>> hints,
  ) async {
    if (hints.isEmpty || deliveryParts().length < 2) return;
    final heads = headContentIds.values.toSet();
    final known = revisionMetadata.keys.toSet();
    var budget = 8 * 1024 * 1024;
    for (final held in hints) {
      if (held.length != heads.length || !heads.any(held.contains)) continue;
      for (final id in held.difference(known)) {
        if (!known.add(id)) continue;
        try {
          if (id.startsWith('note-revision-v1:')) {
            final note = await repo.readSyncSnapshotForMatch(id, budget);
            if (note == null) continue;
            for (final record in note.upserts.values) {
              budget -= record.length;
            }
            _olderNotes[id] = note;
          } else if (id.startsWith('folder-revision-v1:')) {
            final folder = await repo.readSyncFolderRevision(id);
            if (folder != null) _olderFolders[id] = folder;
          }
        } on FormatException {
          // A damaged historical candidate cannot prove an existing send.
          // The current validated source is still eligible for submission.
          continue;
        }
      }
    }
  }

  /// Reconstruct a possible pre-split snapshot after a cold start. A hold
  /// alone never establishes what was sent: the outbox must match the exact
  /// original batch ID before reusing any of these transactions.
  Future<NoteLibrarySyncMessage?> priorSnapshot(Set<String> held) async {
    final transactions = <NoteLibraryTransaction>[];
    for (final group in _groups) {
      final refs = <String>[];
      final notes = <NoteSyncMessage>[];
      final folders = <NoteFolderSyncMessage>[];
      for (final p in group.notes) {
        final candidates = {
          p.revision.contentId: p.revision.message,
          if (p.previous case final old?) old.contentId: old.message,
          for (final e in _olderNotes.entries)
            if (e.value.noteId == p.revision.noteId) e.key: e.value,
        };
        final id = candidates.keys.where(held.contains).firstOrNull;
        if (id == null) return null;
        notes.add(candidates[id]!);
        refs.add(id);
      }
      for (final p in group.folders) {
        final candidates = [
          p.revision,
          ?p.previous,
          for (final f in _olderFolders.values)
            if (f.folderId == p.revision.folderId) f,
        ];
        final folder = candidates
            .where((f) => held.contains(f.contentId))
            .firstOrNull;
        if (folder == null) return null;
        folders.add(folder.message);
        refs.add(folder.contentId);
      }
      transactions.add(
        NoteLibraryTransaction(
          id: await _LibrarySourceGroup.transactionId(refs),
          notebooks: notes,
          folders: folders,
        ),
      );
    }
    return NoteLibrarySyncMessage(transactions: transactions);
  }

  /// Keep each heavy transaction on a stable route of its own. A subsequent
  /// edit to a different notebook then reuses the SDK's original batch ID.
  /// Never separate a folder change from its dependent moves or deletions.
  List<NoteLibraryPreparedOutgoing> deliveryParts() {
    if (_groups.length < 2) return [this];
    const largeRecordBytes = 8 * 1024 * 1024;
    final small = <_LibrarySourceGroup>[], large = <_LibrarySourceGroup>[];
    for (final group in _groups) {
      var bytes = 0;
      for (final note in group.notes) {
        for (final record in note.revision.message.upserts.values) {
          bytes += record.length;
          if (bytes >= largeRecordBytes) break;
        }
        if (bytes >= largeRecordBytes) break;
      }
      (bytes >= largeRecordBytes ? large : small).add(group);
    }
    if (large.isEmpty) return [this];
    return [
      if (small.isNotEmpty) NoteLibraryPreparedOutgoing._(businessEpoch, small),
      for (final group in large)
        NoteLibraryPreparedOutgoing._(businessEpoch, [group]),
    ];
  }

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
  // Only the parent lookup is optional. A stale history index is equivalent
  // to no delta base: keep the verified head, its parents and persisted groups.
  // Never recover from a current-head, storage or epoch failure here.
  Future<T?> _outgoingParent<T>(Future<T?> lookup) async {
    try {
      return await lookup;
    } on FormatException {
      debugPrint(
        'NoteSync: historical revision unavailable; using current snapshot',
      );
      return null;
    }
  }

  /// Capture the latest committed library, retaining explicit tombstones for
  /// previously prepared objects. Intermediate unsent edits are coalesced;
  /// related structural changes are grouped from their original parent bodies.
  /// [accept] only persists owned input into the SDK's local store. No network
  /// or repository RPC may run under the short epoch pin.
  Future<T> withPreparedLibrary<T>(
    Future<T> Function(NoteLibraryPreparedOutgoing prepared) accept, {
    bool saveEditors = true,
    bool Function()? shouldContinue,
    List<Object>? automaticRoutes,
  }) async {
    final repo = repository;
    final prior = _published;
    _published = null;
    _PublishedLibrary? next;
    bool active() => shouldContinue?.call() ?? true;
    void checkActive() {
      if (!active()) {
        throw const StoreConflictException(message: '已停止准备本次同步');
      }
    }

    Future<NoteLibraryPreparedOutgoing> capture({
      bool reuseGroups = true,
    }) async {
      checkActive();
      final catalog = await repo.captureSyncCatalog();
      // The final atomic commit rejects stale checkpoints. Stop reading large
      // unrelated bodies as soon as the same check is known to fail.
      bool current() =>
          active() &&
          repo.syncSourceRevision == catalog.syncSourceRevision &&
          repo.restoreEpoch == catalog.restoreEpoch;
      void checkCapture() {
        if (!current()) {
          throw const StoreConflictException(message: '资料库已变化，需要重新准备源投影');
        }
      }

      final heads = await repo.readLibrarySyncHeads();
      final grouping = await repo.readLibrarySyncGrouping();
      final skip =
          reuseGroups &&
              prior != null &&
              !saveEditors &&
              automaticRoutes != null
          ? prior.unchangedGroups(automaticRoutes, catalog, heads, grouping)
          : const <String>{};
      final folderHeads = <String, String>{};
      final notes = <_LibrarySourceNote>[], folders = <_LibrarySourceFolder>[];
      final noteChanges = <LibrarySyncNoteChange>[],
          folderChanges = <LibrarySyncFolderChange>[];
      final retainedNotes = <String, _RetainedLibraryNote>{};
      final noteIds = {
        ...catalog.notebooks.keys,
        ...heads.notebooks.keys,
      }.toList()..sort();
      final folderIds = {
        ...catalog.folders.keys,
        ...heads.folders.keys,
      }.toList()..sort();
      for (final id in noteIds) {
        checkCapture();
        if (skip.contains('notebook/$id')) {
          retainedNotes[id] = prior!.notes[id]!;
          continue;
        }
        final head = heads.notebooks[id];
        final old = head == null
            ? null
            : await repo.readSyncRevision(head.contentId);
        if (head != null && old == null) {
          throw const FormatException('源笔记修订正文缺失');
        }
        checkCapture();
        final retained = _retainedLibraryNotes[id];
        final reuse =
            old != null &&
            retained != null &&
            retained.matches(catalog, id, head);
        CommittedNoteSyncRead? read;
        NoteSyncProjection? projection;
        if (!reuse) {
          read = catalog.notebooks.containsKey(id)
              ? await repo.readCommittedSyncNote(id, shouldContinue: current)
              : null;
          if (read == null && catalog.notebooks.containsKey(id)) {
            throw const StoreConflictException(message: '资料库源快照已变化');
          }
          projection = await _projection(read, shouldContinue: current);
          checkCapture();
        }
        final unchanged =
            reuse ||
            (old != null &&
                head!.businessEpoch == catalog.businessEpoch &&
                await _sameNotebookContent(old.projection, projection));
        final body = unchanged ? old : _newSourceNote(id, old, projection);
        final previous = unchanged
            ? (body.message.parents.length == 1
                  ? await _outgoingParent(
                      repo.readSyncRevisionVersion(
                        id,
                        body.message.parents.single,
                      ),
                    )
                  : null)
            : old;
        // Receiving a stroke advances the head before automatic publication.
        // Its direct parent proves that the unchanged placement above covers
        // the whole transition. A missing link or merge needs full grouping.
        if (skip.isNotEmpty) {
          final admitted = prior!.notes[id]!.contentId;
          if (head?.contentId != admitted && previous?.contentId != admitted) {
            return capture(reuseGroups: false);
          }
        }
        notes.add(_LibrarySourceNote(body, previous));
        retainedNotes[id] = _RetainedLibraryNote(
          catalog.notebooks[id],
          reuse ? retained.assets : (read?.assets ?? const {}),
          catalog.businessEpoch,
          catalog.restoreEpoch,
          body.contentId,
        );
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
        checkCapture();
        if (skip.contains('folder/$id')) {
          folderHeads[id] = prior!.folderHeads[id]!;
          continue;
        }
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
                  ? await _outgoingParent(
                      repo.readSyncFolderRevisionVersion(
                        id,
                        body.message.parents.single,
                      ),
                    )
                  : null)
            : old;
        folders.add(_LibrarySourceFolder(body, previous));
        folderHeads[id] = body.contentId;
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
      final groups = await _sourceGroups(notes, folders, [
        for (final group in grouping.groups)
          if (!skip.contains(group.first)) group,
      ]);
      checkCapture();
      await repo.retainLibrarySyncRevisions(
        checkpoint: catalog,
        workingRevisionIds: {
          for (final entry in retainedNotes.values) entry.contentId,
          for (final note in notes) ...[
            if (note.previous case final parent?) parent.contentId,
          ],
        },
        notebooks: noteChanges,
        folders: folderChanges,
        grouping: grouping,
        groups: [
          for (final group in grouping.groups)
            if (skip.contains(group.first)) group,
          for (final g in groups)
            [
              for (final p in g.notes) p.objectId,
              for (final p in g.folders) p.objectId,
            ],
        ],
      );
      // Publish only after the repository validates the full checkpoint and
      // commits the heads. Edits replace entries; restore and asset metadata
      // changes invalidate this proof independently.
      _retainedLibraryNotes
        ..clear()
        ..addAll(retainedNotes);
      if (automaticRoutes != null && !saveEditors) {
        next = _PublishedLibrary(
          List.of(automaticRoutes),
          retainedNotes,
          catalog.folders,
          folderHeads,
        );
      }
      return NoteLibraryPreparedOutgoing._(catalog.businessEpoch, groups);
    }

    // Automatic publication consumes only already committed data. Manual
    // synchronization explicitly drains editors; it retains the original API.
    final prepared = saveEditors
        ? await NoteSyncEditorGuard.forRepository(repo)
              .withAllSavedEditors(capture)
        : await capture();
    await prepared._loadPriorSnapshots(repo, pendingSnapshotHolds);
    final pin = await repo.acquireSyncEpochLease();
    try {
      checkActive();
      if (pin.epoch != prepared.businessEpoch) {
        throw const StoreConflictException(message: '资料库已恢复，需要重新准备发送');
      }
      final result = await accept(prepared);
      _published = next;
      return result;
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
    // Grouping needs only the validated notebook header, not every stroke
    // in both revisions of every notebook.
    ({String? folderId, DateTime? deletedAt})? placement(
      NoteSyncProjection? p,
    ) {
      if (p == null) return null;
      final metadata = _notebookHeader(p);
      final deletedAt = metadata['deletedAt'] as String?;
      return (
        folderId: metadata['folderId'] as String?,
        deletedAt: deletedAt == null ? null : DateTime.parse(deletedAt).toUtc(),
      );
    }

    for (final p in notes) {
      final a = placement(p.previous?.projection);
      final b = placement(p.revision.projection);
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
      result.add(await _LibrarySourceGroup.create(n, f));
    }
    return List.unmodifiable(result);
  }
}
