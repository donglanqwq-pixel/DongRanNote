import 'dart:async';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../core/serial_queue.dart';
import '../core/models.dart';
import 'library_models.dart';
import 'derived_cache.dart';
import 'import_timeline.dart';
import 'key_value_store.dart' show contentDigest;
import 'note_snapshots.dart';
import 'page_blocks.dart';
import 'page_model_store.dart';
import 'page_record_codec.dart';
import 'page_read_pack.dart';
import 'page_work_yield.dart'
    if (dart.library.js_interop) 'page_work_yield_web.dart';
import 'store_contract.dart';

class _CachedPage {
  const _CachedPage(this.page, this.state);
  final NotePage page;
  final PageBlockState state;
}

typedef _SnapshotPageRead = ({String key, String root, PageBlockState state});

class _TrashReclamationPlan {
  _TrashReclamationPlan(this.catalog, this.keys);
  final Uint8List catalog;
  final List<String> keys;
  int next = 0;
}

class _SnapshotRef {
  _SnapshotRef(this.info, this.signature);
  final NoteSnapshotInfo info;
  final String signature;
  Map<String, dynamic> toJson() => {
    'id': info.id,
    'at': info.createdAt.toIso8601String(),
    'title': info.title,
    'pageCount': info.pageCount,
    'content': signature,
  };
  factory _SnapshotRef.fromJson(String noteId, Map<String, dynamic> json) {
    final id = json['id'] as String;
    final signature = json['content'] as String;
    final count = json['pageCount'] as int;
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(id) ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(signature) ||
        count < 1) {
      throw const FormatException('自动快照索引无效');
    }
    return _SnapshotRef(
      NoteSnapshotInfo(
        id: id,
        noteId: noteId,
        createdAt: DateTime.parse(json['at'] as String).toUtc(),
        title: json['title'] as String,
        pageCount: count,
      ),
      signature,
    );
  }
}

