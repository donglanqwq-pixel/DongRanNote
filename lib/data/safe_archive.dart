import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show compute, kIsWeb;

import '../core/models.dart';
import 'archive_deflate_stub.dart'
    if (dart.library.js_interop) 'archive_deflate_web.dart';
import 'archive_digest_stub.dart'
    if (dart.library.js_interop) 'archive_digest_web.dart';
import 'archive_inflate_stub.dart'
    if (dart.library.js_interop) 'archive_inflate_web.dart';
import 'compact_notebook_ink.dart';
import 'cooperative_page_encoder.dart';
import 'library_models.dart';
import 'library_timeline.dart';
import 'idle_page_scope.dart';
import 'page_work_yield.dart'
    if (dart.library.js_interop) 'page_work_yield_web.dart';

part 'safe_archive_prepared.dart';

/// Deliberately conservative offline import limits. Limits are checked on the
/// ZIP central directory *before* any payload is inflated.
class ArchiveLimits {
  const ArchiveLimits({
    this.maxCompressedBytes = 128 * 1024 * 1024,
    this.maxExpandedBytes = 384 * 1024 * 1024,
    this.maxEntryBytes = 96 * 1024 * 1024,
    this.maxEntries = 20000,
    this.maxExpansionRatio = 1000,
    this.maxInkPoints = 2000000,
  });
  final int maxCompressedBytes,
      maxExpandedBytes,
      maxEntryBytes,
      maxEntries,
      maxExpansionRatio;

  /// Same scope as page storage: all strokes on one page, not the library.
  final int maxInkPoints;

  // Short legacy samples also expand to six doubles in memory. Bound their
  // decoded payload independently of the ZIP directory's JSON byte count.
  int get _maxDecodedPoints =>
      maxExpandedBytes ~/ (6 * Float64List.bytesPerElement);

  void _checkInk(int pagePoints, int totalPoints) {
    if (pagePoints > maxInkPoints) {
      throw FormatException('单页笔迹超过 $maxInkPoints 个采样点');
    }
    if (totalPoints > _maxDecodedPoints) {
      throw const FormatException('归档笔迹数据过大，请分本导出');
    }
  }
}

const _browserInflateMinBytes = 64 * 1024;

class DecodedNoteArchive {
  const DecodedNoteArchive(this.snapshot, this.summary);
  final LibrarySnapshot snapshot;
  final BackupSummary summary;
}

class _DigestResult implements Sink<Digest> {
  late Digest value;
  @override
  void add(Digest digest) => value = digest;
  @override
  void close() {}
}

class _ArchiveRequest<T> {
  _ArchiveRequest(this.pending);
  final Future<T> pending;
  late T _value;
  Object? _error;

  Future<void> resolve() async {
    try {
      _value = await pending;
    } catch (error) {
      _error = error;
    }
  }

  T get value {
    if (_error != null) throw _error!;
    return _value;
  }
}

/// The document order comes from the catalog, never from worker completion.
/// Both ZIP writers consume the same checked files, including prepared notes.
class _ArchivePayload {
  _ArchivePayload(
    this.snapshot,
    this.backup,
    this.limits, {
    this.prepared = const [],
    List<String>? order,
  }) : _noteIds = order == null
           ? [
               for (final n in snapshot.notebooks) n.id,
               for (final n in prepared) n.id,
             ]
           : List.unmodifiable(order);

  final List<PreparedNotebookExportEntry> prepared;
  final LibrarySnapshot snapshot;
  final bool backup;
  final ArchiveLimits limits;
  final files = <String, Uint8List>{};
  final _declared = <String, Object>{};
  final List<String> _noteIds;
  int _expanded = 0;

  void _add(String path, Uint8List bytes, String digest) {
    _store(path, bytes);
    _declared[path] = {'size': bytes.length, 'sha256': digest};
  }

  void _store(String path, Uint8List bytes) {
    _expanded += bytes.length;
    if (bytes.length > limits.maxEntryBytes ||
        _expanded > limits.maxExpandedBytes) {
      throw const FormatException('导出超出单个归档的安全大小限制，请分本导出');
    }
    if (files.length >= limits.maxEntries) {
      throw const FormatException('归档条目过多，请分本导出');
    }
    files[path] = bytes;
  }

  void addNotebook(String id, Uint8List bytes, String digest) {
    _add('notebooks/$id.json', bytes, digest);
  }

