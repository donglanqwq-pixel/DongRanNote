import 'dart:typed_data';

import 'package:flutter/foundation.dart' show listEquals;

import '../core/models.dart';
import 'library_models.dart';
import 'safe_archive.dart';

enum NoteSyncRecordKind { notebook, page, object, folder, asset }

/// App-local object address, not a GlobalSend wire identifier.
typedef NoteSyncAddress = ({
  NoteSyncRecordKind kind,
  String parentId,
  String id,
});

/// Validated, owned preparation for one notebook's business transaction.
/// It carries no causal version, authority, durable acceptance or application
/// receipt. The SDK must supply those before this can be committed.
class NoteSyncProjection {
  NoteSyncProjection._(this.noteId, this.records, this.attachments);

  factory NoteSyncProjection.fromRecords({
    required String noteId,
    required Map<NoteSyncAddress, Uint8List> records,
    required Map<String, Uint8List> attachments,
  }) {
    try {
      final owned = NoteSyncProjection._(
        noteId,
        Map.unmodifiable({
          for (final e in records.entries)
            e.key: Uint8List.fromList(e.value).asUnmodifiableView(),
        }),
        Map.unmodifiable({
          for (final e in attachments.entries)
            e.key: Uint8List.fromList(e.value).asUnmodifiableView(),
        }),
      );
      owned.toSnapshot();
      return owned;
    } on FormatException {
      rethrow;
    } on Object catch (error) {
      throw FormatException('同步对象格式无效：$error');
    }
  }

  factory NoteSyncProjection.fromSnapshot(LibrarySnapshot snapshot) {
    _validateProjectionSnapshot(snapshot);
    final note = snapshot.notebooks.single;
    final records = <NoteSyncAddress, Uint8List>{};
    void add(NoteSyncRecordKind kind, String parent, String id, Object json) {
      records[(kind: kind, parentId: parent, id: id)] = encodeJson(json)
          .asUnmodifiableView();
    }

    final metadata = note.copyWith(pages: const []).toJson()..remove('pages');
    metadata['pageIds'] = note.pages.map((p) => p.id).toList();
    add(NoteSyncRecordKind.notebook, '', note.id, metadata);
    for (final page in note.pages) {
      final json = page.copyWith(objects: const []).toJson()..remove('objects');
      json['objectIds'] = page.objects.map((o) => o.id).toList();
      add(NoteSyncRecordKind.page, note.id, page.id, json);
      for (final object in page.objects) {
        add(NoteSyncRecordKind.object, page.id, object.id, object.toJson());
      }
    }
    for (final folder in snapshot.folders) {
      add(NoteSyncRecordKind.folder, '', folder.id, folder.toJson());
    }
    for (final asset in snapshot.assets.values) {
      add(NoteSyncRecordKind.asset, '', asset.id, asset.toJson());
    }
    return NoteSyncProjection._(
      note.id,
      Map.unmodifiable(records),
      Map.unmodifiable({
        for (final entry in snapshot.assetBytes.entries)
          entry.key: Uint8List.fromList(entry.value).asUnmodifiableView(),
      }),
    );
  }

  final String noteId;
  final Map<NoteSyncAddress, Uint8List> records;
  final Map<String, Uint8List> attachments;

