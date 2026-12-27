import 'dart:typed_data';

/// One commit is an atomic collection of byte records. A partially failed
/// commit must remain invisible, and record data is independent of callers.
abstract interface class KeyValueStore {
  Future<Uint8List?> read(String key);
  Future<List<String>> keys();
  Future<void> commit(
    Map<String, Uint8List> writes, {
    Set<String> deletes = const {},
  });
  Future<void> close();
}

/// Optional keyed batch reads. Results include every requested key (null for
/// missing records), own their byte buffers, and are returned only after the
/// complete read succeeds. This does not provide snapshot-generation semantics.
abstract interface class BatchKeyValueReader {
  Future<Map<String, Uint8List?>> readMany(Iterable<String> keys);
}

/// Optional reads authenticated against the final slash-separated SHA-256
/// component of [key]. A non-null result owns its buffer and has had both its
/// physical content and its logical key-to-content mapping verified during
/// this read. Missing records return null; damaged content or mappings throw.
/// This proof covers stored bytes only, not business metadata or projections.
/// Ordinary [KeyValueStore.read] keeps its existing semantics.
abstract interface class DigestVerifiedKeyValueReader {
  Future<Uint8List?> readVerifiedDigest(String key);
}

/// Batch reader for a single logical page. Implementations may retain bounded
/// physical buffers between its batches; drop the callback after the decode.
/// Each returned buffer is owned and already authenticated against the
/// SHA-256 suffix of its requested object/points key (not just its file).
abstract interface class PageScopedBatchReader implements BatchKeyValueReader {
  Future<Map<String, Uint8List?>> Function(Iterable<String>)
  newVerifiedPageReader();
}

/// Key membership without reading a potentially large record's value.
/// Like reads, membership belongs to the store's observed generation.
abstract interface class StoreKeyLookup {
  Future<bool> containsKey(String key);
}

class StoreConflictException implements Exception {
  const StoreConflictException({this.message});
  final String? message;
  @override
  String toString() => message ?? '另一个标签页已更新笔记库，本次写入未保存。请先导出当前编辑内容，再刷新页面后重试。';
}

abstract interface class StoreRecoveryInfo {
  String? get recoveryWarning;
}

/// Optional private root of the opened provider, for local SDK state belonging
/// to this library. This directory is not backup or exchange content.
abstract interface class StorePrivateDirectory {
  String? get privateDirectoryPath;
}

/// Optional physical cleanup, preserving records referenced by recovery state.
abstract interface class StoreMaintenance {
  Future<int> compact();
}

/// Capability required by opt-in chunk storage: reads belong to one immutable
/// generation; commits atomically compare that generation, publish the whole
/// batch, and advance the instance. A stale writer must throw StoreConflictException.
abstract interface class SnapshotKeyValueStore implements KeyValueStore {}