  Uint8List libraryJson() => encodeJson({
    'notebooks': _noteIds,
    'folders': backup ? snapshot.folders.map((e) => e.toJson()).toList() : [],
    'settings': backup ? snapshot.settings : <String, dynamic>{},
    'recent': backup ? snapshot.recent : <String, String>{},
    'assets': snapshot.assets.values.map((e) => e.toJson()).toList(),
  });

  void finish(Uint8List library, String digest) {
    for (final note in prepared) {
      addNotebook(note.id, note._json, note.digest);
    }
    // Check the manifest against the files actually produced, not a second
    // model inventory assembled on the UI thread before the job even starts.
    if (files.length != _noteIds.length ||
        _noteIds.toSet().length != _noteIds.length ||
        _noteIds.any((id) => !files.containsKey('notebooks/$id.json'))) {
      throw const FormatException('备份顺序与笔记目录不一致');
    }
    _add('library.json', library, digest);
    // Validation already compared every original against its declared digest.
    for (final asset in snapshot.assetBytes.entries) {
      _add(
        'assets/${asset.key}',
        asset.value,
        snapshot.assets[asset.key]!.sha256,
      );
    }
    final manifest = encodeJson({
      'format': backup
          ? 'lightweight-notes-backup'
          : 'lightweight-notes-document',
      'version': 1,
      'createdAt': DateTime.now().toUtc().toIso8601String(),
      'files': _declared,
    });
    if (manifest.length > 4 * 1024 * 1024) {
      throw const FormatException('归档清单超过 4 MiB 限制，请分本导出');
    }
    _store('manifest.json', manifest);
  }
}

class SafeArchiveCodec {
  const SafeArchiveCodec({this.limits = const ArchiveLimits()});
  final ArchiveLimits limits;

  Uint8List encode(LibrarySnapshot snapshot, {required bool backup}) {
    return _encodeLocal(_ArchivePayload(snapshot, backup, limits));
  }

  Uint8List _encodeLocal(_ArchivePayload payload) {
    _validateSnapshot(payload.snapshot, null, payload.prepared);
    for (final note in payload.snapshot.notebooks) {
      final bytes = encodeJson(note.toJson());
      payload.addNotebook(note.id, bytes, sha256.convert(bytes).toString());
    }
    return _zip(payload);
  }

  Uint8List _zip(_ArchivePayload payload) {
    final library = payload.libraryJson();
    payload.finish(library, sha256.convert(library).toString());
    final archive = Archive();
    for (final entry in payload.files.entries) {
      archive.addFile(ArchiveFile.bytes(entry.key, entry.value));
    }
    return _finishZip(ZipEncoder().encodeBytes(archive), payload.files).last!;
  }

  // Keep compressed streams and CRCs for ordinary entries. Only overly
  // repetitive input needs to be stored verbatim to pass the import limits.
  // The browser yields between repaired entries; the native worker drains it.
  Iterable<Uint8List?> _finishZip(
    Uint8List result,
    Map<String, Uint8List> files,
  ) sync* {
    if (result.length > limits.maxCompressedBytes) {
      throw const FormatException('归档过大，请分本导出');
    }
    final overCompressed = <String>{};
    _preflight(result, overCompressed: overCompressed);
    if (overCompressed.isNotEmpty) {
      final output = OutputMemoryStream();
      final encoder = ZipEncoder()..startEncode(output);
      for (final file in ZipDecoder().decodeBytes(result)) {
        if (overCompressed.contains(file.name)) {
          final data = files[file.name]!;
          encoder.add(ArchiveFile.noCompress(file.name, data.length, data));
        } else {
          encoder.add(file);
        }
        yield null;
      }
      encoder.endEncode();
      result = output.getBytes();
      _preflight(result);
    }
    yield result;
  }

  Future<String> _digestWeb(Uint8List data) async {
    // WebCrypto clones its complete input synchronously before returning a
    // promise. During idle maintenance use bounded, revocable hash slices.
    final pending = kIsWeb && inIdlePageWork ? null : startArchiveDigest(data);
    final String digest;
    if (pending != null) {
      digest = await pending;
    } else {
      final result = _DigestResult();
      final hash = sha256.startChunkedConversion(result);
      final budget = Stopwatch()..start();
      const chunkBytes = 16 * 1024;
      for (var at = 0; at < data.length; at += chunkBytes) {
        final end = (at + chunkBytes).clamp(0, data.length);
        hash.add(Uint8List.sublistView(data, at, end));
        if (budget.elapsedMicroseconds >= (inIdlePageWork ? 1000 : 2000)) {
          await yieldPageWork();
          if (!mayContinueIdleWork) throw const IdlePageWorkCancelled();
          budget.reset();
        }
      }
      hash.close();
      digest = result.value.toString();
    }
    return digest;
  }

