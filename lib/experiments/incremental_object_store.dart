import 'dart:collection';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../core/models.dart';
import '../data/store_contract.dart';
import '../data/page_model_store.dart';
import 'weak_identity_support.dart';

class _ObjectRef {
  const _ObjectRef(this.hash, this.length);
  final String hash;
  final int length;
}

/// Stable hash never changes when the referent is collected. A dead key only
/// equals itself; unrelated collected objects must never become cache hits.
class _WeakObjectKey {
  _WeakObjectKey(NoteObject object)
    : reference = WeakReference(object),
      hashCode = identityHashCode(object);
  final WeakReference<NoteObject> reference;
  @override
  final int hashCode;
  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! _WeakObjectKey || hashCode != other.hashCode) return false;
    final target = reference.target;
    return target != null && identical(target, other.reference.target);
  }
}

/// Experimental typed object persistence. NEVER used by a production factory.
/// Exclusively owns one immutable snapshot/CAS backing instance.
class IncrementalObjectStore implements PageModelStore, StoreRecoveryInfo {
  IncrementalObjectStore._(
    this.backing,
    this.cacheLimit,
    this.cacheEncodedBytes,
    this.recordLimit,
    bool enableIdentityCache,
  ) : _weakCacheSupported = weakIdentityCacheSupported && enableIdentityCache;
  final SnapshotKeyValueStore backing;
  final bool _weakCacheSupported;
  final int cacheLimit, cacheEncodedBytes, recordLimit;
  int get cacheEntryCount => _cache.length;
  int get cacheByteCount => _cache.values.fold<int>(0, (n, r) => n + r.length);
  static const prefix = '_dn_objects_v1/';
  static const format = 'dongran-object-store-v1';
  static const version = 2001;
  static const maxRecord = 96 * 1024 * 1024;
  static const maxObjects = 20000;
  static const maxCacheEncodedBytes = 16 * 1024 * 1024;
  static const maxBatchBytes = 128 * 1024 * 1024;
  final LinkedHashMap<_WeakObjectKey, _ObjectRef> _cache = LinkedHashMap();
  Future<void> _queue = Future<void>.value();
  bool _closed = false, _closing = false;
  int lastEncodedObjects = 0,
      lastSubmittedBytes = 0,
      lastWrittenObjectRecords = 0;
  @override
  String? get recoveryWarning => backing is StoreRecoveryInfo
      ? (backing as StoreRecoveryInfo).recoveryWarning
      : null;
  static Future<IncrementalObjectStore> open(
    SnapshotKeyValueStore backing, {
    required bool enableExperimentalWrites,
    int cacheLimit = 1024,
    int cacheEncodedBytes = maxCacheEncodedBytes,
    int recordLimit = maxRecord,
    bool enableIdentityCache = true,
  }) async {
    if (!enableExperimentalWrites ||
        cacheLimit < 1 ||
        cacheLimit > 20000 ||
        cacheEncodedBytes < 1 ||
        cacheEncodedBytes > maxCacheEncodedBytes ||
        recordLimit < 128 ||
        recordLimit > maxRecord) {
      throw ArgumentError('Explicit opt-in and bounded cache required');
    }
    final result = IncrementalObjectStore._(
      backing,
      cacheLimit,
      cacheEncodedBytes,
      recordLimit,
      enableIdentityCache,
    );
    final catalog = await backing.read('catalog');
    if (catalog == null) {
      throw StateError('Initialize a raw repository before opt-in');
    }
    result._logicalCatalog(catalog);
    result._registry(catalog);
    if (result._map(catalog)['version'] == 1 &&
        (await backing.keys()).any((k) => k.startsWith(prefix))) {
      throw const FormatException('Reserved namespace collision');
    }
    return result;
  }

  String _marker(String key) =>
      '${prefix}page/${base64Url.encode(utf8.encode(key))}';
  String _hash(List<int> bytes) => sha256.convert(bytes).toString();
  Uint8List _json(Object value) =>
      Uint8List.fromList(utf8.encode(jsonEncode(value)));
  Map<String, dynamic> _map(Uint8List bytes) {
    if (bytes.length > recordLimit) throw const FormatException('Record limit');
    final value = jsonDecode(utf8.decode(bytes));
    if (value is! Map) throw const FormatException('Expected object record');
    return value.cast<String, dynamic>();
  }

  void _key(String key) {
    if (key.startsWith(prefix)) throw ArgumentError('Reserved object key');
  }

  void _check() {
    if (_closed || _closing) throw StateError('Store closing or closed');
  }

  Future<T> _serial<T>(Future<T> Function() action) {
    final r = _queue.then((_) => action());
    _queue = r.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return r;
  }

