import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../core/models.dart' show newId;
import '../data/note_sync_profile.dart';
import '../data/store_contract.dart';

/// Provider-local public configuration, outside exchange/backup records.
/// The existing opened store supplies the root; this opens no business writer.
class NoteSyncProfileStore {
  NoteSyncProfileStore.atSdkRoot(String path) : directory = Directory(path);
  NoteSyncProfileStore.forProvider(KeyValueStore provider) {
    final path = provider is StorePrivateDirectory
        ? (provider as StorePrivateDirectory).privateDirectoryPath
        : null;
    if (path == null) throw UnsupportedError('当前笔记库没有原生同步私有目录');
    final base = '$path/sync-sdk-v1/${NoteSyncProfile.applicationId}';
    final pointer = File('$base.active');
    _pointer = pointer;
    if (!pointer.existsSync()) {
      directory = Directory(base);
      return;
    }
    final generation = pointer.readAsStringSync();
    if (!RegExp(r'^sync_[0-9a-z]+_[0-9a-z]+$').hasMatch(generation)) {
      throw const FormatException('本机同步配置格式无效');
    }
    directory = Directory('$base.$generation');
  }

  late final Directory directory;
  File? _pointer;

  /// Switch only after stopping this installation. Retired keys, the journal
  /// and provider data are never copied into the replacement installation.
  Future<void> retire(KeyValueStore provider) async {
    final pointer = _pointer!;
    await pointer.parent.create(recursive: true);
    final lock = await File('${pointer.path}.lock').open(mode: FileMode.append);
    try {
      await lock.lock(FileLock.exclusive);
      if (NoteSyncProfileStore.forProvider(provider).directory.path !=
          directory.path) {
        throw StateError('本机同步安装已变化，请重新打开应用');
      }
      final generation = newId('sync');
      final staged = File('${pointer.path}.$generation');
      await staged.writeAsString(generation, flush: true);
      await staged.rename(pointer.path);
    } finally {
      await lock.close();
    }
  }

  static final _writers = <String, Future<void>>{};
  File get _profile => File('${directory.path}/profile.json');

  Future<NoteSyncProfile?> read() async {
    if (!await _profile.exists()) return null;
    return NoteSyncProfile.fromJson(
      jsonDecode(await _profile.readAsString(encoding: utf8))
          as Map<String, dynamic>,
    );
  }

  /// Call only after the SDK has verified HTTPS and returned its trust pin.
  /// A changed center, issuer or installation never replaces an existing bind.
  Future<void> create(NoteSyncProfile profile) => _write(profile, false);

  /// CAS on the immutable pin/installation, under the same process and file lock.
  Future<void> markKeyPrepared(NoteSyncProfile profile) =>
      _write(profile, true);

  Future<void> _write(NoteSyncProfile profile, bool prepareKey) async {
    final key = directory.absolute.path;
    final previous = _writers[key] ?? Future<void>.value();
    final settled = Completer<void>();
    _writers[key] = settled.future;
    RandomAccessFile? lock;
    File? staged;
    try {
      await previous;
      await directory.create(recursive: true);
      lock = await File('${directory.path}/profile.lock')
          .open(mode: FileMode.append);
      await lock.lock(FileLock.blockingExclusive);
      final existing = await read();
      if (existing != null) {
        if (!existing.matches(profile)) {
          throw StateError('本机同步安装或中心信任已绑定，原配置保持不变');
        }
        if (!prepareKey || existing.keyPrepared) return;
      } else if (prepareKey) {
        throw StateError('同步安装意图尚未保存');
      }
      staged = File('${directory.path}/${newId('profile-stage')}.json');
      await staged.writeAsString(
        jsonEncode({
          ...profile.toJson(),
          'keyPrepared': prepareKey || profile.keyPrepared,
        }),
        encoding: utf8,
        flush: true,
      );
      await staged.rename(_profile.path);
      staged = null;
    } finally {
      try {
        if (staged != null && await staged.exists()) await staged.delete();
      } finally {
        try {
          await lock?.close();
        } finally {
          settled.complete();
          if (identical(_writers[key], settled.future)) _writers.remove(key);
        }
      }
    }
  }
}