  Future<Uint8List> _encodeWeb(_ArchivePayload payload) async {
    if (!mayContinueIdleWork) throw const IdlePageWorkCancelled();
    markLibraryPhase('export.validate.begin');
    final snapshot = payload.snapshot;
    final digests = <String, String>{};
    for (final entry in snapshot.assetBytes.entries) {
      digests['assets/${entry.key}'] = await _digestWeb(entry.value);
    }
    _validateSnapshot(snapshot, digests, payload.prepared);
    markLibraryPhase('export.validate.done');
    for (final notebook in snapshot.notebooks) {
      markLibraryPhase('export.json.begin');
      final body = await _encodeNotebookArchiveBody(
        this,
        notebook,
        () => mayContinueIdleWork,
        collectIndex: false,
      );
      if (body == null) throw const IdlePageWorkCancelled();
      markLibraryPhase('export.json.done');
      payload.addNotebook(
        notebook.id,
        body.bytes,
        await _digestWeb(body.bytes),
      );
      await yieldPageWork();
    }
    return _zipWeb(payload);
  }

  Future<Uint8List> _zipWeb(_ArchivePayload payload) async {
    if (!mayContinueIdleWork) throw const IdlePageWorkCancelled();
    markLibraryPhase('export.manifest.begin');
    final library = payload.libraryJson();
    payload.finish(library, await _digestWeb(library));
    markLibraryPhase('export.manifest.done');
    final files = payload.files;
    final output = OutputMemoryStream();
    final encoder = ZipEncoder()..startEncode(output);
    for (final entry in files.entries) {
      if (!mayContinueIdleWork) throw const IdlePageWorkCancelled();
      final data = entry.value;
      markLibraryPhase('export.deflate.begin');
      final pending = startArchiveDeflate(data);
      final ArchiveFile file;
      if (pending == null) {
        markLibraryPhase('export.deflate.dart');
        file = ArchiveFile.bytes(entry.key, data);
      } else {
        final compressed = await pending;
        if (!mayContinueIdleWork) throw const IdlePageWorkCancelled();
        markLibraryPhase('export.deflate.native.done');
        // Store highly repetitive input so the unchanged import ratio limit
        // accepts our own exports; no second whole-archive compression pass.
        if (data.length >
            (compressed.isEmpty ? 1 : compressed.length) *
                limits.maxExpansionRatio) {
          file = ArchiveFile.noCompress(entry.key, data.length, data);
        } else {
          markLibraryPhase('export.crc.begin');
          final budget = Stopwatch()..start();
          var crc = 0;
          const chunkBytes = 64 * 1024;
          for (var at = 0; at < data.length; at += chunkBytes) {
            final end = (at + chunkBytes).clamp(0, data.length);
            crc = getCrc32(Uint8List.sublistView(data, at, end), crc);
            if (budget.elapsedMicroseconds >= 2000) {
              await yieldPageWork();
              if (!mayContinueIdleWork) throw const IdlePageWorkCancelled();
              budget.reset();
            }
          }
          file = ArchiveFile.file(
            entry.key,
            data.length,
            _DeflatedArchiveContent(compressed, data),
          )..crc32 = crc;
          markLibraryPhase('export.crc.done');
        }
      }
      markLibraryPhase('export.zip.entry.begin');
      encoder.add(file);
      markLibraryPhase('export.zip.entry.done');
      if (output.length > limits.maxCompressedBytes) {
        throw const FormatException('归档过大，请分本导出');
      }
      await yieldPageWork();
    }
    if (!mayContinueIdleWork) throw const IdlePageWorkCancelled();
    markLibraryPhase('export.zip.finish.begin');
    encoder.endEncode();
    Uint8List? result;
    for (final step in _finishZip(output.getBytes(), files)) {
      if (step != null) {
        result = step;
      } else {
        await yieldPageWork();
        if (!mayContinueIdleWork) throw const IdlePageWorkCancelled();
      }
    }
    markLibraryPhase('export.zip.finish.done');
    return result!;
  }

  DecodedNoteArchive decode(Uint8List bytes, {bool? expectBackup}) {
    return _decodeSteps(
      bytes,
      expectBackup,
    ).whereType<DecodedNoteArchive>().single;
  }

