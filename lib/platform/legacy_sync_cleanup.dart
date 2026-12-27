import 'dart:io';
import 'dart:isolate';

/// Cleanup of the retired notebook transport, not the notebook database.
class LegacySyncCleanupResult {
  const LegacySyncCleanupResult({
    required this.releasedBytes,
    required this.removedFiles,
    required this.incomplete,
  });

  final int releasedBytes;
  final int removedFiles;
  final bool incomplete;
}

/// Call after the main-process/single-instance storage barrier has excluded old
/// writers, before starting file delivery. Mobile package replacement terminates
/// the old process; Windows must hold its existing instance barrier. A momentary
/// SQLite lock cannot prove that an idle old process will not write again.
///
/// Only known transport-owned names are removed. Identity, authorization,
/// profiles, active-generation pointers, local notes, backups, unknown files and
/// the new file-delivery-v1 directory are retained. No journal is opened, copied
/// or backed up. Each launch retries unfinished deletion without a success flag.
Future<LegacySyncCleanupResult> cleanupLegacySyncStorage(String providerRoot) =>
    Isolate.run(() => _LegacyCleanup().run(providerRoot));

class _LegacyCleanup {
  static const _application = 'com.donglan.dongrannote';
  static final _generation = RegExp(
    r'^com\.donglan\.dongrannote\.sync_[0-9a-z]+_[0-9a-z]+$',
  );
  static final _attachment = RegExp(r'^gs-attachment-[0-9a-f]{32}$');
  static final _partial = RegExp(r'^pull-[0-9]+-[0-9a-f]{64}\.part$');
  static final _staged = RegExp(r'^attachment-stage_[0-9a-z]+_[0-9a-z]+$');
  static final _exported = RegExp(r'^export-stage_[0-9a-z]+_[0-9a-z]+$');
  static final _targetStage = RegExp(
    r'^targets-stage_[0-9a-z]+_[0-9a-z]+\.json$',
  );
  static const _metadata = {
    'journal.sqlite',
    'journal.sqlite-wal',
    'journal.sqlite-shm',
    'journal.sqlite-journal',
    'targets.json',
    'managed-peers.json',
    'managed-peers.json.stage',
  };

  int _bytes = 0, _files = 0;
  bool _incomplete = false;

  String _name(FileSystemEntity entity) =>
      entity.uri.pathSegments.where((part) => part.isNotEmpty).last;

  Future<bool> _directory(Directory directory) async {
    final type = await FileSystemEntity.type(
      directory.path,
      followLinks: false,
    );
    if (type == FileSystemEntityType.notFound) return false;
    if (type != FileSystemEntityType.directory) {
      _incomplete = true;
      return false;
    }
    final actual = Directory(await directory.resolveSymbolicLinks()).uri;
    final expected = directory.absolute.uri.normalizePath();
    final same = Platform.isWindows
        ? actual.toString().toLowerCase() == expected.toString().toLowerCase()
        : actual == expected;
    if (!same) _incomplete = true;
    return same;
  }

  Future<void> _delete(FileSystemEntity entity) async {
    try {
      final type = await FileSystemEntity.type(entity.path, followLinks: false);
      if (type == FileSystemEntityType.notFound) return;
      if (type != FileSystemEntityType.file) {
        _incomplete = true;
        return;
      }
      final size = await File(entity.path).length();
      await File(entity.path).delete();
      _bytes += size;
      _files++;
    } on FileSystemException {
      _incomplete = true;
    }
  }

  Future<void> _visitFiles(
    Directory directory,
    bool Function(String) owned,
  ) async {
    try {
      if (!await _directory(directory)) return;
      await for (final entry in directory.list(followLinks: false)) {
        if (owned(_name(entry))) await _delete(entry);
      }
      // Nonrecursive: an unknown entry or link always prevents removal.
      if (await directory.list(followLinks: false).isEmpty) {
        await directory.delete();
      }
    } on FileSystemException {
      _incomplete = true;
    }
  }

  Future<void> _installation(Directory directory) async {
    try {
      if (!await _directory(directory)) return;
      await for (final entry in directory.list(followLinks: false)) {
        final name = _name(entry);
        if (_metadata.contains(name) || _targetStage.hasMatch(name)) {
          await _delete(entry);
        }
      }
      final attachments = Directory('${directory.path}/attachments');
      if (await _directory(attachments)) {
        await for (final entry in attachments.list(followLinks: false)) {
          if (!_attachment.hasMatch(_name(entry))) continue;
          await _visitFiles(
            Directory(entry.path),
            (name) =>
                name == 'body' ||
                name == 'body.part' ||
                name == 'slot.lock' ||
                _partial.hasMatch(name),
          );
        }
        if (await attachments.list(followLinks: false).isEmpty) {
          await attachments.delete();
        }
      }
      await _visitFiles(
        Directory('${directory.path}/staging'),
        _staged.hasMatch,
      );
      await _visitFiles(
        Directory('${directory.path}/export-staging'),
        _exported.hasMatch,
      );
    } on FileSystemException {
      _incomplete = true;
    }
  }

  Future<LegacySyncCleanupResult> run(String providerRoot) async {
    try {
      final input = Directory(providerRoot).absolute;
      final type = await FileSystemEntity.type(input.path, followLinks: false);
      if (type == FileSystemEntityType.notFound) return _result();
      if (type != FileSystemEntityType.directory) {
        _incomplete = true;
        return _result();
      }
      // iOS may supply /var/mobile/... while Foundation resolves its ancestor
      // to /private/var/mobile/.... Canonicalize this trusted provider root once;
      // every transport descendant must then be an ordinary, unlinked directory.
      final root = Directory(await input.resolveSymbolicLinks());
      final sdk = Directory('${root.path}/sync-sdk-v1');
      if (await _directory(sdk)) {
        await for (final entry in sdk.list(followLinks: false)) {
          final name = _name(entry);
          if (name == _application || _generation.hasMatch(name)) {
            await _installation(Directory(entry.path));
          }
        }
      }
    } on FileSystemException {
      _incomplete = true;
    }
    return _result();
  }

  LegacySyncCleanupResult _result() => LegacySyncCleanupResult(
    releasedBytes: _bytes,
    removedFiles: _files,
    incomplete: _incomplete,
  );
}
