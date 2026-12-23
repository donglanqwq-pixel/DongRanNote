part of 'note_sync_business.dart';

class _LibraryNotePlan {
  const _LibraryNotePlan(
    this.remote,
    this.selected,
    this.head,
    this.read,
    this.order,
    this.sameContent,
  );
  final NoteSyncRevision remote;
  final NoteSyncRevision? selected;
  final NoteSyncHead? head;
  final CommittedNoteSyncRead? read;
  final NativeCausalOrder order;
  final bool sameContent;
  String get objectId => 'notebook/${remote.noteId}';
}

class _LibraryFolderPlan {
  const _LibraryFolderPlan(
    this.remote,
    this.selected,
    this.head,
    this.order,
    this.sameContent,
  );
  final NoteFolderSyncRevision remote;
  final NoteFolderSyncRevision? selected;
  final NoteFolderSyncHead? head;
  final NativeCausalOrder order;
  final bool sameContent;
  String get objectId => 'folder/${remote.folderId}';
}

class _LibraryTransactionPlan {
  _LibraryTransactionPlan(this.id, this.notebooks, this.folders) {
    final orders = [
      ...notebooks.map((p) => p.order),
      ...folders.map((p) => p.order),
    ];
    final hasAfter = orders.contains(NativeCausalOrder.after);
    outcome =
        orders.contains(NativeCausalOrder.concurrent) ||
            (hasAfter && orders.contains(NativeCausalOrder.before))
        ? NoteSyncBusinessOutcome.retainedConflict
        : hasAfter
        ? NoteSyncBusinessOutcome.applied
        : NoteSyncBusinessOutcome.superseded;
  }
  final String id;
  final List<_LibraryNotePlan> notebooks;
  final List<_LibraryFolderPlan> folders;
  late NoteSyncBusinessOutcome outcome;
  String? reason;
  bool get applying => outcome == NoteSyncBusinessOutcome.applied;
  Iterable<String> get changedObjects sync* {
    for (final p in notebooks) {
      if (p.order == NativeCausalOrder.after) yield p.objectId;
    }
    for (final p in folders) {
      if (p.order == NativeCausalOrder.after) yield p.objectId;
    }
  }

  void retain(String why) {
    outcome = NoteSyncBusinessOutcome.retainedConflict;
    reason = why;
  }
}

extension NoteLibrarySyncBusiness on NoteSyncBusiness {
  bool _sameNotebookContent(NoteSyncProjection? a, NoteSyncProjection? b) {
    return _sameProjection(
      a,
      b,
      ignoreFolders: true,
      ignoreAssetFilenames: true,
    );
  }

  bool _sameFolder(NoteFolder? a, NoteFolder? b) => a == null || b == null
      ? a == null && b == null
      : listEquals(encodeJson(a.toJson()), encodeJson(b.toJson()));

  Future<_LibraryNotePlan> _planLibraryNote(
    NoteSyncMessage message,
    NoteSyncIncomingBatch batch,
    LibrarySyncCatalog catalog,
  ) async {
    final repo = repository;
    final read = catalog.notebooks.containsKey(message.noteId)
        ? await repo.readCommittedSyncNote(
            message.noteId,
            shouldContinue: () => true,
          )
        : null;
    if (read == null && catalog.notebooks.containsKey(message.noteId)) {
      throw const StoreConflictException(message: '同步准备期间资料库已改变');
    }
    final local = await _projection(read);
    var head = await repo.syncHead(message.noteId);
    var selected = head == null
        ? null
        : await repo.readSyncRevision(head.contentId);
    if (head != null && selected == null) {
      throw const FormatException('同步当前修订正文缺失');
    }
    if ((selected != null &&
            (head!.businessEpoch != catalog.businessEpoch ||
                !_sameNotebookContent(selected.projection, local))) ||
        (selected == null && local != null)) {
      selected = await _retainLocal(
        noteId: message.noteId,
        epoch: catalog.businessEpoch,
        head: head,
        previous: selected,
        read: read,
        projection: local,
      );
      head = await repo.syncHead(message.noteId);
    }
    NoteSyncProjection? base;
    if (message.kind == NoteSyncMessageKind.delta) {
      final body = await repo.readSyncRevision(
        NoteSyncRevision.contentIdFor(message.noteId, message.baseRevisionId!),
      );
      if (body == null ||
          body.deleted ||
          sdk.compare(body.message.version, message.parents.single) !=
              NativeCausalOrder.equal) {
        throw const NoteSyncBaseMissingException();
      }
      base = body.projection;
    }
    final incoming = message.kind == NoteSyncMessageKind.delete
        ? null
        : message.materialize(
            base: base,
            actualBaseRevisionId: message.baseRevisionId,
            receivedAttachments: batch.attachments,
          );
    final remote = NoteSyncRevision.fromMessage(message, projection: incoming);
    final order = selected == null
        ? NativeCausalOrder.after
        : sdk.compare(message.version, selected.message.version);
    if (order == NativeCausalOrder.equal &&
        remote.contentId != selected!.contentId) {
      throw const StoreConflictException(message: '同一笔记版本引用了不同修订');
    }
    return _LibraryNotePlan(
      remote,
      selected,
      head,
      read,
      order,
      _sameNotebookContent(local, incoming),
    );
  }