  // Keep the synchronous public codec and Web imports on the same validation
  // path. Checkpoints are between expensive operations, never inside a store
  // transaction; nothing becomes visible until the complete archive validates.
  Iterable<Object?> _decodeSteps(
    Uint8List bytes,
    bool? expectBackup, {
    bool browserCodecs = false,
  }) sync* {
    try {
      final entries = _preflight(bytes);
      yield null;
      final archive = ZipDecoder().decodeBytes(bytes, verify: true);
      yield null;
      if (archive.length != entries.length) {
        throw const FormatException('ZIP 条目数量不一致');
      }
      final files = <String, Uint8List>{};
      for (final entry in archive) {
        final expectedSize = entries[entry.name];
        if (expectedSize == null || !entry.isFile || entry.isSymbolicLink) {
          throw const FormatException('归档包含不允许的条目');
        }
        final raw = entry.rawContent;
        Future<Uint8List>? pending;
        if (browserCodecs &&
            expectedSize >= _browserInflateMinBytes &&
            raw is ZipFile &&
            raw.compressionMethod == CompressionType.deflate) {
          // ZipDecoder parsed and verified both directories, including any
          // data descriptor. Its regular decoder checks both CRCs on inflate.
          if (raw.crc32 != raw.header!.crc32 ||
              raw.uncompressedSize != expectedSize) {
            throw const FormatException('ZIP 条目校验信息不一致');
          }
          pending = startArchiveInflate(
            raw.getRawContent(),
            expectedSize,
            raw.crc32,
          );
        }
        final Uint8List data;
        if (pending == null) {
          data = Uint8List.fromList(entry.content);
        } else {
          final request = _ArchiveRequest(pending);
          yield request;
          data = request.value;
        }
        if (data.length != expectedSize) {
          throw const FormatException('归档条目长度不一致');
        }
        files[entry.name] = data;
        yield null;
      }
      final manifestBytes = files.remove('manifest.json');
      if (manifestBytes == null || manifestBytes.length > 4 * 1024 * 1024) {
        throw const FormatException('缺少有效清单');
      }
      final manifest = decodeJsonMap(manifestBytes);
      final format = manifest['format'];
      final isBackup = format == 'lightweight-notes-backup';
      if (!isBackup && format != 'lightweight-notes-document') {
        throw const FormatException('这不是冬冉Note原生笔记或完整备份');
      }
      if (expectBackup != null && expectBackup != isBackup) {
        throw FormatException(
          expectBackup ? '请选择 .dlbackup 完整备份' : '请选择 .dlnote 原生笔记',
        );
      }
      if (manifest['version'] != 1) {
        throw const FormatException('不支持的归档版本，请升级应用；原文件未修改');
      }
      final declared = (manifest['files'] as Map).cast<String, dynamic>();
      if (declared.length != files.length ||
          declared.keys.any((key) => !files.containsKey(key))) {
        throw const FormatException('归档清单与资源不一致');
      }
      final verifiedDigests = <String, String>{};
      for (final entry in files.entries) {
        final data = entry.value;
        final expected = declared[entry.key] as Map;
        if (expected['size'] != data.length) {
          throw FormatException('摘要校验失败：${entry.key}');
        }
        final pending = browserCodecs ? startArchiveDigest(data) : null;
        final String digest;
        if (pending != null) {
          final request = _ArchiveRequest(pending);
          yield request;
          digest = request.value;
        } else {
          final result = _DigestResult();
          final hash = sha256.startChunkedConversion(result);
          const chunkBytes = 16 * 1024;
          for (var offset = 0; offset < data.length; offset += chunkBytes) {
            final end = offset + chunkBytes;
            hash.add(
              Uint8List.sublistView(
                data,
                offset,
                end < data.length ? end : data.length,
              ),
            );
            yield null;
          }
          hash.close();
          digest = result.value.toString();
        }
        if (expected['sha256'] != digest) {
          throw FormatException('摘要校验失败：${entry.key}');
        }
        verifiedDigests[entry.key] = digest;
      }
      final libraryBytes = files['library.json'];
      if (libraryBytes == null) throw const FormatException('缺少库清单');
      final library = decodeJsonMap(libraryBytes);
      final notebooks = <Notebook>[];
      final noteIds = (library['notebooks'] as List).cast<String>();
      final noteSet = <String>{};
      var pointCount = 0;
      for (final id in noteIds) {
        _validateId(id);
        if (!noteSet.add(id)) throw const FormatException('归档包含重复笔记 ID');
        final noteBytes = files['notebooks/$id.json'];
        if (noteBytes == null) throw const FormatException('缺少笔记内容');
        final json = decodeJsonMap(noteBytes);
        yield null;
        if (json['id'] != id) throw const FormatException('笔记 ID 与路径不一致');
        for (final page in json['pages'] as List) {
          var pagePoints = 0;
          final raw = (page as Map)['objects'];
          for (final object
              in (raw is Map ? raw['items'] : raw) as List? ?? []) {
            pagePoints += ((object as Map)['points'] as List? ?? []).length;
          }
          pointCount += pagePoints;
          limits._checkInk(pagePoints, pointCount);
        }
        final pages = <NotePage>[];
        for (final page in json['pages'] as List) {
          pages.add(NotePage.fromJson(Map<String, dynamic>.from(page as Map)));
          yield null;
        }
        notebooks.add(Notebook.fromMetadata(json, pages));
      }
      if (!isBackup && notebooks.length != 1) {
        throw const FormatException('原生笔记交换文件必须恰好包含一本笔记');
      }
      final folders = (library['folders'] as List? ?? [])
          .map((e) => NoteFolder.fromJson((e as Map).cast<String, dynamic>()))
          .toList();
      final assets = <String, AssetRecord>{};
      final assetBytes = <String, Uint8List>{};
      for (final json in library['assets'] as List? ?? []) {
        final asset = AssetRecord.fromJson(
          (json as Map).cast<String, dynamic>(),
        );
        _validateId(asset.id);
        if (assets.containsKey(asset.id)) {
          throw const FormatException('归档包含重复资源 ID');
        }
        final data = files['assets/${asset.id}'];
        if (data == null ||
            data.length != asset.size ||
            verifiedDigests['assets/${asset.id}'] != asset.sha256) {
          throw FormatException('原始资源缺失或损坏：${asset.filename}');
        }
        assets[asset.id] = asset;
        assetBytes[asset.id] = data;
        yield null;
      }
      final allowed = {
        'library.json',
        for (final id in noteIds) 'notebooks/$id.json',
        for (final id in assets.keys) 'assets/$id',
      };
      if (files.keys.any((key) => !allowed.contains(key))) {
        throw const FormatException('归档包含未声明的多余文件');
      }
      final settings = (library['settings'] as Map? ?? {})
          .cast<String, dynamic>();
      final recent = (library['recent'] as Map? ?? {}).cast<String, String>();
      final snapshot = LibrarySnapshot(
        notebooks: notebooks,
        folders: folders,
        settings: settings,
        assets: assets,
        assetBytes: assetBytes,
        recent: recent,
      );
      _validateSnapshot(snapshot, verifiedDigests);
      yield DecodedNoteArchive(
        snapshot,
        BackupSummary(
          noteCount: notebooks.length,
          pageCount: notebooks.fold(0, (n, e) => n + e.pages.length),
          folderCount: folders.length,
          assetCount: assets.length,
          totalBytes: files.values.fold(0, (n, e) => n + e.length),
          createdAt: DateTime.parse(manifest['createdAt'] as String),
          kind: isBackup ? 'backup' : 'note',
        ),
      );
    } on FormatException {
      rethrow;
    } catch (error) {
      throw FormatException('无法读取归档，文件损坏或结构不合法：${error.runtimeType}');
    }
  }

