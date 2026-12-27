import 'dart:io';
import 'dart:isolate';

import '../data/derived_cache.dart';
import 'derived_cache_io.dart';
import 'note_storage_usage.dart';

/// Counts file lengths, never opens a journal or reads business content.
Future<NoteStorageUsage> scanNoteStorage(String root) =>
    Isolate.run(() => _scan(root));

Future<bool> _localDirectory(Directory directory) async {
  if (await FileSystemEntity.type(directory.path, followLinks: false) !=
      FileSystemEntityType.directory) {
    return false;
  }
  final expected = directory.absolute.uri.normalizePath().toString();
  final resolved = Directory(await directory.resolveSymbolicLinks()).uri
      .toString();
  return Platform.isWindows
      ? resolved.toLowerCase() == expected.toLowerCase()
      : resolved == expected;
}

Future<NoteStorageUsage> _scan(String root) async {
  final bytes = List<int>.filled(6, 0);
  var incomplete = false;
  final directory = Directory(root).absolute;
  Future<void> visit(
    Directory dir,
    List<String> parts, {
    bool other = false,
  }) async {
    try {
      if (!await _localDirectory(dir)) {
        incomplete = true;
        return;
      }
      await for (final entity in dir.list(followLinks: false)) {
        final name = entity.uri.pathSegments.where((s) => s.isNotEmpty).last;
        final path = [...parts, name];
        try {
          final type = await FileSystemEntity.type(
            entity.path,
            followLinks: false,
          );
          if (type == FileSystemEntityType.directory) {
            await visit(Directory(entity.path), path, other: other);
          } else if (type == FileSystemEntityType.file) {
            final stat = await entity.stat();
            if (stat.type != FileSystemEntityType.file) {
              incomplete = true;
              continue;
            }
            var category = other ? 5 : 0;
            if (!other && path.first == 'derived-cache-v1') {
              category = 4;
            } else if (!other && path.first == 'sync-sdk-v1') {
              if (name == 'journal.sqlite' ||
                  name == 'journal.sqlite-wal' ||
                  name == 'journal.sqlite-shm') {
                category = 1;
              } else if ((path.length >= 4 && path[2] == 'attachments') ||
                  (path.length >= 5 &&
                      path[2] == 'file-delivery-v1' &&
                      path[3] == 'attachments')) {
                category = 2;
              } else {
                category = 3;
              }
            }
            bytes[category] += stat.size;
          } else {
            // Links and unreadable/disappearing entries are not dereferenced.
            incomplete = true;
          }
        } on FileSystemException {
          incomplete = true;
        }
      }
    } on FileSystemException {
      incomplete = true;
    }
  }

  await visit(directory, []);
  // Only the standard iOS container layout identifies these sibling locations.
  // An overridden or nested store must never cause a parent-wide scan.
  if (Platform.isIOS &&
      directory.uri.pathSegments.where((s) => s.isNotEmpty).last ==
          'lightweight_notes_v1') {
    final support = directory.parent;
    final library = support.parent;
    if (support.uri.pathSegments.where((s) => s.isNotEmpty).last ==
            'Application Support' &&
        library.uri.pathSegments.where((s) => s.isNotEmpty).last == 'Library') {
      for (final extra in [
        Directory('${library.parent.path}/Documents'),
        Directory('${library.parent.path}/tmp'),
        Directory('${library.path}/Caches'),
      ]) {
        try {
          if (await FileSystemEntity.type(extra.path, followLinks: false) !=
              FileSystemEntityType.notFound) {
            await visit(extra, [], other: true);
          }
        } on FileSystemException {
          incomplete = true;
        }
      }
    }
  }
  return NoteStorageUsage(
    libraryBytes: bytes[0],
    journalBytes: bytes[1],
    attachmentBytes: bytes[2],
    syncOtherBytes: bytes[3],
    cacheBytes: bytes[4],
    otherBytes: bytes[5],
    incomplete: incomplete,
  );
}

Future<({int releasedBytes, bool incomplete})> clearDerivedStorage(
  DerivedCache cache, {
  required bool automatic,
}) async {
  if (cache is! FileDerivedCache) {
    throw UnsupportedError('此笔记库没有独立缓存');
  }
  return cache.clearCompleted(automatic: automatic);
}
