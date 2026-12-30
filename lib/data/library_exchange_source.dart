part of 'library_repository.dart';

/// A single committed generation, without preferences, drafts or local history.
class LibraryExchangeInventory {
  LibraryExchangeInventory._({
    required this.removed,
    required Map<String, String> versions,
    required Map<String, Set<String>> dependencies,
    required Map<String, AssetRecord> assets,
    required this.catalogRevision,
    required this.restoreEpoch,
  }) : versions = Map.unmodifiable(versions),
       dependencies = Map.unmodifiable(dependencies),
       assets = Map.unmodifiable(assets);

  final Map<String, String> versions;
  final Set<String> removed;
  final Map<String, Set<String>> dependencies;
  final Map<String, AssetRecord> assets;
  final int catalogRevision;
  final int restoreEpoch;
}

typedef _PageExchange = ({String version, Set<String> dependencies});

/// Internal optimistic-read restart, distinct from a physical store conflict.
class _ExchangeGenerationChanged implements Exception {
  const _ExchangeGenerationChanged();
}

extension LibraryExchangeSource on LibraryRepository {
  String _selectionKey(String scope) =>
      'exchange/v1/peers/${base64Url.encode(utf8.encode(scope))}';

  Future<Map<String, String>> exchangePeers(String scope) => _ordered(() async {
    final data = await store.read(_selectionKey(scope));
    return data == null
        ? <String, String>{}
        : decodeJsonMap(data).cast<String, String>();
  });

  Future<void> selectExchangePeers(String scope, Map<String, String> peers) =>
      _ordered(() => store.commit({_selectionKey(scope): encodeJson(peers)}));
  // Record only deliberate page removals, never omissions from a scan. The
  // ledger holds identifiers, not content. A restored page clears its marker.
  Future<Set<String>> _removedPages() async {
    final bytes = await store.read('exchange/v1/removed-pages');
    return bytes == null
        ? <String>{}
        : (jsonDecode(utf8.decode(bytes)) as List).cast<String>().toSet();
  }

  /// Created by the explicit exchange-enablement path, never by enumeration.
  /// Replacement restore removes this local identity with the other exchange
  /// records; a later enablement then creates a new replica.
  Future<String> exchangeReplicaId() => _ordered(() async {
    const key = 'exchange/v1/replica';
    final bytes = await store.read(key);
    await _validateRead();
    if (bytes != null) {
      final id = utf8.decode(bytes);
      if (id.isEmpty) throw const FormatException('同步副本标识为空');
      return id;
    }
    final id = newId('replica');
    await _commit({key: Uint8List.fromList(utf8.encode(id))});
    return id;
  });

  /// Scope is the caller's exact installation/replica combination, encoded as
  /// one reversible path component without introducing separators.
  String exchangeReceiptKey(String scope) {
    if (scope.isEmpty) throw ArgumentError.value(scope, 'scope', '不能为空');
    final encoded = base64Url.encode(utf8.encode(scope)).replaceAll('=', '');
    return 'exchange/v1/receipt/$encoded';
  }

  Future<String?> exchangeReceipt(String scope) {
    final key = exchangeReceiptKey(scope);
    return _ordered(() async {
      final bytes = await store.read(key);
      await _validateRead();
      return bytes == null ? null : utf8.decode(bytes);
    });
  }

  bool _exchangeCurrent(int revision, int epoch) =>
      !_closed &&
      !_idle.stopping &&
      revision == _exchangeRevision &&
      epoch == _restoreEpoch;

  void _checkExchangeGeneration(int revision, int epoch) {
    if (_closed || _idle.stopping) throw StateError('Repository is closed');
    if (!_exchangeCurrent(revision, epoch)) {
      throw const _ExchangeGenerationChanged();
    }
  }

  Future<Uint8List> _encodeExchangePage(NotePage page) async => kIsWeb
      ? (await encodePagesCooperatively([page]))[page.id]!
      : (await compute(_encodePagesWorker, [page]))[page.id]!;

  /// Only committed models participate. Cold pages are read one at a time;
  /// their digest and asset references survive in memory, their bodies do not.
  Future<LibraryExchangeInventory> exchangeInventory() async {
    while (true) {
      // Join a cold scan only after earlier saves have left the writer queue.
      // Never await that scan inside the queue: it borrows it one page at a time.
      final result = await _ordered(() async {
        final cached = _exchangeInventory;
        if (cached != null) {
          await _validateRead();
          return (inventory: cached, scan: null);
        }
        final scan = _exchangeScan ??= _scanExchange(
          _exchangeRevision,
          _restoreEpoch,
        ).whenComplete(() => _exchangeScan = null);
        return (inventory: null, scan: scan);
      });
      try {
        return result.inventory ?? await result.scan!;
      } on _ExchangeGenerationChanged {
        // A local save won the race. Reuse unchanged page roots and re-enumerate.
        await yieldPageWork();
      }
    }
  }