  void validateSnapshot(LibrarySnapshot snapshot) =>
      _validateSnapshot(snapshot, null);

  // Decoding and async Web export reuse hashes just computed over the entry
  // buffers. Synchronous export hashes the caller's actual asset bytes here.
  void _validateSnapshot(
    LibrarySnapshot snapshot,
    Map<String, String>? verifiedDigests, [
    List<PreparedNotebookExportEntry> prepared = const [],
  ]) {
    validateSettings(snapshot.settings);
    for (final id in settingsAssetIds(snapshot.settings)) {
      if (!snapshot.assets.containsKey(id) ||
          !snapshot.assetBytes.containsKey(id)) {
        throw const FormatException('笔记库背景引用缺失资源');
      }
      if (snapshot.assets[id]!.size > 16 * 1024 * 1024) {
        throw const FormatException('笔记库背景图片超过 16 MiB');
      }
    }
    validateDocuments(
      snapshot.notebooks,
      snapshot.folders,
      snapshot.assets,
      prepared: prepared,
    );
    if (snapshot.assets.length != snapshot.assetBytes.length) {
      throw const FormatException('资源数据与索引不一致');
    }
    for (final entry in snapshot.assets.entries) {
      _validateId(entry.key);
      final data = snapshot.assetBytes[entry.key];
      if (data == null) throw const FormatException('资源数据与索引不一致');
      if (entry.value.id != entry.key ||
          entry.value.size != data.length ||
          entry.value.sha256 !=
              (verifiedDigests == null
                  ? sha256.convert(data).toString()
                  : verifiedDigests['assets/${entry.key}'])) {
        throw const FormatException('原始资源摘要不一致');
      }
    }
  }