  Uint8List _logicalCatalog(Uint8List bytes) {
    final value = _map(bytes);
    if (value['version'] == 1 && !value.containsKey('objectStoreFormat')) {
      return bytes;
    }
    if (value['version'] != version ||
        value['objectStoreFormat'] != format ||
        value['logical'] is! String) {
      throw const FormatException('Unsupported object-store catalog');
    }
    final raw = base64.decode(value['logical'] as String);
    if (_hash(raw) != value['logicalHash'] || _map(raw)['version'] != 1) {
      throw const FormatException('Logical catalog corruption');
    }
    return raw;
  }

  Map<String, String> _registry(Uint8List catalog) {
    final value = _map(catalog);
    if (value['version'] == 1) return {};
    if (value['version'] != version || value['objectStoreFormat'] != format) {
      throw const FormatException('Unsupported object-store catalog');
    }
    final generation = value['generation'], pages = value['pages'];
    if (generation is! int ||
        generation < 1 ||
        generation >= 9007199254740991 ||
        pages is! Map ||
        pages.entries.any(
          (e) =>
              e.key is! String ||
              !(e.key as String).startsWith('page/') ||
              e.value is! String ||
              !RegExp(r'^[a-f0-9]{64}$').hasMatch(e.value as String),
        )) {
      throw const FormatException('Invalid object page registry');
    }
    return pages.cast<String, String>();
  }

  @override
  Future<Uint8List?> read(String key) => _serial(() async {
    _check();
    _key(key);
    final raw = await backing.read(key);
    if (key == 'catalog') return raw == null ? null : _logicalCatalog(raw);
    if (!key.startsWith('page/')) return raw;
    final catalog = await backing.read('catalog');
    if (catalog == null) throw const FormatException('Missing catalog');
    final expected = _registry(catalog)[key];
    final marker = await backing.read(_marker(key));
    if (expected == null) {
      if (marker != null) {
        throw const FormatException('Unexpected object page marker');
      }
      return raw;
    }
    if (marker == null || marker.length > 1024) {
      throw const FormatException('Missing object page marker');
    }
    final tag = _map(marker);
    if (tag['version'] != 1 || tag['manifestHash'] != expected) {
      throw const FormatException('Object page marker mismatch');
    }
    if (raw == null || _hash(raw) != expected) {
      throw const FormatException('Missing or corrupt page manifest');
    }
    final manifest = _map(raw), refs = manifest['refs'];
    if (manifest['format'] != format ||
        manifest['page'] is! Map ||
        refs is! List ||
        refs.length > maxObjects) {
      throw const FormatException('Invalid object manifest');
    }
    final objects = <Map<String, dynamic>>[];
    var total = raw.length;
    for (final id in refs) {
      if (id is! String || !RegExp(r'^[a-f0-9]{64}$').hasMatch(id)) {
        throw const FormatException('Invalid object reference');
      }
      final bytes = await backing.read('${prefix}record/$id');
      if (bytes == null || _hash(bytes) != id) {
        throw const FormatException('Missing or corrupt object');
      }
      total += bytes.length;
      if (total > recordLimit) {
        throw const FormatException('Logical page limit');
      }
      objects.add(_map(bytes));
    }
    final page = Map<String, dynamic>.from(manifest['page'] as Map)
      ..['objects'] = objects;
    NotePage.fromJson(
      page,
    ); // Validate object IDs, page geometry and model shape.
    return _json(page);
  });
  @override
  Future<List<String>> keys() => _serial(() async {
    _check();
    return (await backing.keys()).where((k) => !k.startsWith(prefix)).toList();
  });

  /// Reject raw page writes: callers must supply immutable models to avoid
  /// serializing every stroke merely to discover which object changed.
  @override
  Future<void> commit(
    Map<String, Uint8List> writes, {
    Set<String> deletes = const {},
  }) => commitPages({}, records: writes, deletes: deletes);
  @override
  Future<void> commitPages(
    Map<String, NotePage> pages, {
    Map<String, Uint8List> records = const {},
    Set<String> deletes = const {},
  }) {
    final pageSnapshot = Map<String, NotePage>.of(pages);
    final bytes = {
      for (final e in records.entries) e.key: Uint8List.fromList(e.value),
    };
    final removed = Set<String>.of(deletes);
    return _serial(() => _commit(pageSnapshot, bytes, removed));
  }

