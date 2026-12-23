import 'dart:typed_data';

/// Disposable acceleration only: a miss or failure never changes authoritative data.
abstract interface class DerivedCache {
  Future<Uint8List?> get(String key, String version);

  /// Metadata-only scheduling hint; get still verifies the complete entry.
  Future<bool> containsVersion(String key, String version);
  Future<void> put(String key, String version, Uint8List data);
  Future<void> remove(String key);
  Future<void> retainKeys(Set<String> keys);
  Future<void> close();
}

abstract interface class DerivedCacheProvider {
  DerivedCache get derivedCache;
}

const derivedCacheMaxBytes = 128 * 1024 * 1024;
const derivedCacheMaxEntryBytes = 32 * 1024 * 1024;