  Future<_LibraryFolderPlan> _planLibraryFolder(
    NoteFolderSyncMessage message,
    LibrarySyncCatalog catalog,
  ) async {
    final repo = repository;
    final local = catalog.folders[message.folderId];
    var head = await repo.syncFolderHead(message.folderId);
    var selected = head == null
        ? null
        : await repo.readSyncFolderRevision(head.contentId);
    if (head != null && selected == null) {
      throw const FormatException('同步当前文件夹修订正文缺失');
    }
    if ((selected != null &&
            (head!.businessEpoch != catalog.businessEpoch ||
                !_sameFolder(selected.message.folder, local))) ||
        (selected == null && local != null)) {
      final version = <String, int>{...?selected?.message.version};
      final next = (version[replicaId] ?? 0) + 1;
      if (next > 9007199254740991) throw StateError('同步副本计数已达上限');
      version[replicaId] = next;
      final parents = [if (selected != null) selected.message.version];
      final id = newId('folder-revision');
      selected = NoteFolderSyncRevision.fromMessage(
        local == null
            ? NoteFolderSyncMessage.delete(
                folderId: message.folderId,
                revisionId: id,
                version: version,
                parents: parents,
              )
            : NoteFolderSyncMessage.upsert(
                folder: local,
                revisionId: id,
                version: version,
                parents: parents,
              ),
      );
      await repo.saveSyncFolderRevision(
        update: NoteFolderSyncRevisionUpdate(
          revision: selected,
          expectedHead: head,
          selectHead: true,
        ),
        expectedBusinessEpoch: catalog.businessEpoch,
        expectedRestoreEpoch: catalog.restoreEpoch,
        expectedFolder: local,
      );
      head = await repo.syncFolderHead(message.folderId);
    }
    final remote = NoteFolderSyncRevision.fromMessage(message);
    final order = selected == null
        ? NativeCausalOrder.after
        : sdk.compare(message.version, selected.message.version);
    if (order == NativeCausalOrder.equal &&
        remote.contentId != selected!.contentId) {
      throw const StoreConflictException(message: '同一文件夹版本引用了不同修订');
    }
    return _LibraryFolderPlan(
      remote,
      selected,
      head,
      order,
      _sameFolder(local, message.folder),
    );
  }