  Future<LibraryExchangeInventory> _scanExchange(
    int revision,
    int epoch,
  ) async {
    final folders = _folders.values.toList();
    final records = _notes.values.toList();
    final versions = <String, String>{};
    final dependencies = <String, Set<String>>{};
    final assets = <String, AssetRecord>{};
    final pageKeys = <String>{};
    final budget = _WorkSlice();
    for (final folder in folders) {
      final key = 'folder/${folder.id}';
      versions[key] = await contentDigest(encodeJson(folder.toJson()));
      dependencies[key] = folder.parentId == null
          ? const {}
          : Set.unmodifiable({'folder/${folder.parentId}'});
    }
    for (final record in records) {
      final entry = record.entry;
      final key = 'notebook/${entry.id}';
      versions[key] = record.exchangeVersion ??= await contentDigest(
        encodeJson(entry.toMetadata()),
      );
      dependencies[key] = Set.unmodifiable({
        if (entry.folderId != null) 'folder/${entry.folderId}',
        for (final pageId in entry.pageIds) 'page/${entry.id}/$pageId',
      });
      for (var index = 0; index < entry.pageIds.length; index++) {
        final pageKey = 'page/${entry.id}/${entry.pageIds[index]}';
        pageKeys.add(pageKey);
        _checkExchangeGeneration(revision, epoch);
        final id = entry.pageIds[index];
        final known = record.pageVersions ??= {};
        var cached = known[id];
        if (cached == null) {
          final page = await _ordered(() async {
            _checkExchangeGeneration(revision, epoch);
            return _readCancellablePage(
              entry,
              index,
              () => _exchangeCurrent(revision, epoch),
            );
          });
          _checkExchangeGeneration(revision, epoch);
          if (page == null) throw FormatException('已提交页面缺失：$pageKey');
          final version = await contentDigest(await _encodeExchangePage(page));
          _checkExchangeGeneration(revision, epoch);
          cached = (
            version: version,
            dependencies: page.assetIds.isEmpty
                ? const {}
                : Set.unmodifiable(page.assetIds.map((id) => 'asset/$id')),
          );
          known[id] = cached;
        }
        versions[pageKey] = cached.version;
        dependencies[pageKey] = cached.dependencies;
        for (final assetKey in cached.dependencies) {
          final id = assetKey.substring('asset/'.length);
          if (assets.containsKey(id)) continue;
          final asset = _assets[id];
          if (asset == null) throw FormatException('笔记引用缺失资源：$id');
          assets[id] = asset;
          versions[assetKey] = asset.sha256;
          dependencies[assetKey] = const {};
        }
        if (budget.expired) await budget.yieldToUI();
      }
    }
    return await _ordered(() async {
      _checkExchangeGeneration(revision, epoch);
      final removed = await _removedPages();
      await _validateRead();
      _checkExchangeGeneration(revision, epoch);
      return _exchangeInventory = LibraryExchangeInventory._(
        removed: Set.unmodifiable(removed..removeAll(pageKeys)),
        versions: versions,
        dependencies: dependencies,
        assets: assets,
        catalogRevision: revision,
        restoreEpoch: epoch,
      );
    });
  }

  /// Returns the exact native JSON or original asset bytes advertised above.
  /// A changed generation or version asks the caller to obtain a new inventory.
  Future<Uint8List> readExchangeObject(
    String key,
    String expectedVersion,
  ) async {
    // The final read barrier below validates both this inventory and its body.
    final inventory = _exchangeInventory ?? await exchangeInventory();
    const changed = StoreConflictException(message: '笔记内容已更新，请重新读取交换目录。');
    if (inventory.versions[key] != expectedVersion) throw changed;
    final revision = inventory.catalogRevision, epoch = inventory.restoreEpoch;
    try {
      final Uint8List bytes;
      if (key.startsWith('asset/')) {
        _checkExchangeGeneration(revision, epoch);
        // readAsset verifies these bytes against the current record. Bind that
        // same digest to the advertised version instead of hashing twice.
        final id = key.substring('asset/'.length);
        if (_assets[id]?.sha256 != expectedVersion) throw changed;
        final value = await readAsset(id);
        if (value == null) throw changed;
        bytes = value;
      } else {
        final source = await _ordered(() async {
          _checkExchangeGeneration(revision, epoch);
          final parts = key.split('/');
          if (parts.length == 2 && parts.first == 'folder') {
            return (
              bytes: encodeJson(_folders[parts[1]]!.toJson()),
              page: null,
            );
          }
          if (parts.length == 2 && parts.first == 'notebook') {
            return (
              bytes: encodeJson(catalogEntry(parts[1])!.toMetadata()),
              page: null,
            );
          }
          if (parts.length == 3 && parts.first == 'page') {
            final entry = catalogEntry(parts[1])!;
            final page = await _readCancellablePage(
              entry,
              entry.pageIds.indexOf(parts[2]),
              () => _exchangeCurrent(revision, epoch),
            );
            _checkExchangeGeneration(revision, epoch);
            if (page == null) throw changed;
            return (bytes: null, page: page);
          }
          throw ArgumentError.value(key, 'key', '交换对象不存在');
        });
        bytes = source.bytes ?? await _encodeExchangePage(source.page!);
        if (await contentDigest(bytes) != expectedVersion) throw changed;
      }
      return await _ordered(() async {
        _checkExchangeGeneration(revision, epoch);
        await _validateRead();
        _checkExchangeGeneration(revision, epoch);
        return bytes;
      });
    } on _ExchangeGenerationChanged {
      throw changed;
    }
  }
}