  Future<void> _commit(
    Map<String, NotePage> pages,
    Map<String, Uint8List> records,
    Set<String> removed,
  ) async {
    _check();
    lastEncodedObjects = 0;
    lastWrittenObjectRecords = 0;
    lastSubmittedBytes = 0;
    for (final k in [...pages.keys, ...records.keys, ...removed]) {
      _key(k);
    }
    if (pages.keys.any((k) => !k.startsWith('page/')) ||
        records.keys.any((k) => k.startsWith('page/')) ||
        removed.contains('catalog')) {
      throw ArgumentError(
        'Typed pages required; catalog gate cannot be deleted',
      );
    }
    final catalog = await backing.read('catalog');
    if (catalog == null) throw StateError('Missing catalog');
    final registry = _registry(catalog),
        staged = <String, Uint8List>{...records};
    for (final key in removed.toList()) {
      registry.remove(key);
      if (key.startsWith('page/')) removed.add(_marker(key));
    }
    if (pages.length > 128 ||
        pages.values.fold<int>(0, (n, p) => n + p.objects.length) >
            maxObjects) {
      throw const FormatException('Batch object/page limit');
    }
    var stagedBytes = staged.values.fold<int>(0, (n, b) => n + b.length);
    if (stagedBytes > maxBatchBytes) {
      throw const FormatException('Batch byte limit');
    }
    final learned = LinkedHashMap<NoteObject, _ObjectRef>.identity();
    for (final entry in pages.entries) {
      final page = entry.value;
      final emptyPage = page.copyWith(objects: const []).toJson();
      NotePage.fromJson(
        emptyPage,
      ); // Validate metadata before any object preparation.
      final metadata = Map<String, dynamic>.of(emptyPage)..remove('objects');
      if (!page.width.isFinite ||
          !page.height.isFinite ||
          page.width < 1 ||
          page.height < 1 ||
          page.width > 20000 ||
          page.height > 20000) {
        throw const FormatException('Invalid page geometry');
      }
      if (page.objects.length > maxObjects ||
          page.objects.map((o) => o.id).toSet().length != page.objects.length) {
        throw const FormatException('Object count or duplicate ID');
      }
      final refs = <String>[];
      var total = 0;
      for (final object in page.objects) {
        var reference =
            learned[object] ??
            (_weakCacheSupported ? _cache[_WeakObjectKey(object)] : null);
        if (reference == null) {
          final json = object.toJson();
          NoteObject.fromJson(json);
          final bytes = _json(json);
          lastEncodedObjects++;
          final hash = _hash(bytes);
          final key = '${prefix}record/$hash';
          // Existing immutable records (e.g. undo) are reused without rewriting.
          final existing = staged[key] ?? await backing.read(key);
          if (existing == null) {
            stagedBytes += bytes.length;
            if (stagedBytes > maxBatchBytes) {
              throw const FormatException('Batch byte limit');
            }
            staged[key] = bytes;
            lastWrittenObjectRecords++;
          } else if (_hash(existing) != hash) {
            throw const FormatException('Existing immutable object corrupt');
          }
          reference = _ObjectRef(hash, bytes.length);
        }
        total += reference.length;
        if (total > recordLimit) {
          throw const FormatException('Logical page limit');
        }
        learned[object] = reference;
        refs.add(reference.hash);
      }
      final manifest = _json({
        'format': format,
        'page': metadata,
        'refs': refs,
      });
      if (manifest.length > 8 * 1024 * 1024) {
        throw const FormatException('Manifest limit');
      }
      if (total + manifest.length > recordLimit) {
        throw const FormatException('Logical page limit');
      }
      stagedBytes += manifest.length;
      if (stagedBytes > maxBatchBytes) {
        throw const FormatException('Batch byte limit');
      }
      staged[entry.key] = manifest;
      registry[entry.key] = _hash(manifest);
      staged[_marker(entry.key)] = _json({
        'version': 1,
        'manifestHash': _hash(manifest),
      });
    }
    final logical = _logicalCatalog(records['catalog'] ?? catalog);
    final generation = (_map(catalog)['generation'] as int? ?? 0) + 1;
    if (generation >= 9007199254740991) {
      throw StateError('Generation exhausted');
    }
    staged['catalog'] = _json({
      'version': version,
      'objectStoreFormat': format,
      'generation': generation,
      'logical': base64.encode(logical),
      'logicalHash': _hash(logical),
      'pages': registry,
    });
    if (staged['catalog']!.length > recordLimit) {
      throw const FormatException('Physical catalog limit');
    }
    lastSubmittedBytes = staged.values.fold(0, (n, b) => n + b.length);
    if (lastSubmittedBytes > maxBatchBytes) {
      throw const FormatException('Batch byte limit');
    }
    await backing.commit(staged, deletes: removed);
    if (!_weakCacheSupported) return;
    _cache.removeWhere((key, _) => key.reference.target == null);
    for (final e in learned.entries) {
      final key = _WeakObjectKey(e.key);
      _cache.remove(key);
      _cache[key] = e.value;
    }
    var cacheBytes = _cache.values.fold<int>(0, (n, r) => n + r.length);
    while (_cache.length > cacheLimit || cacheBytes > cacheEncodedBytes) {
      cacheBytes -= _cache.values.first.length;
      _cache.remove(_cache.keys.first);
    }
  }

  @override
  Future<void> close() => _serial(() async {
    if (_closed) return;
    _closing = true;
    await backing.close();
    _closed = true;
    _cache.clear();
  });
}
