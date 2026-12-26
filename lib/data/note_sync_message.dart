import 'dart:convert';
import 'dart:typed_data';

import 'library_models.dart';
import 'note_sync_projection.dart';
import 'note_sync_version.dart';

enum NoteSyncMessageKind { snapshot, delta, delete }

class NoteSyncBaseMissingException implements Exception {
  const NoteSyncBaseMissingException();
  @override
  String toString() => '同步增量缺少匹配的基线，需要快照';
}

/// Note business payload only. Transport, causal comparison and receipts belong
/// to the SDK and the business transaction.
class NoteSyncMessage {
  NoteSyncMessage._(
    this.kind,
    this.noteId,
    this.revisionId,
    this.baseRevisionId,
    Map<String, int> version,
    List<Map<String, int>> parents,
    Map<NoteSyncAddress, Uint8List> upserts,
    Set<NoteSyncAddress> removed,
    Map<String, Uint8List> outgoingAttachments, {
    bool projectionOwned = false,
  }) : version = ownSyncVersion(version),
       parents = ownSyncParents(parents),
       upserts = projectionOwned ? upserts : _own(upserts),
       removed = Set.unmodifiable(removed),
       outgoingAttachments = projectionOwned
           ? outgoingAttachments
           : _own(outgoingAttachments) {
    _string(noteId);
    _string(revisionId);
    if (kind == NoteSyncMessageKind.delta) {
      _string(baseRevisionId);
      if (this.parents.length != 1) {
        throw const FormatException('增量消息必须包含唯一基线父版本');
      }
    } else if (baseRevisionId != null || removed.isNotEmpty) {
      throw const FormatException('快照或删除消息不能包含基线或移除列表');
    }
    if (kind == NoteSyncMessageKind.delete && upserts.isNotEmpty) {
      throw const FormatException('删除消息不能包含对象');
    }
    if (removed.any(upserts.containsKey)) {
      throw const FormatException('更新与移除地址重叠');
    }
  }

  factory NoteSyncMessage.snapshot({
    required NoteSyncProjection projection,
    required String revisionId,
    required Map<String, int> version,
    List<Map<String, int>> parents = const [],
  }) => NoteSyncMessage._(
    NoteSyncMessageKind.snapshot,
    projection.noteId,
    revisionId,
    null,
    version,
    parents,
    projection.records,
    {},
    projection.attachments,
    projectionOwned: true,
  );

  factory NoteSyncMessage.delta({
    required NoteSyncProjection base,
    required NoteSyncProjection next,
    required String baseRevisionId,
    required String revisionId,
    required Map<String, int> version,
    required Map<String, int> baseVersion,
  }) {
    final delta = NoteSyncDelta.between(base, next);
    return NoteSyncMessage._(
      NoteSyncMessageKind.delta,
      next.noteId,
      revisionId,
      baseRevisionId,
      version,
      [baseVersion],
      delta.upserts,
      delta.removed,
      delta.attachmentWrites,
    );
  }

  factory NoteSyncMessage.delete({
    required String noteId,
    required String revisionId,
    required Map<String, int> version,
    List<Map<String, int>> parents = const [],
  }) => NoteSyncMessage._(
    NoteSyncMessageKind.delete,
    noteId,
    revisionId,
    null,
    version,
    parents,
    {},
    {},
    {},
  );

  final NoteSyncMessageKind kind;
  final String noteId, revisionId;
  final String? baseRevisionId;
  final Map<String, int> version;
  final List<Map<String, int>> parents;
  final Map<NoteSyncAddress, Uint8List> upserts;
  final Set<NoteSyncAddress> removed;
  final Map<String, Uint8List> outgoingAttachments;

  Uint8List encode() => encodeJson(toJson());

  Map<String, dynamic> toJson() {
    final keys = version.keys.toList()..sort();
    final updates = upserts.keys.toList()..sort(_compare);
    final removals = removed.toList()..sort(_compare);
    return {
      'format': 'dongrannote.sync',
      'schemaVersion': 1,
      'kind': kind.name,
      'noteId': noteId,
      'revisionId': revisionId,
      'baseRevisionId': baseRevisionId,
      'version': {for (final key in keys) key: version[key]},
      'parents': parents,
      'upserts': [
        for (final key in updates)
          {..._addressJson(key), 'data': base64Encode(upserts[key]!)},
      ],
      'removed': [for (final key in removals) _addressJson(key)],
    };
  }

