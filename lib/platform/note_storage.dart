import 'package:flutter/foundation.dart' show kIsWeb;

import '../data/derived_cache.dart';
import '../data/library_repository.dart';
import '../data/page_block_store.dart';
import 'note_storage_stub.dart'
    if (dart.library.io) 'note_storage_io.dart'
    as io;
import 'note_storage_usage.dart';

export 'note_storage_usage.dart';

class NoteStorageCleanup {
  const NoteStorageCleanup({this.releasedBytes = 0, this.incomplete = false});

  final int releasedBytes;
  final bool incomplete;
}

String? _root(LibraryRepository repository) {
  final store = repository.store;
  if (kIsWeb || store is! StorePrivateDirectory) return null;
  final path = (store as StorePrivateDirectory).privateDirectoryPath;
  return path == null || path.isEmpty ? null : path;
}

bool canInspectNoteStorage(LibraryRepository repository) =>
    _root(repository) != null;

Future<NoteStorageUsage> readNoteStorage(LibraryRepository repository) {
  final root = _root(repository);
  if (root == null) throw UnsupportedError('此笔记库没有独立存储目录');
  return io.scanNoteStorage(root);
}

Future<NoteStorageCleanup> cleanNoteStorage(
  LibraryRepository repository, {
  bool automatic = false,
}) async {
  // Use the cache owned by the live store: closing the library then waits for
  // the same lock and writer queue even on the first operation after launch.
  final cache = switch (repository.store) {
    PageBlockStore blocks => blocks.derivedCache,
    DerivedCacheProvider provider => provider.derivedCache,
    _ => null,
  };
  if (cache == null || !canInspectNoteStorage(repository)) {
    throw UnsupportedError('此笔记库没有独立缓存');
  }
  if (!automatic) repository.cancelCachePrefetch();
  final released = await io.clearDerivedStorage(cache, automatic: automatic);
  return NoteStorageCleanup(
    releasedBytes: released.releasedBytes,
    incomplete: released.incomplete,
  );
}