  /// Shared by archive imports and incremental commits. Existing media need
  /// not be copied into a new archive to validate the incoming documents.
  void validateDocuments(
    Iterable<Notebook> notes,
    Iterable<NoteFolder> directories,
    Map<String, AssetRecord> assets, {
    List<PreparedNotebookExportEntry> prepared = const [],
  }) {
    final ids = <String>{};
    void claim(String id, {bool object = false}) {
      _validateId(id, object: object);
      if (!ids.add(id)) throw const FormatException('包含重复文档、页面或对象 ID');
    }

    final folders = {for (final folder in directories) folder.id: folder};
    if (folders.length != directories.length) {
      throw const FormatException('文件夹 ID 重复');
    }
    final checked = <String>{};
    for (final folder in directories) {
      claim(folder.id);
      if (checked.contains(folder.id)) continue;
      final path = <String>{};
      String? id = folder.id;
      while (id != null && !checked.contains(id)) {
        if (!path.add(id)) throw const FormatException('文件夹不能形成循环');
        final next = folders[id];
        if (next == null) throw const FormatException('文件夹引用不存在的父目录');
        id = next.parentId;
      }
      checked.addAll(path);
    }
    var pointCount = 0;
    void checkReferences(String? folder, Iterable<String> originals) {
      if (folder != null && !folders.containsKey(folder)) {
        throw const FormatException('笔记引用不存在的文件夹');
      }
      for (final id in originals) {
        if (!assets.containsKey(id)) throw FormatException('笔记引用缺失资源：$id');
      }
    }

    // The parser has already validated the cached entry itself. Its IDs,
    // references and ink budget are shared with every live document.
    for (final entry in prepared) {
      for (final id in entry.ids) {
        if (!ids.add(id)) throw const FormatException('包含重复文档、页面或对象 ID');
      }
      checkReferences(entry.folderId, entry.assetIds);
      pointCount += entry.pointCount;
      limits._checkInk(entry._peakPagePoints, pointCount);
    }
    for (final notebook in notes) {
      claim(notebook.id);
      if (notebook.pages.isEmpty) throw const FormatException('笔记至少需要一页');
      if (notebook.schemaVersion != 1) throw const FormatException('不支持的笔记版本');
      checkReferences(notebook.folderId, notebookAssetIds(notebook));
      for (final page in notebook.pages) {
        claim(page.id);
        if (!page.width.isFinite ||
            !page.height.isFinite ||
            page.width <= 0 ||
            page.height <= 0 ||
            page.width > 20000 ||
            page.height > 20000) {
          throw const FormatException('页面尺寸无效');
        }
        if (page.background.kind.hasSource && page.background.assetId == null) {
          throw const FormatException('底稿缺少原始资源');
        }
        if (page.background.sourcePage < 0) {
          throw const FormatException('PDF 页码无效');
        }
        var pagePoints = 0;
        for (final object in page.storedObjects) {
          claim(object.id, object: true);
          if (object.type == ObjectType.image && object.assetId == null) {
            throw const FormatException('图片对象缺少资源');
          }
          if (object.groupId != null) _validateId(object.groupId!);
          pagePoints += object.points.length;
        }
        pointCount += pagePoints;
        limits._checkInk(pagePoints, pointCount);
      }
    }
  }

  static final _idPart = RegExp(r'^[a-zA-Z0-9_-]{1,128}$');

  void _validateId(String id, {bool object = false}) {
    if (_idPart.hasMatch(id)) return;
    // A cross-page view is stored inside notebook JSON, never as a ZIP path.
    // Detaching and moving it again can append another @pageId component.
    if (object &&
        id.length <= 1024 &&
        id.contains('@') &&
        id.split('@').every(_idPart.hasMatch)) {
      return;
    }
    throw FormatException(object ? '笔记对象标识符无效' : '非法资源标识符');
  }

  bool _safePath(String path) =>
      path == 'manifest.json' ||
      path == 'library.json' ||
      RegExp(r'^notebooks/[A-Za-z0-9_-]{1,128}\.json$').hasMatch(path) ||
      RegExp(r'^assets/[A-Za-z0-9_-]{1,128}$').hasMatch(path);

