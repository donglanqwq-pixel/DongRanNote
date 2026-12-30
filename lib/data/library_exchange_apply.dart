part of 'library_repository.dart';

/// One authenticated transaction. Each change names the recipient's agreed
/// preimage. A null preimage means confirmed absent, not an unknown baseline.
typedef LibraryExchangeChange = ({
  String? previous,
  String version,
  Uint8List bytes,
});

NotePage _decodeExchangePage(Uint8List bytes) =>
    NotePage.fromJson(decodeJsonMap(bytes));

extension LibraryExchangeApply on LibraryRepository {
  /// Return the conflicting keys without applying any part of the transaction.
  /// An empty result is returned only after durable publication or exact replay.
  Future<Set<String>> applyExchange({
    required LibraryExchangeInventory local,
    required Map<String, LibraryExchangeChange> changes,
    Map<String, AssetRecord> media = const {},
    Map<String, String> removedPages = const {},
    Map<String, String?> expectedVersions = const {},
    ({String scope, String id})? receipt,
  }) async {
    // One unfinished transaction per peer. A lost response must not put the
    // already published page back over a subsequent local edit.
    if (receipt != null) {
      if (receipt.id.isEmpty) throw const FormatException('缺少写入凭据');
      if (await exchangeReceipt(receipt.scope) == receipt.id) return <String>{};
    }
    final conflicts = <String>{};
    final notes = <String, Map<String, dynamic>>{};
    final folders = <String, NoteFolder>{};
    final pages = <String, Map<String, NotePage>>{};
    final assets = <String, AssetRecord>{};
    final writes = <String, Uint8List>{};
    final deletes = <String>{};
    final affected = <String>{};
    final validKey = RegExp(
      r'^(?:(?:notebook|asset|folder)/|page/[a-zA-Z0-9_-]{1,128}/)[a-zA-Z0-9_-]{1,128}$',
    );
    for (final entry in removedPages.entries) {
      final key = entry.key;
      if (!key.startsWith('page/') ||
          !validKey.hasMatch(key) ||
          changes.containsKey(key)) {
        throw const FormatException('无效的移除页面');
      }
      if (!local.versions.containsKey(key)) continue;
      if (local.versions[key] != entry.value) conflicts.add(key);
      affected.add(key.split('/')[1]);
      deletes.add(key);
    }
    for (final entry in changes.entries) {
      final key = entry.key;
      if (!validKey.hasMatch(key)) throw const FormatException('同步对象标识无效');
      final change = entry.value;
      final current = local.versions[key];
      if (current == change.version) continue;
      if (current != change.previous) {
        conflicts.add(key);
        continue;
      }
      final bytes = Uint8List.fromList(change.bytes);
      if (await contentDigest(bytes) != change.version) {
        throw const FormatException('同步内容不完整');
      }
      final parts = key.split('/');
      final id = parts[1];
      switch (parts.first) {
        case 'folder':
          final folder = NoteFolder.fromJson(decodeJsonMap(bytes));
          if (folder.id != id) throw const FormatException('文件夹标识不匹配');
          folders[id] = folder;
        case 'notebook':
          final metadata = decodeJsonMap(bytes);
          if (metadata['id'] != id) throw const FormatException('笔记标识不匹配');
          notes[id] = metadata;
          affected.add(id);
        case 'page':
          final page = bytes.length < 65536
              ? _decodeExchangePage(bytes)
              : await compute(_decodeExchangePage, bytes);
          if (page.id != parts.last) throw const FormatException('页面标识不匹配');
          (pages[id] ??= {})[page.id] = page;
          affected.add(id);
        case 'asset':
          final asset = media[id];
          if (asset == null ||
              asset.id != id ||
              asset.size != bytes.length ||
              asset.sha256 != change.version) {
            throw const FormatException('素材与索引不匹配');
          }
          if (_assets[id] case final existing?) {
            if (existing.sha256 != asset.sha256) conflicts.add(key);
          } else {
            assets[id] = asset;
            writes[key] = bytes;
          }
      }
    }
    if (conflicts.isNotEmpty) return conflicts;

    final guard = NotebookEditorGuard.forRepository(this);
    return guard.withSavedEditors(
      affected,
      () => _enqueue(() async {
        if (!identical(_exchangeInventory, local) ||
            affected.any(_unsavedNotebooks.containsKey)) {
          throw const StoreConflictException(message: '本地笔记已更改，请重新核对版本');
        }
        await _validateRead();
        // The SDK can reference already-held dependencies without sending
        // their bodies. They are preconditions just like the changed pages.
        final mismatches = {
          for (final e in expectedVersions.entries)
            if (local.versions[e.key] != e.value) e.key,
        };
        if (mismatches.isNotEmpty) return mismatches;
        if (receipt != null) {
          writes[exchangeReceiptKey(receipt.scope)] = utf8.encode(receipt.id);
        }
        if (affected.isEmpty && folders.isEmpty && assets.isEmpty) {
          if (writes.isNotEmpty) await _commit(writes);
          return <String>{};
        }
        final nextFolders = folders.isEmpty
            ? _folders
            : {..._folders, ...folders};
        final nextAssets = assets.isEmpty ? _assets : {..._assets, ...assets};
        final next = <String, Notebook>{};
        for (final id in affected) {
          final old = _notes.containsKey(id) ? await _loadNotebook(id) : null;
          final metadata = notes[id] ?? catalogEntry(id)?.toMetadata();
          if (metadata == null) throw const FormatException('缺少页面所属笔记');
          final ids = (metadata['pageIds'] as List).cast<String>();
          final prior = {
            for (final p in old?.pages ?? const <NotePage>[]) p.id: p,
          };
          final changed = pages[id] ?? const <String, NotePage>{};
          final retained = ids.toSet();
          if (!retained.containsAll(changed.keys) ||
              prior.keys.any(
                (p) => retained.contains(p) == deletes.contains('page/$id/$p'),
              )) {
            throw const FormatException('页面变动与目录不一致');
          }
          final complete = <NotePage>[];
          for (final pid in ids) {
            final page = changed[pid] ?? prior[pid];
            if (page == null) throw const FormatException('缺少笔记页面');
            complete.add(page);
          }
          next[id] = Notebook.fromMetadata(metadata, complete);
        }
        archiveCodec.validateDocuments(
          next.values,
          nextFolders.values,
          nextAssets,
        );
        final used = next.values.expand(notebookAssetIds).toSet();
        if (!used.containsAll(assets.keys)) {
          throw const FormatException('收到未引用的素材');
        }
        for (final id in used.difference(assets.keys.toSet())) {
          if (!local.versions.containsKey('asset/$id')) await readAsset(id);
        }
        await _publishNotes(
          next,
          folders: nextFolders,
          assets: nextAssets,
          records: writes,
          beforeCommit: () => guard.beforePublish(affected),
        );
        return <String>{};
      }),
    );
  }
}
