import '../data/derived_cache.dart';
import 'note_storage_usage.dart';

Future<NoteStorageUsage> scanNoteStorage(String root) =>
    throw UnsupportedError('此平台没有独立存储目录');

Future<({int releasedBytes, bool incomplete})> clearDerivedStorage(
  DerivedCache cache, {
  required bool automatic,
}) => throw UnsupportedError('此平台没有独立存储目录');