/// Production page storage: immutable sample/object blocks and an atomic root.
/// The logical version-1 catalog and exchange format stay independent of the
/// physical format. Existing pages are converted only when next changed.
class PageBlockStore
    implements
        PageModelStore,
        PageModelReader,
        PageVisibilityReader,
        NoteSnapshotStore,
        StoreReadValidation,
        BatchKeyValueReader,
        StoreKeyLookup,
        StoreRecoveryInfo,
        StorePrivateDirectory,
        StoreMaintenance {
  PageBlockStore._(
    this._backing,
    this._physicalCatalog,
    this._catalog,
    this._roots,
    this._history,
    this._media,
    this._snapshotPolicy,
    this._now,
    this._idleTrashReclamation,
    this._trashReclamationPending,
  );

  static const physicalVersion = 3001;
  static const format = 'dongran-page-blocks-v1';
  static const _existingPageReadBatchSize = 128;
  static const _trashBatchSize = 128;
  static const _trashReclamationKey = 'maintenance/trash-reclamation';
  final KeyValueStore _backing;
  final _codec = const PageBlockCodec();
  Uint8List? _physicalCatalog;
  Map<String, dynamic>? _catalog;
  Map<String, String> _roots;
  Set<String> _changedPageKeys = const {};

  /// Page roots changed by the latest successful commit, including removals.
  Set<String> get changedPageKeys => _changedPageKeys;

  /// Reports disposable page-pack misses or corruption, never authoritative edits.
  void Function(String logicalPageKey)? onPagePackInvalidated;
  Map<String, List<_SnapshotRef>> _history;
  Map<String, String> _media;
  final AutomaticSnapshotPolicy? _snapshotPolicy;
  final DateTime Function() _now;
  final Map<String, _CachedPage> _pages = {};
  // Weak, generation-local proofs from authoritative snapshot reads. A page
  // rebuilt to remap media has a different identity and cannot use its proof.
  Expando<_SnapshotPageRead> _snapshotPageReads = Expando();
  Expando<PageBlockPointSource> _snapshotPointReads = Expando();
  Set<String>? _recordKeys;
  final Map<String, String> _oversizedPackRoots = {};
  final _writes = SerialQueue();
  bool _closed = false, _conflicted = false;
  final bool _idleTrashReclamation;
  bool _trashReclamationPending;
  _TrashReclamationPlan? _trashPlan;

  bool get supportsIdleTrashReclamation =>
      _idleTrashReclamation && derivedCache != null;
  bool get hasPendingTrashReclamation =>
      supportsIdleTrashReclamation && _trashReclamationPending;

  static Future<PageBlockStore> open(
    KeyValueStore backing, {
    AutomaticSnapshotPolicy? snapshots,
    DateTime Function()? now,
    bool idleTrashReclamation = false,
  }) async {
    try {
      final physical = await backing.read('catalog');
      Map<String, dynamic>? logical;
      var roots = <String, String>{};
      var history = <String, List<_SnapshotRef>>{};
      var media = <String, String>{};
      if (physical != null) {
        final json = decodeJsonMap(physical);
        logical = json;
        if (json['version'] == physicalVersion && json['format'] == format) {
          final catalog = (json['catalog'] as Map).cast<String, dynamic>();
          if (catalog['version'] != 1) {
            throw const FormatException('笔记目录版本不受支持');
          }
          logical = catalog;
          roots = (json['pages'] as Map).cast<String, String>();
          media = (json['media'] as Map? ?? {}).cast<String, String>();
          for (final entry in media.entries) {
            if (!RegExp(r'^asset/[^/]+$').hasMatch(entry.key)) {
              throw const FormatException('资源存储键无效');
            }
            _assetKey(entry.value);
          }
          history = {
            for (final entry in (json['history'] as Map? ?? {}).entries)
              entry.key as String: (entry.value as List)
                  .map(
                    (value) => _SnapshotRef.fromJson(
                      entry.key as String,
                      (value as Map).cast<String, dynamic>(),
                    ),
                  )
                  .toList(),
          };
          for (final e in roots.entries) {
            _pageKey(e.key);
            _manifestKey(e.value);
          }
        } else if (json['version'] != 1) {
          throw const FormatException('本地库版本不受支持，请升级应用');
        }
      }
      return PageBlockStore._(
        backing,
        physical,
        logical,
        Map.of(roots),
        history,
        media,
        snapshots,
        now ?? DateTime.now,
        idleTrashReclamation,
        idleTrashReclamation &&
            await backing.read(_trashReclamationKey) != null,
      );
    } on TypeError {
      await backing.close();
      throw const FormatException('分块目录字段无效');
    } catch (_) {
      await backing.close();
      rethrow;
    }
  }

  @override
  String? get recoveryWarning => _backing is StoreRecoveryInfo
      ? (_backing as StoreRecoveryInfo).recoveryWarning
      : null;

  @override
  String? get privateDirectoryPath => _backing is StorePrivateDirectory
      ? (_backing as StorePrivateDirectory).privateDirectoryPath
      : null;

  DerivedCache? get derivedCache => _backing is DerivedCacheProvider
      ? (_backing as DerivedCacheProvider).derivedCache
      : null;

  Iterable<String> get packablePageKeys => List.unmodifiable(_roots.keys);

  String? pageRootFor(String logicalPageKey) => _roots[logicalPageKey];

  /// Called only by the idle coordinator, never by opening or committing pages.
  Future<void> preparePagePack(
    String logicalPageKey, {
    required bool Function() shouldContinue,
  }) async {
    _ensureOpen();
    _pageKey(logicalPageKey);
    final cache = derivedCache;
    final root = _roots[logicalPageKey];
    if (cache == null ||
        root == null ||
        _oversizedPackRoots[logicalPageKey] == root) {
      return;
    }
    bool active() =>
        !_closed &&
        !_conflicted &&
        _roots[logicalPageKey] == root &&
        shouldContinue();
    if (!active()) return;
    final key = 'p/$logicalPageKey';
    try {
      if (await cache.containsVersion(key, root) || !active()) return;
      final records = <String, Uint8List>{};
      var bytes = 9;
      void capture(String key, Uint8List? value) {
        if (!active()) throw const PageReadPackCancelled();
        if (value == null || records.containsKey(key)) return;
        bytes += 6 + key.length + value.length;
        if (bytes > PageReadPack.maxBytes) throw const PageReadPackTooLarge();
        records[key] = value;
      }

      final manifest = await _manifest(root);
      capture(root, manifest);
      final backend = _backing;
      Future<Uint8List?> read(String key) async {
        if (!active()) throw const PageReadPackCancelled();
        final value = await backend.read(key);
        capture(key, value);
        await yieldPageWork();
        if (!active()) throw const PageReadPackCancelled();
        return value;
      }

      Future<Map<String, Uint8List?>> readMany(Iterable<String> keys) async {
        if (!active()) throw const PageReadPackCancelled();
        final values = await (backend as BatchKeyValueReader).readMany(keys);
        for (final entry in values.entries) {
          capture(entry.key, entry.value);
        }
        await yieldPageWork();
        if (!active()) throw const PageReadPackCancelled();
        return values;
      }

      // Do not trust a previous in-memory page or the disposable cache here.
      // The codec validates every source record and the complete ordered graph.
      await _codec.decode(
        manifest,
        read,
        readMany: backend is BatchKeyValueReader ? readMany : null,
        shouldContinue: active,
      );
      if (!active()) return;
      final packed = await PageReadPack.encode(records, active);
      if (!active()) return;
      await cache.put(key, root, packed);
    } on PageBlockReadCancelled {
      return;
    } on PageReadPackCancelled {
      return;
    } on PageReadPackTooLarge {
      if (_roots[logicalPageKey] == root) {
        _oversizedPackRoots[logicalPageKey] = root;
      }
    }
  }

  Future<PageBlockDecoding> _decodeForeground(
    String key,
    String root, {
    bool Function()? shouldContinue,
  }) async {
    DerivedCache? cache;
    try {
      cache = derivedCache;
    } catch (_) {
      return _decodeRoot(root, shouldContinue: shouldContinue);
    }
    if (cache != null) {
      try {
        if (shouldContinue != null && !shouldContinue()) {
          throw const PageBlockReadCancelled();
        }
        final bytes = await cache.get('p/$key', root);
        if (bytes != null) {
          final records = await PageReadPack.decode(
            bytes,
            shouldContinue: shouldContinue,
          );
          final manifest = records[root];
          if (manifest == null ||
              await contentDigest(manifest) != root.split('/').last) {
            throw const FormatException('Read pack root mismatch');
          }
          return await _codec.decode(
            manifest,
            (key) async => records[key],
            shouldContinue: shouldContinue,
            readMany: (keys) async => {
              for (final key in keys) key: records[key],
            },
          );
        }
        if (shouldContinue == null) onPagePackInvalidated?.call(key);
      } on PageReadPackCancelled {
        throw const PageBlockReadCancelled();
      } on PageBlockReadCancelled {
        rethrow;
      } catch (_) {
        // Cache failures never turn a readable authoritative page into an error.
        try {
          await cache.remove('p/$key');
        } catch (_) {}
        onPagePackInvalidated?.call(key);
      }
    }
    return _decodeRoot(root, shouldContinue: shouldContinue);
  }

  void _ensureOpen() {
    if (_closed) throw StateError('Store is closed');
    if (_conflicted) throw const StoreConflictException();
  }

  static void _pageKey(String key) {
    if (!RegExp(r'^page/[^/]+/[^/]+$').hasMatch(key)) {
      throw const FormatException('页面存储键无效');
    }
  }

  static void _manifestKey(String key) {
    if (!RegExp('^${PageBlockCodec.prefix}page/[0-9a-f]{64}\$').hasMatch(key)) {
      throw const FormatException('页面索引引用无效');
    }
  }

  static bool _equal(Uint8List? a, Uint8List? b) {
    if (a == null || b == null) return a == null && b == null;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  Future<Uint8List> _manifest(String ref) async {
    _manifestKey(ref);
    final bytes = await _backing.read(ref);
    if (bytes == null || await contentDigest(bytes) != ref.split('/').last) {
      throw const FormatException('页面索引缺失或摘要不匹配');
    }
    return bytes;
  }

  static String _snapshotKey(String id) =>
      '${PageBlockCodec.prefix}snapshot/$id';

  static String _assetRef(String digest) =>
      '${PageBlockCodec.prefix}asset/$digest';
  static void _assetKey(String key) {
    if (!RegExp('^${PageBlockCodec.prefix}asset/[0-9a-f]{64}\$')
        .hasMatch(key)) {
      throw const FormatException('原始资源块引用无效');
    }
  }

  Future<Uint8List> _assetBlock(String ref) async {
    _assetKey(ref);
    final backend = _backing;
    final verified = backend is DigestVerifiedKeyValueReader;
    final bytes = verified
        ? await (backend as DigestVerifiedKeyValueReader).readVerifiedDigest(
            ref,
          )
        : await backend.read(ref);
    if (bytes == null ||
        (!verified && await contentDigest(bytes) != ref.split('/').last)) {
      throw const FormatException('原始资源块缺失或校验失败');
    }
    return bytes;
  }

  /// Verify business metadata against the current media mapping, then reuse
  /// the content authentication performed by the ordinary asset read.
  /// Legacy ID-keyed resources still require their full metadata digest check.
  Future<Uint8List> readAsset(AssetRecord asset) async {
    _ensureOpen();
    final key = 'asset/${asset.id}';
    final ref = _media[key];
    if (ref != null && ref != _assetRef(asset.sha256)) {
      throw FormatException('资源缺失或摘要校验失败：${asset.filename}');
    }
    final bytes = await read(key);
    if (bytes == null ||
        bytes.length != asset.size ||
        (ref == null && await contentDigest(bytes) != asset.sha256)) {
      throw FormatException('资源缺失或摘要校验失败：${asset.filename}');
    }
    return bytes;
  }

  @override
  Future<NoteSnapshotReader> openNoteSnapshot(
    String noteId,
    String snapshotId,
  ) => _openSnapshot(noteId, snapshotId);

  Future<_SnapshotReader> _openSnapshot(
    String noteId,
    String snapshotId,
  ) async {
    _ensureOpen();
    final refs = (_history[noteId] ?? []).where((r) => r.info.id == snapshotId);
    if (refs.isEmpty) throw StateError('自动快照已清理或不存在');
    final ref = refs.first;
    final proofs = _snapshotPageReads;
    final points = _snapshotPointReads;
    final json = await _snapshotRecord(ref);
    return _SnapshotReader(this, ref, json, proofs, points);
  }

  @override
  Future<Uint8List> readNoteSnapshotAsset(
    String noteId,
    String snapshotId,
    String assetId,
  ) async => (await openNoteSnapshot(noteId, snapshotId)).readAsset(assetId);

  @override
  Future<NoteSnapshotContent> readNoteSnapshot(
    String noteId,
    String snapshotId,
  ) async {
    final reader = await openNoteSnapshot(noteId, snapshotId);
    return NoteSnapshotContent(await reader.readNotebook(), reader.assets);
  }

  Future<Map<String, dynamic>> _snapshotRecord(_SnapshotRef ref) async {
    final bytes = await _backing.read(_snapshotKey(ref.info.id));
    if (bytes == null || sha256.convert(bytes).toString() != ref.info.id) {
      throw const FormatException('自动快照缺失或校验失败');
    }
    final json = decodeJsonMap(bytes);
    if (json['version'] != 1 ||
        (json['note'] as Map)['id'] != ref.info.noteId ||
        json['createdAt'] != ref.info.createdAt.toIso8601String()) {
      throw const FormatException('自动快照元数据无效');
    }
    return json;
  }

  @override
  Future<List<NoteSnapshotInfo>> listNoteSnapshots(String noteId) async {
    _ensureOpen();
    final result = <NoteSnapshotInfo>[];
    for (final ref in (_history[noteId] ?? []).reversed) {
      final json = await _snapshotRecord(ref);
      final note = (json['note'] as Map).cast<String, dynamic>();
      final count = note['visiblePageCount'] as int?;
      final visible = count != null && count >= 0 && count <= ref.info.pageCount
          ? count
          : (await _visibleSnapshotRoots(ref, json)).length;
      result.add(_visibleSnapshotInfo(ref.info, visible));
    }
    // Restores can create protection records after a device clock change.
    // Display wall-clock order without changing retention or journal order.
    result.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return List.unmodifiable(result);
  }

  NoteSnapshotInfo _visibleSnapshotInfo(NoteSnapshotInfo info, int count) =>
      NoteSnapshotInfo(
        id: info.id,
        noteId: info.noteId,
        createdAt: info.createdAt,
        title: info.title,
        pageCount: count,
      );

  /// Read page headers only when the catalog contains automatic writing space.
  /// Keep the full immutable snapshot intact for whole-notebook restoration.
  Future<Map<String, String>> _visibleSnapshotRoots(
    _SnapshotRef ref,
    Map<String, dynamic> json,
  ) async {
    final metadata = (json['note'] as Map).cast<String, dynamic>();
    final ids = (metadata['pageIds'] as List).cast<String>();
    final roots = (json['pages'] as Map).cast<String, String>();
    if (ids.isEmpty ||
        ids.toSet().length != ids.length ||
        roots.length != ids.length ||
        ids.length != ref.info.pageCount) {
      throw const FormatException('自动快照页面索引无效');
    }
    final visible = <String, String>{};
    final allVisible = metadata['visiblePageCount'] == ids.length;
    for (final id in ids) {
      final key = 'page/${ref.info.noteId}/$id';
      _pageKey(key);
      final root = roots[key];
      if (root == null) throw const FormatException('自动快照页面索引缺失');
      _manifestKey(root);
      if (allVisible || !_codec.automaticBlank(await _manifest(root))) {
        visible[id] = root;
      }
    }
    return visible;
  }

  @override
  Future<NoteSnapshotPreview> readNoteSnapshotPreview(
    String noteId,
    String snapshotId,
  ) async {
    final reader = await _openSnapshot(noteId, snapshotId);
    final ref = reader.ref;
    final pageRoots = await _visibleSnapshotRoots(ref, reader.json);
    final ids = pageRoots.keys.toList();
    final currentBytes = await _backing.read('notebook/$noteId');
    final currentIds = <String>{};
    if (currentBytes != null) {
      final current = decodeJsonMap(currentBytes);
      final all = (current['pageIds'] as List).cast<String>();
      for (final id in all) {
        final key = 'page/$noteId/$id';
        if (current['visiblePageCount'] == all.length ||
            // This exact immutable header was already validated above and is
            // visible in the snapshot; do not fetch and parse it a second time.
            (pageRoots[id] != null && pageRoots[id] == _roots[key]) ||
            await readPageAutomaticBlank(key) != true) {
          currentIds.add(id);
        }
      }
    }
    _ensureOpen();
    return NoteSnapshotPreview(
      info: _visibleSnapshotInfo(ref.info, ids.length),
      pageIds: ids,
      pageRoots: pageRoots,
      assets: reader.assets,
      addedPageIds: ids.toSet().difference(currentIds),
      changedPageIds: {
        for (final id in ids)
          if (currentIds.contains(id) &&
              _roots['page/$noteId/$id'] != pageRoots[id])
            id,
      },
      removedPageIds: currentIds.difference(ids.toSet()),
    );
  }

  Future<PageBlockDecoding> _decodeRoot(
    String ref, {
    bool Function()? shouldContinue,
    bool foregroundRead = false,
  }) async {
    final backend = _backing;
    final manifest = await _manifest(ref);
    return _codec.decode(
      manifest,
      backend.read,
      shouldContinue: shouldContinue,
      foregroundRead: foregroundRead,
      verifiedSource: backend is PageScopedBatchReader
          ? backend as PageScopedBatchReader
          : null,
      readMany: backend is BatchKeyValueReader
          ? (backend as BatchKeyValueReader).readMany
          : null,
    );
  }

  /// Integrity inspection bypasses both editor identities and derived packs.
  Future<NotePage?> readDurablePage(String key) async {
    _ensureOpen();
    _pageKey(key);
    final root = _roots[key];
    if (root != null) return (await _decodeRoot(root)).page;
    return _legacyPage(key);
  }

  Future<NotePage?> _legacyPage(String key) async {
    final bytes = await _backing.read(key);
    return bytes == null
        ? null
        : NotePage.fromJson(await decodePageRecordAsync(bytes));
  }

  @override
  Future<bool?> readPageAutomaticBlank(String key) async {
    _ensureOpen();
    _pageKey(key);
    final root = _roots[key];
    if (root != null) return _codec.automaticBlank(await _manifest(root));
    final bytes = await _backing.read(key);
    if (bytes == null) return null;
    final json = await decodePageRecordAsync(bytes);
    return json['automaticBlank'] as bool? ?? false;
  }

  /// A bounded caller-owned read; does not populate the editor identity cache.
  Future<NotePage?> readPageForMaintenance(
    String key, {
    required bool Function() shouldContinue,
  }) => _readPage(key, shouldContinue: shouldContinue);

  @override
  Future<NotePage?> readPage(String key) => _readPage(key);

  Future<NotePage?> _readPage(
    String key, {
    bool Function()? shouldContinue,
  }) async {
    _ensureOpen();
    _pageKey(key);
    if (shouldContinue != null && !shouldContinue()) return null;
    final cached = _pages[key];
    if (cached != null) return cached.page;
    final root = _roots[key];
    bool active() =>
        !_closed && !_conflicted && _roots[key] == root && shouldContinue!();
    try {
      final decoded = root == null
          ? null
          : await _decodeForeground(
              key,
              root,
              shouldContinue: shouldContinue == null ? null : active,
            );
      final page = decoded?.page ?? await _legacyPage(key);
      if (shouldContinue != null) return active() ? page : null;
      _ensureOpen();
      // Foreground reads retry a superseded generation; borrowed reads cancel.
      if (_roots[key] != root) return await readPage(key);
      if (decoded != null) {
        _pages[key] = _CachedPage(decoded.page, decoded.state);
      }
      return page;
    } on PageBlockReadCancelled {
      if (shouldContinue == null) rethrow;
      return null;
    }
  }

  @override
  Future<Uint8List?> read(String key) async {
    _ensureOpen();
    if (key == 'catalog') {
      return _catalog == null ? null : encodeJson(_catalog!);
    }
    if (key.startsWith(PageBlockCodec.prefix)) {
      throw ArgumentError('Internal storage key');
    }
    if (_roots.containsKey(key)) {
      // Integrity checks deliberately verify durable records instead of cache.
      return encodeJson((await readDurablePage(key))!.toJson());
    }
    final media = _media[key];
    if (media != null) return _assetBlock(media);
    return _backing.read(key);
  }

  @override
  Future<Map<String, Uint8List?>> readMany(Iterable<String> keys) async {
    _ensureOpen();
    final requested = keys.toSet();
    if (requested.any((key) => key.startsWith(PageBlockCodec.prefix))) {
      throw ArgumentError('Internal storage key');
    }
    final direct = requested
        .where(
          (key) =>
              key != 'catalog' &&
              !_roots.containsKey(key) &&
              !_media.containsKey(key),
        )
        .toList();
    final backend = _backing;
    final values = backend is BatchKeyValueReader
        ? await (backend as BatchKeyValueReader).readMany(direct)
        : <String, Uint8List?>{
            for (final key in direct) key: await backend.read(key),
          };
    final result = <String, Uint8List?>{};
    for (final key in requested) {
      result[key] = values.containsKey(key) ? values[key] : await read(key);
    }
    _ensureOpen();
    return result;
  }

  @override
  Future<bool> containsKey(String key) async {
    _ensureOpen();
    if (key.startsWith(PageBlockCodec.prefix)) {
      throw ArgumentError('Internal storage key');
    }
    if (key == 'catalog') return _catalog != null;
    if (_roots.containsKey(key) || _media.containsKey(key)) return true;
    final backend = _backing;
    final found = backend is StoreKeyLookup
        ? await (backend as StoreKeyLookup).containsKey(key)
        : (await backend.keys()).contains(key);
    _ensureOpen();
    return found;
  }

  @override
  Future<List<String>> keys() async {
    _ensureOpen();
    final physicalKeys = await _backing.keys();
    _recordKeys = physicalKeys.toSet();
    return {
      ...physicalKeys.where((k) => !k.startsWith(PageBlockCodec.prefix)),
      ..._roots.keys,
      ..._media.keys,
    }.toList();
  }

  @override
  Future<void> validateRead() async {
    _ensureOpen();
    // Pin the local generation before crossing the read transaction. A local
    // commit may publish while this read is suspended; that cancels its caller
    // rather than marking this writable store as externally conflicted.
    final expected = _physicalCatalog;
    final actual = await _backing.read('catalog');
    _ensureOpen();
    if (!identical(expected, _physicalCatalog)) {
      throw const PageBlockReadCancelled();
    }
    if (!_equal(actual, expected)) {
      // A backing commit can finish before its local publication continuation.
      // Let the serialized writer publish before classifying the mismatch.
      await _writes.settled;
      _ensureOpen();
      if (!identical(expected, _physicalCatalog)) {
        throw const PageBlockReadCancelled();
      }
      _conflicted = true;
      throw const StoreConflictException();
    }
  }

  Future<T> _serialize<T>(Future<T> Function() action) => _writes.run(() {
    _ensureOpen();
    return action();
  });

  @override
  Future<void> commit(
    Map<String, Uint8List> writes, {
    Set<String> deletes = const {},
  }) => commitPages(const {}, records: writes, deletes: deletes);

  @override
  Future<void> commitPages(
    Map<String, NotePage> pages, {
    Map<String, Uint8List> records = const {},
    Set<String> deletes = const {},
    bool scheduleTrashReclamation = false,
  }) => commitLibrary(
    pages,
    records,
    deletes,
    scheduleTrashReclamation: scheduleTrashReclamation,
  );

  @override
  Future<String> commitNoteRestore(
    String noteId,
    Map<String, NotePage> pages, {
    required Map<String, Uint8List> records,
    Set<String> deletes = const {},
  }) async =>
      (await commitLibrary(pages, records, deletes, protectNoteId: noteId))!;

  /// The repository transfers its fresh catalog projection to this transaction.
  /// It must not retain mutable references. Ordinary byte-store callers still
  /// use [commitPages], which detaches their bytes before entering the queue.
  Future<String?> commitLibrary(
    Map<String, NotePage> pages,
    Map<String, Uint8List> records,
    Set<String> deletes, {
    Map<String, dynamic>? catalog,
    String? protectNoteId,
    bool scheduleTrashReclamation = false,
  }) {
    // Detach mutable caller data once, before waiting for the previous writer.
    final typed = Map.of(pages);
    final copied = {
      for (final e in records.entries) e.key: Uint8List.fromList(e.value),
    };
    final removed = Set.of(deletes);
    return _serialize(
      () => _commitPages(
        typed,
        copied,
        removed,
        catalog: catalog,
        protectNoteId: protectNoteId,
        scheduleTrashReclamation: scheduleTrashReclamation,
      ),
    );
  }

  Future<String?> _commitPages(
    Map<String, NotePage> pages,
    Map<String, Uint8List> records,
    Set<String> deletes, {
    Map<String, dynamic>? catalog,
    String? protectNoteId,
    bool scheduleTrashReclamation = false,
  }) async {
    var changesGraph =
        catalog != null ||
        pages.isNotEmpty ||
        protectNoteId != null ||
        scheduleTrashReclamation;
    for (final key in pages.keys.followedBy(records.keys).followedBy(deletes)) {
      changesGraph |=
          key == 'catalog' ||
          key.startsWith('page/') ||
          key.startsWith('asset/') ||
          key.startsWith('notebook/');
      if (key.startsWith(PageBlockCodec.prefix) ||
          key == _trashReclamationKey) {
        throw ArgumentError('Internal storage key');
      }
    }
    if (deletes.contains('catalog')) {
      throw ArgumentError('Cannot remove catalog');
    }
    if (pages.keys.any(records.containsKey)) {
      throw ArgumentError('Duplicate page write');
    }
    if (!changesGraph) {
      // Drafts, reading position and receipts do not change the page graph.
      // Keep the exact catalog in the transaction for IndexedDB's stale-tab CAS.
      if (_physicalCatalog case final physical?) records['catalog'] = physical;
      await _commitRecords(records, deletes);
      _changedPageKeys = const {};
      return null;
    }
    for (final key
        in records.keys.where((k) => k.startsWith('page/')).toList()) {
      pages[key] = NotePage.fromJson(
        await decodePageRecordAsync(records.remove(key)!),
      );
    }
    final encoded = records.remove('catalog');
    final logical =
        catalog ?? (encoded == null ? _catalog : decodeJsonMap(encoded));
    if (logical == null) {
      if (pages.isNotEmpty) {
        throw StateError('A catalog is required for a page commit');
      }
      await _commitRecords(records, deletes);
      return null;
    }
    if (logical['version'] != 1) throw const FormatException('笔记目录版本不受支持');
    // Keep the published indexes intact until the backing transaction succeeds.
    Map<String, String>? editedRoots, editedMedia;
    String? pageRoot(String key) => (editedRoots ?? _roots)[key];
    final touchedPages = <String>{
      ...pages.keys,
      ...deletes.where((key) => key.startsWith('page/')),
    };
    final liveNotes = (logical['notebooks'] as List).cast<String>().toSet();
    final history = {
      for (final e in _history.entries)
        if (liveNotes.contains(e.key)) e.key: e.value,
    };
    final replacingFromBackup = records.containsKey('recovery/backup');
    final adopted = <String, _CachedPage>{};
    final notebookKeys = records.keys
        .where((k) => k.startsWith('notebook/'))
        .toList();
    final staged = records;
    final removed = Set<String>.of(deletes);
    final checked = <String>{};

    Future<void> stage(String key, Uint8List bytes) async {
      if (checked.contains(key)) return;
      if (replacingFromBackup) {
        // Native reads reject corrupt/missing blobs before returning bytes.
        // A verified replacement supplies the complete graph, so write it
        // directly rather than making repair depend on reading broken data.
        staged[key] = bytes;
        checked.add(key);
        return;
      }
      // One inventory per open generation, not one missing-record transaction
      // per newly imported block. Existing keys are still read and compared so
      // explicit writes can repair damaged records. Successful commits maintain
      // the inventory; failed commits never publish their staged keys.
      final known = _recordKeys ??= (await _backing.keys()).toSet();
      final old = known.contains(key) ? await _backing.read(key) : null;
      if (!_equal(old, bytes)) staged[key] = bytes;
      checked.add(key);
    }

    Future<void> stagePage(PageBlockEncoding encoded, String ref) async {
      final candidates = {...encoded.records, ref: encoded.manifest};
      final backend = _backing;
      if (replacingFromBackup || backend is! BatchKeyValueReader) {
        for (final entry in candidates.entries) {
          await stage(entry.key, entry.value);
        }
        return;
      }
      final known = _recordKeys ??= (await _backing.keys()).toSet();
      final existing = <String>[];
      for (final entry in candidates.entries) {
        if (checked.contains(entry.key)) continue;
        if (known.contains(entry.key)) {
          existing.add(entry.key);
        } else {
          staged[entry.key] = entry.value;
          checked.add(entry.key);
        }
      }
      // Keep read transactions bounded and discard each group's buffers before
      // reading the next. Only freshly encoded page candidates participate;
      // assets, snapshots, decoding and other backends retain their contracts.
      for (
        var start = 0;
        start < existing.length;
        start += _existingPageReadBatchSize
      ) {
        final end = start + _existingPageReadBatchSize;
        final keys = existing.sublist(
          start,
          end < existing.length ? end : existing.length,
        );
        final old = await (backend as BatchKeyValueReader).readMany(keys);
        for (final key in keys) {
          final bytes = candidates[key]!;
          if (!_equal(old[key], bytes)) staged[key] = bytes;
          checked.add(key);
        }
      }
    }

    // Keep catalog order in snapshot signatures. Build the lookup only when
    // a bulk commit actually captures media, never for ordinary ink saves.
    late final originals = (logical['assets'] as List).cast<Map>();
    late final positions = {
      for (final (i, asset) in originals.indexed) asset['id']: i,
    };
    List<Map> selectAssets(Map<String, dynamic> source, Set<String> ids) {
      if (ids.isEmpty) return const [];
      if (!identical(source, logical) || notebookKeys.length < 2) {
        return (source['assets'] as List)
            .cast<Map>()
            .where((a) => ids.contains(a['id']))
            .toList();
      }
      final indices = ids.map((id) => positions[id]).nonNulls.toList()..sort();
      return [for (final i in indices) originals[i]];
    }

    Future<String?> capture(
      String noteId,
      Map<String, dynamic> metadata,
      Map<String, dynamic> catalog, {
      bool force = false,
    }) async {
      final policy = _snapshotPolicy;
      if (!force && policy == null) return null;
      final list = history[noteId] ?? const <_SnapshotRef>[];
      final now = _now().toUtc();
      if (!force &&
          list.isNotEmpty &&
          now.difference(list.last.info.createdAt) < policy!.interval) {
        return null;
      }
      String signatureFor(Map<String, String> pageRoots, List assets) => sha256
          .convert(
            encodeJson({
              'title': metadata['title'],
              'pages': pageRoots,
              'assets': {
                for (final a in assets) (a as Map)['id'] as String: a['sha256'],
              },
            }),
          )
          .toString();
      // An immutable page root has exactly the same asset references on
      // each read. Reuse the last snapshot's verified inventory on a cold
      // metadata commit instead of decoding every stroke to rediscover it.
      if (list.isNotEmpty && !replacingFromBackup && !force) {
        final previous = await _snapshotRecord(list.last);
        final priorPages = previous['pages'] as Map;
        final ids = (metadata['pageIds'] as List).cast<String>();
        final current = <String, String>{
          for (final id in ids)
            'page/$noteId/$id': ?pageRoot('page/$noteId/$id'),
        };
        if (current.length == ids.length &&
            current.length == priorPages.length &&
            current.entries.every((e) => e.value == priorPages[e.key])) {
          final needed = (previous['assets'] as List)
              .map((a) => (a as Map)['id'] as String)
              .toSet();
          final assets = selectAssets(catalog, needed);
          if (signatureFor(current, assets) == list.last.signature) return null;
        }
      }
      final pageRoots = <String, String>{};
      final assetsNeeded = <String>{};
      for (final id in (metadata['pageIds'] as List).cast<String>()) {
        final key = 'page/$noteId/$id';
        var ref = pageRoot(key);
        NotePage? page;
        if (ref == null) {
          final bytes = await _backing.read(key);
          if (bytes == null) throw FormatException('自动快照页面缺失：$id');
          page = NotePage.fromJson(await decodePageRecordAsync(bytes));
          final encoded = await _codec.encodeCooperatively(page);
          ref =
              '${PageBlockCodec.prefix}page/${await contentDigest(encoded.manifest)}';
          await stagePage(encoded, ref);
          (editedRoots ??= Map.of(_roots))[key] = ref;
          touchedPages.add(key);
          removed.add(key);
          adopted[key] = _CachedPage(page, encoded.state);
        } else {
          page = adopted[key]?.page ?? _pages[key]?.page;
          // Snapshot creation is infrequent; this validates uncached legacy
          // graph data rather than trusting metadata alone.
          page ??= (await _decodeRoot(ref)).page;
        }
        pageRoots[key] = ref;
        assetsNeeded.addAll(page.assetIds);
      }
      final assets = selectAssets(catalog, assetsNeeded);
      if (assets.length != assetsNeeded.length) {
        throw const FormatException('自动快照资源元数据缺失');
      }
      final signature = signatureFor(pageRoots, assets);
      if (list.isNotEmpty && list.last.signature == signature) {
        if (!force) return null;
        final prior = await _snapshotRecord(list.last);
        if (_equal(encodeJson(prior['note']), encodeJson(metadata))) {
          return list.last.info.id;
        }
      }
      for (final value in assets) {
        final asset = AssetRecord.fromJson(value.cast<String, dynamic>());
        final ref = _assetRef(asset.sha256);
        _assetKey(ref);
        final bytes =
            staged[ref] ??
            await _backing.read(ref) ??
            await _backing.read(
              _media['asset/${asset.id}'] ?? 'asset/${asset.id}',
            );
        if (bytes == null ||
            bytes.length != asset.size ||
            await contentDigest(bytes) != asset.sha256) {
          throw const FormatException('自动快照原始资源缺失或损坏');
        }
        await stage(ref, bytes);
        // Lazily convert legacy originals without retaining a second ID-keyed
        // copy in IndexedDB. Snapshots refer to the immutable content address.
        (editedMedia ??= Map.of(_media))['asset/${asset.id}'] = ref;
        removed.add('asset/${asset.id}');
      }
      final bytes = encodeJson({
        'version': 1,
        'createdAt': now.toIso8601String(),
        'note': metadata,
        'pages': pageRoots,
        'assets': assets,
      });
      final id = sha256.convert(bytes).toString();
      await stage(_snapshotKey(id), bytes);
      final updated = [
        ...list,
        _SnapshotRef(
          NoteSnapshotInfo(
            id: id,
            noteId: noteId,
            createdAt: now,
            title: metadata['title'] as String,
            pageCount: pageRoots.length,
          ),
          signature,
        ),
      ];
      final max = policy?.maxPerNotebook;
      history[noteId] = max != null && updated.length > max
          ? [
              for (final index in policy!.retainedIndices([
                for (final ref in updated) ref.info.createdAt,
              ]))
                updated[index],
            ]
          : updated;
      return id;
    }

    String? protectedSnapshotId;
    if (protectNoteId != null) {
      if (!liveNotes.contains(protectNoteId)) throw StateError('笔记不存在');
      final before = await _backing.read('notebook/$protectNoteId');
      if (before == null || _catalog == null) throw StateError('当前笔记未保存');
      protectedSnapshotId = await capture(
        protectNoteId,
        decodeJsonMap(before),
        _catalog!,
        force: true,
      );
    }

    for (final key in deletes) {
      if (_roots.containsKey(key)) (editedRoots ??= Map.of(_roots)).remove(key);
      if (_media.containsKey(key)) (editedMedia ??= Map.of(_media)).remove(key);
    }
    for (final key
        in records.keys.where((k) => k.startsWith('asset/')).toList()) {
      if (!RegExp(r'^asset/[^/]+$').hasMatch(key)) {
        throw const FormatException('资源存储键无效');
      }
      final bytes = records.remove(key)!;
      final ref = _assetRef(await contentDigest(bytes));
      await stage(ref, bytes);
      (editedMedia ??= Map.of(_media))[key] = ref;
      removed.add(key);
    }
    for (final e in pages.entries) {
      _pageKey(e.key);
      if (e.key.split('/').last != e.value.id) {
        throw const FormatException('页面标识不匹配');
      }
      final verified = protectNoteId == null
          ? null
          : _snapshotPageReads[e.value];
      if (verified != null && verified.key == e.key) {
        // Bytes were already validated from the backing store under this
        // catalog. Its snapshot pins the root and the normal CAS still applies.
        (editedRoots ??= Map.of(_roots))[e.key] = verified.root;
        adopted[e.key] = _CachedPage(e.value, verified.state);
      } else {
        markImportPhase('page.encode');
        // Remapped snapshot objects keep their immutable point-list identity.
        // Reuse only samples verified in this generation; metadata and IDs
        // remain fresh, and ordinary explicit writes retain their repair path.
        final reusedPoints = <List<InkPoint>, PageBlockPointSource>{};
        if (!replacingFromBackup) {
          for (final object in e.value.storedObjects) {
            final source = _snapshotPointReads[object.points];
            if (source != null) reusedPoints[object.points] = source;
          }
        }
        final encoded = await _codec.encodeCooperatively(
          e.value,
          previous: replacingFromBackup ? null : _pages[e.key]?.state,
          reusedPoints: reusedPoints,
        );
        final ref =
            '${PageBlockCodec.prefix}page/${await contentDigest(encoded.manifest)}';
        markImportPhase('page.stage');
        await stagePage(encoded, ref);
        (editedRoots ??= Map.of(_roots))[e.key] = ref;
        // Decode only on reopen; retain the exact immutable objects passed in.
        adopted[e.key] = _CachedPage(e.value, encoded.state);
      }
      // Remove an old whole-page record atomically with publishing its blocks.
      removed.add(e.key);
    }
    for (final key in notebookKeys) {
      final id = key.substring('notebook/'.length);
      if (liveNotes.contains(id) && id != protectNoteId) {
        await capture(id, decodeJsonMap(records[key]!), logical);
      }
    }
    final roots = editedRoots ?? _roots;
    final media = editedMedia ?? _media;
    final reclamationPending =
        _trashReclamationPending || scheduleTrashReclamation;
    final physical = encodeJson({
      'version': physicalVersion,
      'format': format,
      'catalog': logical,
      'pages': roots,
      'media': media,
      'history': history,
    });
    staged['catalog'] = physical;
    if (scheduleTrashReclamation) {
      staged[_trashReclamationKey] = Uint8List.fromList(const [1]);
    }
    await _commitRecords(staged, removed);
    _catalog = logical;
    _physicalCatalog = physical;
    _trashReclamationPending = reclamationPending;
    _trashPlan = null;
    _snapshotPageReads = Expando();
    _snapshotPointReads = Expando();
    _changedPageKeys = Set.unmodifiable(
      touchedPages.where((key) => _roots[key] != roots[key]),
    );
    _roots = roots;
    _history = history;
    _media = media;
    for (final key in deletes) {
      _pages.remove(key);
    }
    _pages.addAll(adopted);
    return protectedSnapshotId;
  }

  Future<void> _commitRecords(
    Map<String, Uint8List> writes,
    Set<String> deletes,
  ) async {
    markImportPhase('storage.commit');
    await _backing.commit(writes, deletes: deletes);
    markImportPhase('storage.done');
    _recordKeys
      ?..removeAll(deletes)
      ..addAll(writes.keys);
  }

  Future<Set<String>> _unreachableRecords({
    bool Function()? shouldContinue,
  }) async {
    void check() {
      if (shouldContinue != null && !shouldContinue()) {
        throw const PageBlockReadCancelled();
      }
    }

    final roots = _roots, history = _history, media = _media;
    final reachable = <String>{};
    final retainedAssets = <String>{
      if (_catalog != null)
        for (final asset in _catalog!['assets'] as List)
          'asset/${(asset as Map)['id']}',
    };
    Future<Uint8List?> retain(String key) async {
      reachable.add(key);
      return _backing.read(key);
    }

    final backend = _backing;
    Future<Map<String, Uint8List?>> retainMany(Iterable<String> keys) {
      reachable.addAll(keys);
      return (backend as BatchKeyValueReader).readMany(keys);
    }

    // Count a shared immutable root once per collection. A new collection
    // must validate it again before deleting any unreachable records.
    final assetSizes = <String, int>{};
    final verifiedPages = <String>{};
    Future<int> verifyAsset(String ref) async {
      check();
      final size = assetSizes[ref];
      if (size != null) return size;
      reachable.add(ref);
      return assetSizes[ref] = (await _assetBlock(ref)).length;
    }

    Future<void> verifyPage(String root) async {
      check();
      if (!verifiedPages.add(root)) return;
      reachable.add(root);
      await _codec.decode(
        await _manifest(root),
        retain,
        readMany: backend is BatchKeyValueReader ? retainMany : null,
        shouldContinue: shouldContinue,
      );
    }

    for (final ref in media.values.toSet()) {
      await verifyAsset(ref);
    }
    for (final root in roots.values) {
      await verifyPage(root);
    }
    for (final list in history.values) {
      for (final ref in list) {
        check();
        final record = await _snapshotRecord(ref);
        reachable.add(_snapshotKey(ref.info.id));
        for (final root
            in (record['pages'] as Map).values.cast<String>().toSet()) {
          await verifyPage(root);
        }
        for (final json in record['assets'] as List) {
          final asset = AssetRecord.fromJson(
            (json as Map).cast<String, dynamic>(),
          );
          final ref = _assetRef(asset.sha256);
          if (await verifyAsset(ref) != asset.size) {
            throw const FormatException('自动快照资源长度不匹配');
          }
        }
      }
    }
    check();
    final keys = await _backing.keys();
    check();
    return keys
        .where(
          (k) =>
              (k.startsWith(PageBlockCodec.prefix) && !reachable.contains(k)) ||
              (k.startsWith('asset/') && !retainedAssets.contains(k)),
        )
        .toSet();
  }

  /// Verify without holding the write queue, then reclaim a bounded batch.
  /// The persisted flag survives close until the last batch commits.
  Future<bool> reclaimTrashStep({
    required bool Function() shouldContinue,
  }) async {
    final physical = _physicalCatalog;
    if (physical == null || !hasPendingTrashReclamation) return true;
    bool active() =>
        !_closed &&
        !_conflicted &&
        _trashReclamationPending &&
        identical(_physicalCatalog, physical) &&
        shouldContinue();
    if (!active()) return false;
    var plan = _trashPlan;
    if (plan == null || !identical(plan.catalog, physical)) {
      try {
        final keys = await _unreachableRecords(shouldContinue: active);
        if (!active()) return false;
        plan = _trashPlan = _TrashReclamationPlan(physical, keys.toList());
      } on PageBlockReadCancelled {
        return false;
      }
    }
    final verified = plan;
    return _serialize(() async {
      if (!active()) return false;
      final batch = verified.keys
          .skip(verified.next)
          .take(_trashBatchSize)
          .toSet();
      final next = verified.next + batch.length;
      final complete = next == verified.keys.length;
      await _commitReclamation(physical, batch, complete: complete);
      verified.next = next;
      return complete;
    });
  }

  Future<void> _commitReclamation(
    Uint8List physical,
    Set<String> garbage, {
    required bool complete,
  }) async {
    final clearMarker = complete && _trashReclamationPending;
    final deletes = clearMarker ? {...garbage, _trashReclamationKey} : garbage;
    // CAS against, and rewrite, exactly the same catalog bytes. Physical
    // reclamation must not make another tab's current notebook stale.
    await _backing.commit({'catalog': physical}, deletes: deletes);
    _recordKeys?.removeAll(deletes);
    if (clearMarker) {
      _trashReclamationPending = false;
      _trashPlan = null;
    }
  }

  // Retired transport records are physical keys. No need to expand the
  // logical directory of every page and original for this one-time cleanup.
  Future<List<String>> legacySyncKeys() async {
    _ensureOpen();
    final keys = _recordKeys ??= (await _backing.keys()).toSet();
    return keys.where((key) => key.startsWith('sync/')).toList();
  }

  /// Drop only old transport entries. Do not re-encode the catalog or create
  /// new notebook revisions in order to remove unrelated auxiliary records.
  Future<void> removeLegacySyncBatch(Set<String> keys, {required bool last}) =>
      _serialize(() async {
        if (keys.isEmpty || keys.any((key) => !key.startsWith('sync/'))) {
          throw ArgumentError('Expected retired transport records');
        }
        final backend = _backing;
        await backend.commit(const {}, deletes: keys);
        _recordKeys?.removeAll(keys);
        if (last && backend is StoreMaintenance) {
          // The previous index also protects blob files. Checkpoint the clean
          // generation before sweeping; shared blobs and live pins stay valid.
          await backend.commit(const {});
          await (backend as StoreMaintenance).compact();
        }
      });

  @override
  Future<int> compact() => _serialize(() async {
    final garbage = await _unreachableRecords();
    if (garbage.isNotEmpty || _trashReclamationPending) {
      final physical = _physicalCatalog;
      if (physical == null) throw StateError('Missing catalog');
      await _commitReclamation(physical, garbage, complete: true);
    }
    final backend = _backing;
    final files = backend is StoreMaintenance
        ? await (backend as StoreMaintenance).compact()
        : 0;
    return garbage.length + files;
  });

  @override
  Future<void> close() async {
    await _writes.settled;
    if (_closed) return;
    await _backing.close();
    _closed = true;
    _pages.clear();
    _recordKeys = null;
    _oversizedPackRoots.clear();
  }
}

class _SnapshotReader implements NoteSnapshotReader {
  _SnapshotReader(this.store, this.ref, this.json, this.proofs, this.points) {
    final indexed = <String, AssetRecord>{};
    for (final value in json['assets'] as List) {
      final asset = AssetRecord.fromJson(
        (value as Map).cast<String, dynamic>(),
      );
      PageBlockStore._assetKey(PageBlockStore._assetRef(asset.sha256));
      if (indexed.containsKey(asset.id)) {
        throw const FormatException('自动快照资源索引重复');
      }
      indexed[asset.id] = asset;
    }
    assets = Map.unmodifiable(indexed);
  }

  final PageBlockStore store;
  final _SnapshotRef ref;
  final Map<String, dynamic> json;
  // A commit retires these proof tables. A read spanning the commit must not
  // populate the new generation with proofs from a previous catalog.
  final Expando<_SnapshotPageRead> proofs;
  final Expando<PageBlockPointSource> points;
  @override
  late final Map<String, AssetRecord> assets;
  late final _metadata = (json['note'] as Map).cast<String, dynamic>();
  late final _ids = (_metadata['pageIds'] as List).cast<String>();

  @override
  Future<Uint8List> readAsset(String id) async {
    store._ensureOpen();
    final asset = assets[id];
    if (asset == null) throw const FormatException('自动快照资源索引缺失');
    final bytes = await store._assetBlock(
      PageBlockStore._assetRef(asset.sha256),
    );
    if (bytes.length != asset.size) throw const FormatException('自动快照资源长度不匹配');
    return bytes;
  }

  @override
  Future<List<String>> visiblePageIds() async =>
      (await store._visibleSnapshotRoots(ref, json)).keys.toList();

  @override
  Future<Notebook> readNotebook() async => Notebook.fromMetadata(_metadata, [
    for (final id in _ids) await _read(id, whole: true),
  ]);

  late final _knownIds = _ids.toSet();

  @override
  Future<NotePage> readPage(
    String id, {
    bool Function()? shouldContinue,
  }) async {
    if (!_knownIds.contains(id)) throw const FormatException('自动快照页面不存在');
    return _read(id, whole: false, shouldContinue: shouldContinue);
  }

  Future<NotePage> _read(
    String id, {
    required bool whole,
    bool Function()? shouldContinue,
  }) async {
    if (shouldContinue != null && !shouldContinue()) {
      throw const PageBlockReadCancelled();
    }
    final key = 'page/${ref.info.noteId}/$id';
    PageBlockStore._pageKey(key);
    final root = (json['pages'] as Map)[key] as String?;
    if (root == null) throw const FormatException('自动快照页面索引缺失');
    PageBlockStore._manifestKey(root);
    final decoded = await store._decodeRoot(
      root,
      shouldContinue: shouldContinue,
      foregroundRead: !whole,
    );
    final page = decoded.page;
    if (page.id != id) throw const FormatException('自动快照页面标识不匹配');
    if (!whole && page.automaticBlank) {
      throw const FormatException('自动补页不属于可取回页面');
    }
    if (!page.assetIds.every(assets.containsKey)) {
      throw const FormatException('自动快照资源索引缺失');
    }
    store._ensureOpen();
    if (shouldContinue != null && !shouldContinue()) {
      throw const PageBlockReadCancelled();
    }
    proofs[page] = (key: key, root: root, state: decoded.state);
    for (final source in decoded.state.pointSources) {
      points[source.points] = source;
    }
    return page;
  }
}