  Map<String, int> _preflight(Uint8List bytes, {Set<String>? overCompressed}) {
    if (bytes.length < 22 || bytes.length > limits.maxCompressedBytes) {
      throw const FormatException('归档为空、被截断或超过安全大小限制');
    }
    final data = ByteData.sublistView(bytes);
    int u16(int at) => data.getUint16(at, Endian.little);
    int u32(int at) => data.getUint32(at, Endian.little);
    var end = -1;
    for (var i = bytes.length - 22; i >= 0 && i >= bytes.length - 65557; i--) {
      if (u32(i) == 0x06054b50 && i + 22 + u16(i + 20) == bytes.length) {
        end = i;
        break;
      }
    }
    if (end < 0 ||
        u16(end + 4) != 0 ||
        u16(end + 6) != 0 ||
        u16(end + 8) != u16(end + 10)) {
      throw const FormatException('不支持分卷或损坏 ZIP');
    }
    final count = u16(end + 10), size = u32(end + 12), offset = u32(end + 16);
    if (count == 0xffff ||
        offset == 0xffffffff ||
        size == 0xffffffff ||
        count == 0 ||
        count > limits.maxEntries ||
        offset + size != end) {
      throw const FormatException('不支持 ZIP64 或异常归档目录');
    }
    final entries = <String, int>{};
    var cursor = offset, expanded = 0;
    final localOffsets = <int>{};
    for (var index = 0; index < count; index++) {
      if (cursor + 46 > end || u32(cursor) != 0x02014b50) {
        throw const FormatException('ZIP 目录被截断');
      }
      final flags = u16(cursor + 8), method = u16(cursor + 10);
      final compressed = u32(cursor + 20), uncompressed = u32(cursor + 24);
      final nameLength = u16(cursor + 28),
          extraLength = u16(cursor + 30),
          commentLength = u16(cursor + 32);
      final local = u32(cursor + 42), unixMode = u32(cursor + 38) >> 16;
      if ((flags & 1) != 0 ||
          (method != 0 && method != 8) ||
          (unixMode & 0xf000) == 0xa000 ||
          u16(cursor + 34) != 0 ||
          cursor + 46 + nameLength + extraLength + commentLength > end) {
        throw const FormatException('不允许加密、链接或不支持的压缩条目');
      }
      final name = utf8.decode(
        bytes.sublist(cursor + 46, cursor + 46 + nameLength),
      );
      if (!_safePath(name) ||
          entries.containsKey(name) ||
          !localOffsets.add(local)) {
        throw const FormatException('归档路径不安全或包含重复条目');
      }
      expanded += uncompressed;
      if (uncompressed > limits.maxEntryBytes ||
          expanded > limits.maxExpandedBytes) {
        throw const FormatException('压缩展开大小或压缩比超过安全限制');
      }
      if (uncompressed >
          (compressed == 0 ? 1 : compressed) * limits.maxExpansionRatio) {
        if (overCompressed == null) {
          throw const FormatException('压缩展开大小或压缩比超过安全限制');
        }
        overCompressed.add(name);
      }
      if (local + 30 > offset ||
          u32(local) != 0x04034b50 ||
          u16(local + 6) != flags ||
          u16(local + 8) != method) {
        throw const FormatException('ZIP 本地头不一致');
      }
      final localNameLength = u16(local + 26),
          localExtraLength = u16(local + 28);
      final payloadStart = local + 30 + localNameLength + localExtraLength;
      if (payloadStart + compressed > offset ||
          localNameLength != nameLength ||
          utf8.decode(
                bytes.sublist(local + 30, local + 30 + localNameLength),
              ) !=
              name) {
        throw const FormatException('ZIP 本地路径或数据边界不一致');
      }
      if ((flags & 8) == 0 &&
          (u32(local + 18) != compressed || u32(local + 22) != uncompressed)) {
        throw const FormatException('ZIP 本地声明大小不一致');
      }
      entries[name] = uncompressed;
      cursor += 46 + nameLength + extraLength + commentLength;
    }
    if (cursor != end || !entries.containsKey('manifest.json')) {
      throw const FormatException('ZIP 目录大小不一致或缺少清单');
    }
    return entries;
  }
}

// ZipEncoder's public FileContent contract accepts pre-deflated content.
// Keep the original bytes available for its decompressed access contract.
class _DeflatedArchiveContent extends FileContentMemory {
  _DeflatedArchiveContent(super.data, this.original);
  final Uint8List original;

  @override
  bool get isCompressed => true;

  @override
  InputStream getStream({bool decompress = true}) => decompress
      ? InputMemoryStream(original)
      : super.getStream(decompress: false);
}

class _ArchiveDecodeTask {
  const _ArchiveDecodeTask(this.bytes, this.expectBackup);
  final Uint8List bytes;
  final bool? expectBackup;
}

typedef _NotebookEntry = ({Uint8List bytes, String digest});