  static NoteSyncMessage decode(Uint8List bytes) {
    try {
      return fromJson(decodeJsonMap(bytes));
    } on FormatException {
      rethrow;
    } on Object catch (error) {
      throw FormatException('同步消息格式无效：$error');
    }
  }

  static NoteSyncMessage fromJson(Map<String, dynamic> json) {
    try {
      _exactFields(json, const {
        'format',
        'schemaVersion',
        'kind',
        'noteId',
        'revisionId',
        'baseRevisionId',
        'version',
        'parents',
        'upserts',
        'removed',
      });
      if (json['format'] != 'dongrannote.sync' ||
          json['schemaVersion'] is! int ||
          json['schemaVersion'] != 1) {
        throw const FormatException('不支持的同步格式或版本');
      }
      final version = ownSyncVersion(json['version'] as Map);
      final parents = [
        for (final raw in json['parents'] as List) ownSyncVersion(raw as Map),
      ];
      final upserts = <NoteSyncAddress, Uint8List>{};
      final removed = <NoteSyncAddress>{};
      for (final raw in json['upserts'] as List) {
        final entry = raw as Map;
        _exactFields(entry, const {'kind', 'parentId', 'id', 'data'});
        final address = _address(entry);
        if (upserts.containsKey(address)) {
          throw const FormatException('重复更新地址');
        }
        upserts[address] = base64Decode(entry['data'] as String);
      }
      for (final raw in json['removed'] as List) {
        final entry = raw as Map;
        _exactFields(entry, const {'kind', 'parentId', 'id'});
        if (entry.containsKey('data') || !removed.add(_address(entry))) {
          throw const FormatException('非法或重复移除地址');
        }
      }
      return NoteSyncMessage._(
        NoteSyncMessageKind.values.byName(json['kind'] as String),
        _string(json['noteId']),
        _string(json['revisionId']),
        json['baseRevisionId'] as String?,
        version,
        parents,
        upserts,
        removed,
        {},
      );
    } on FormatException {
      rethrow;
    } on Object catch (error) {
      throw FormatException('同步消息格式无效：$error');
    }
  }

  NoteSyncProjection materialize({
    NoteSyncProjection? base,
    String? actualBaseRevisionId,
    Map<String, Uint8List> receivedAttachments = const {},
  }) {
    if (kind == NoteSyncMessageKind.delete) {
      throw StateError('删除消息不生成笔记投影');
    }
    if (kind == NoteSyncMessageKind.delta &&
        (base == null ||
            base.noteId != noteId ||
            actualBaseRevisionId != baseRevisionId)) {
      throw const NoteSyncBaseMissingException();
    }
    final records = <NoteSyncAddress, Uint8List>{
      if (kind == NoteSyncMessageKind.delta) ...base!.records,
    }..removeWhere((key, _) => removed.contains(key));
    records.addAll(upserts);
    final assetIds = records.keys
        .where((key) => key.kind == NoteSyncRecordKind.asset)
        .map((key) => key.id)
        .toSet();
    final attachments = <String, Uint8List>{
      if (kind == NoteSyncMessageKind.delta) ...base!.attachments,
      ...outgoingAttachments,
      ...receivedAttachments,
    }..removeWhere((key, _) => !assetIds.contains(key));
    return NoteSyncProjection.fromRecords(
      noteId: noteId,
      records: records,
      attachments: attachments,
    );
  }
}

void _exactFields(Map value, Set<String> fields) {
  if (value.length != fields.length || !value.keys.every(fields.contains)) {
    throw const FormatException('同步消息包含不支持或缺失的字段');
  }
}

Map<K, Uint8List> _own<K>(Map<K, Uint8List> input) => Map.unmodifiable({
  for (final e in input.entries)
    e.key: Uint8List.fromList(e.value).asUnmodifiableView(),
});

String _string(Object? value) {
  if (value is! String || value.isEmpty) {
    throw const FormatException('同步标识符不能为空');
  }
  return value;
}

NoteSyncAddress _address(Map entry) => (
  kind: NoteSyncRecordKind.values.byName(entry['kind'] as String),
  parentId: entry['parentId'] as String,
  id: _string(entry['id']),
);

Map<String, String> _addressJson(NoteSyncAddress address) => {
  'kind': address.kind.name,
  'parentId': address.parentId,
  'id': address.id,
};

int _compare(NoteSyncAddress a, NoteSyncAddress b) {
  final kind = a.kind.name.compareTo(b.kind.name);
  if (kind != 0) return kind;
  final parent = a.parentId.compareTo(b.parentId);
  return parent != 0 ? parent : a.id.compareTo(b.id);
}