  /// Only the business planner lives here. Scheduling, routing, persistent
  /// delivery and causal comparison continue to use the shared SDK.
  Future<void> _applyLibrary(NoteSyncIncomingBatch batch) async {
    final message = NoteLibrarySyncMessage.decode(batch.payload);
    final ids = [
      for (final t in message.transactions)
        for (final n in t.notebooks) n.noteId,
    ];
    await NoteSyncEditorGuard.forRepository(
      repository,
    ).withSavedEditors(ids, () async {
      if (await lookup(batch.key) != null) return;
      final catalog = await repository.captureSyncCatalog();
      if (batch.key.businessEpoch != catalog.businessEpoch ||
          batch.key.replicaId != replicaId ||
          batch.key.applicationId != applicationId ||
          batch.key.spaceId != spaceId) {
        throw const StoreConflictException(message: '同步空间、代次或副本身份已改变');
      }
      final plans = <_LibraryTransactionPlan>[];
      for (final t in message.transactions) {
        final notes = <_LibraryNotePlan>[], folders = <_LibraryFolderPlan>[];
        for (final n in t.notebooks) {
          notes.add(await _planLibraryNote(n, batch, catalog));
        }
        for (final f in t.folders) {
          folders.add(await _planLibraryFolder(f, catalog));
        }
        plans.add(_LibraryTransactionPlan(t.id, notes, folders));
      }
      _retainAssetCollisions(plans, catalog);
      // Validate all eligible transactions together, so a notebook may refer to
      // a folder created later in the envelope. Remove only involved branches
      // and recheck their dependants; unrelated transactions remain usable.
      while (true) {
        final notes = Map<String, NotebookCatalogEntry>.of(catalog.notebooks);
        final folders = Map<String, NoteFolder>.of(catalog.folders);
        for (final t in plans.where((p) => p.applying)) {
          for (final p in t.notebooks.where(
            (p) => p.order == NativeCausalOrder.after,
          )) {
            if (p.remote.deleted) {
              notes.remove(p.remote.noteId);
              continue;
            }
            final note = p.remote.projection!.toSnapshot().notebooks.single;
            notes[note.id] = NotebookCatalogEntry({
              ...note.toJson(),
              'pageIds': note.pages.map((p) => p.id).toList(),
            }, note.pages.where((p) => !p.automaticBlank).length);
          }
          for (final p in t.folders.where(
            (p) => p.order == NativeCausalOrder.after,
          )) {
            final folder = p.remote.message.folder;
            if (folder == null) {
              folders.remove(p.remote.folderId);
            } else {
              folders[folder.id] = folder;
            }
          }
        }
        try {
          validateLibrarySyncTopology(notebooks: notes, folders: folders);
          break;
        } on LibrarySyncTopologyConflict catch (error) {
          final involved = plans
              .where(
                (p) =>
                    p.applying &&
                    p.changedObjects.any(error.objectIds.contains),
              )
              .toList();
          if (involved.isEmpty) rethrow;
          for (final plan in involved) {
            plan.retain('topology');
          }
        }
      }
      final refs = <String>{};
      final facts = <Map<String, dynamic>>[];
      for (final t in plans) {
        final objects = <Map<String, dynamic>>[];
        for (final p in t.notebooks) {
          refs.add(p.remote.contentId);
          if (p.selected != null) refs.add(p.selected!.contentId);
          objects.add({
            'objectId': p.objectId,
            'remoteContentId': p.remote.contentId,
            'selectedContentId': p.selected?.contentId,
            'order': p.order.name,
          });
        }
        for (final p in t.folders) {
          refs.add(p.remote.contentId);
          if (p.selected != null) refs.add(p.selected!.contentId);
          objects.add({
            'objectId': p.objectId,
            'remoteContentId': p.remote.contentId,
            'selectedContentId': p.selected?.contentId,
            'order': p.order.name,
          });
        }
        facts.add({
          'id': t.id,
          'outcome': t.outcome.name,
          if (t.reason != null) 'reason': t.reason,
          'objects': objects,
        });
      }
      final sortedRefs = refs.toList()..sort();
      final result = NoteSyncCommitReceipt(
        key: batch.key,
        receipt: encodeJson({
          'format': 'dongrannote.library-applied',
          'schemaVersion': 1,
          'sourceDeviceId': batch.sourceDeviceId,
          'observedAtMillis': DateTime.now().toUtc().millisecondsSinceEpoch,
          'transactions': facts,
          'revisionContentIds': sortedRefs,
        }),
      );
      await repository.commitLibrarySyncApplication(
        checkpoint: catalog,
        result: result,
        notebooks: [
          for (final t in plans)
            for (final p in t.notebooks)
              LibrarySyncNoteChange(
                update: NoteSyncRevisionUpdate(
                  revision: p.remote,
                  expectedHead: p.head,
                  selectHead: t.applying && p.order == NativeCausalOrder.after,
                ),
                localRead: p.read,
                applyToLibrary:
                    t.applying &&
                    p.order == NativeCausalOrder.after &&
                    !p.sameContent,
              ),
        ],
        folders: [
          for (final t in plans)
            for (final p in t.folders)
              LibrarySyncFolderChange(
                update: NoteFolderSyncRevisionUpdate(
                  revision: p.remote,
                  expectedHead: p.head,
                  selectHead: t.applying && p.order == NativeCausalOrder.after,
                ),
                applyToLibrary:
                    t.applying &&
                    p.order == NativeCausalOrder.after &&
                    !p.sameContent,
              ),
        ],
      );
    });
  }

  void _retainAssetCollisions(
    List<_LibraryTransactionPlan> plans,
    LibrarySyncCatalog catalog,
  ) {
    final proposed =
        <String, ({AssetRecord asset, _LibraryTransactionPlan plan})>{};
    for (final t in plans.where((p) => p.applying).toList()) {
      for (final p in t.notebooks.where(
        (p) => p.order == NativeCausalOrder.after,
      )) {
        for (final a
            in p.remote.projection?.toSnapshot().assets.values ??
                <AssetRecord>[]) {
          final old = catalog.assets[a.id];
          if (old != null && (old.sha256 != a.sha256 || old.size != a.size)) {
            t.retain('asset-identity');
          }
          final other = proposed[a.id];
          if (other != null &&
              (other.asset.sha256 != a.sha256 || other.asset.size != a.size)) {
            t.retain('asset-identity');
            other.plan.retain('asset-identity');
          } else {
            proposed[a.id] = (asset: a, plan: t);
          }
        }
      }
    }
  }
}