Map<String, _NotebookEntry> _encodeNotebookGroup(List<Notebook> group) {
  final entries = <String, _NotebookEntry>{};
  final encoder = JsonUtf8Encoder();
  for (final note in group) {
    final data = encoder.convert(note.toJson());
    final bytes = data is Uint8List ? data : Uint8List.fromList(data);
    entries[note.id] = (bytes: bytes, digest: sha256.convert(bytes).toString());
  }
  return entries;
}

Future<Uint8List> _encodeArchiveWorker(_ArchivePayload payload) async {
  final codec = SafeArchiveCodec(limits: payload.limits);
  final snapshot = payload.snapshot;
  final notes = snapshot.notebooks;
  // Tiny libraries cost less to encode locally than to copy to a worker.
  // Cap parallelism and keep one partition on this already-background isolate.
  if (!payload.backup || notes.length < 2) return codec._encodeLocal(payload);
  var samples = 0;
  const parallelMinSamples = 64000;
  count:
  for (final note in notes) {
    for (final page in note.pages) {
      for (final object in page.storedObjects) {
        samples += object.points.length;
        if (samples >= parallelMinSamples) break count;
      }
    }
  }
  if (samples < parallelMinSamples) return codec._encodeLocal(payload);
  codec._validateSnapshot(snapshot, null, payload.prepared);
  final groups = List.generate(
    notes.length < 3 ? notes.length : 3,
    (_) => <Notebook>[],
  );
  for (var i = 0; i < notes.length; i++) {
    groups[i % groups.length].add(notes[i]);
  }
  final partitions = await Future.wait([
    for (final group in groups.skip(1))
      compute(
        _encodeNotebookGroup,
        group,
        debugLabel: 'notes.archive.notebooks',
      ),
    Future.sync(() => _encodeNotebookGroup(groups.first)),
  ]);
  final encoded = {for (final entries in partitions) ...entries};
  for (final note in notes) {
    final entry = encoded[note.id]!;
    payload.addNotebook(note.id, entry.bytes, entry.digest);
  }
  return codec._zip(payload);
}

DecodedNoteArchive _decodeArchiveWorker(_ArchiveDecodeTask task) =>
    const SafeArchiveCodec().decode(
      task.bytes,
      expectBackup: task.expectBackup,
    );

Future<DecodedNoteArchive> _decodeNoteImportWorker(Uint8List bytes) async {
  final decoded = const SafeArchiveCodec().decode(bytes, expectBackup: false);
  return DecodedNoteArchive(
    await compactImportedNotes(decoded.snapshot, yieldToUi: false),
    decoded.summary,
  );
}

/// The import-specific native worker validates and compacts before returning
/// the model. Web callers compact cooperatively after ID remapping instead.
Future<DecodedNoteArchive> decodeNoteImportArchiveAsync(Uint8List bytes) async {
  if (kIsWeb) return decodeArchiveAsync(bytes, expectBackup: false);
  await yieldPageWork();
  return compute(
    _decodeNoteImportWorker,
    bytes,
    debugLabel: 'notes.archive.prepareNoteImport',
  );
}

/// Native targets compress, hash and validate in a background isolate. Web
/// yields within notebook entries and uses browser hashing/compression.
Future<Uint8List> encodeArchiveAsync(
  LibrarySnapshot snapshot, {
  required bool backup,
}) => _encodeAsync(_ArchivePayload(snapshot, backup, const ArchiveLimits()));

Future<Uint8List> _encodeAsync(_ArchivePayload payload) async {
  await Future<void>.delayed(Duration.zero);
  if (kIsWeb) {
    return SafeArchiveCodec(limits: payload.limits)._encodeWeb(payload);
  }
  return compute(
    _encodeArchiveWorker,
    payload,
    debugLabel: 'notes.archive.encode',
  );
}

Future<DecodedNoteArchive> decodeArchiveAsync(
  Uint8List bytes, {
  bool? expectBackup,
}) async {
  await yieldPageWork();
  if (kIsWeb) {
    final watch = Stopwatch()..start();
    for (final result in const SafeArchiveCodec()._decodeSteps(
      bytes,
      expectBackup,
      browserCodecs: true,
    )) {
      if (result is DecodedNoteArchive) return result;
      if (result is _ArchiveRequest) await result.resolve();
      if (watch.elapsedMicroseconds >= 4000) {
        await yieldPageWork();
        watch.reset();
      }
    }
    throw StateError('Archive decoder ended without a result');
  }
  return compute(
    _decodeArchiveWorker,
    _ArchiveDecodeTask(bytes, expectBackup),
    debugLabel: 'notes.archive.decode',
  );
}