  /// Reconstructs without archive import, ID remapping or ink simplification.
  LibrarySnapshot toSnapshot() {
    // Track only addresses, not decoded ink: each reachable record is decoded
    // once, and no whole-notebook JSON or canonical encoded copy is retained.
    final visited = <NoteSyncAddress>{};
    Map<String, dynamic> read(
      NoteSyncRecordKind kind,
      String parent,
      String id,
    ) {
      final address = (kind: kind, parentId: parent, id: id);
      final bytes = records[address];
      if (bytes == null) throw FormatException('同步对象缺失：$id');
      final json = decodeJsonMap(bytes);
      if (json['id'] != id ||
          ((kind == NoteSyncRecordKind.notebook ||
                  kind == NoteSyncRecordKind.folder ||
                  kind == NoteSyncRecordKind.asset) &&
              parent != '')) {
        throw const FormatException('同步对象身份与地址不一致');
      }
      visited.add(address);
      return json;
    }

    final metadata = read(NoteSyncRecordKind.notebook, '', noteId);
    final pages = <NotePage>[];
    for (final pageId in (metadata['pageIds'] as List).cast<String>()) {
      final json = read(NoteSyncRecordKind.page, noteId, pageId);
      json['objects'] = [
        for (final id in (json.remove('objectIds') as List).cast<String>())
          read(NoteSyncRecordKind.object, pageId, id),
      ];
      pages.add(NotePage.fromJson(json));
    }
    final folders = <NoteFolder>[];
    final assets = <String, AssetRecord>{};
    for (final entry in records.entries) {
      if (entry.key.kind == NoteSyncRecordKind.folder) {
        folders.add(
          NoteFolder.fromJson(
            read(entry.key.kind, entry.key.parentId, entry.key.id),
          ),
        );
      } else if (entry.key.kind == NoteSyncRecordKind.asset) {
        assets[entry.key.id] = AssetRecord.fromJson(
          read(entry.key.kind, entry.key.parentId, entry.key.id),
        );
      }
    }
    final snapshot = LibrarySnapshot(
      notebooks: List.unmodifiable([Notebook.fromMetadata(metadata, pages)]),
      folders: List.unmodifiable(folders),
      settings: const {},
      assets: Map.unmodifiable(assets),
      assetBytes: attachments,
    );
    if (visited.length != records.length) {
      throw const FormatException('同步准备包含未引用或父关系错误的对象');
    }
    _validateProjectionSnapshot(snapshot);
    return snapshot;
  }

  bool _sameContent(NoteSyncProjection other) =>
      noteId == other.noteId &&
      records.length == other.records.length &&
      records.entries.every((e) => listEquals(e.value, other.records[e.key]));
}

// Shared by both public construction paths and reconstruction so that folder
// ancestry and exact asset references never depend on a canonical re-encode.
void _validateProjectionSnapshot(LibrarySnapshot snapshot) {
  if (snapshot.notebooks.length != 1 ||
      snapshot.settings.isNotEmpty ||
      snapshot.recent.isNotEmpty) {
    throw const FormatException('同步准备只接受一本笔记及其引用资源');
  }
  const SafeArchiveCodec().validateSnapshot(snapshot);
  final note = snapshot.notebooks.single;
  final folders = {for (final folder in snapshot.folders) folder.id: folder};
  final ancestors = <String>{};
  var folderId = note.folderId;
  while (folderId != null) {
    ancestors.add(folderId);
    folderId = folders[folderId]!.parentId;
  }
  if (ancestors.length != folders.length) {
    throw const FormatException('同步准备包含无关文件夹');
  }
  final referenced = notebookAssetIds(note);
  if (referenced.length != snapshot.assets.length ||
      !referenced.every(snapshot.assets.containsKey)) {
    throw const FormatException('同步准备包含未引用资源');
  }
}

/// Exact-base object delta for adapter fixtures and transaction preparation.
/// Removed addresses are changes within this note projection, not durable
/// tombstones (an ancestor leaving the projection must not delete a folder).
class NoteSyncDelta {
  NoteSyncDelta._(this._base, this._next, this.upserts, this.removed);

  factory NoteSyncDelta.between(
    NoteSyncProjection base,
    NoteSyncProjection next,
  ) {
    if (base.noteId != next.noteId) {
      throw ArgumentError('对象增量必须属于同一本笔记');
    }
    return NoteSyncDelta._(
      base,
      next,
      Map.unmodifiable({
        for (final entry in next.records.entries)
          if (!listEquals(entry.value, base.records[entry.key]))
            entry.key: entry.value,
      }),
      Set.unmodifiable(
        base.records.keys.toSet().difference(next.records.keys.toSet()),
      ),
    );
  }

  final NoteSyncProjection _base, _next;
  final Map<NoteSyncAddress, Uint8List> upserts;
  final Set<NoteSyncAddress> removed;

  /// Only new or changed attachment content is needed; renaming keeps bytes.
  Map<String, Uint8List> get attachmentWrites => Map.unmodifiable({
    for (final entry in _next.attachments.entries)
      if (!listEquals(entry.value, _base.attachments[entry.key]))
        entry.key: entry.value,
  });

  NoteSyncProjection materialize(NoteSyncProjection current) {
    if (!_base._sameContent(current)) {
      throw StateError('本地笔记已变化，需要先对账再应用增量');
    }
    final records = {...current.records}
      ..removeWhere((key, _) => removed.contains(key));
    records.addAll(upserts);
    final result = NoteSyncProjection._(
      current.noteId,
      Map.unmodifiable(records),
      _next.attachments,
    );
    result.toSnapshot();
    return result;
  }
}
