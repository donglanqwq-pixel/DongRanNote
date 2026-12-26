import 'dart:typed_data';

import 'library_models.dart';
import 'note_sync_message.dart';
import 'note_sync_version.dart';

/// Folder operations carry complete metadata; an omitted folder is unchanged.
class NoteFolderSyncMessage {
  NoteFolderSyncMessage._({
    required this.folderId,
    required this.revisionId,
    required Map<String, int> version,
    required List<Map<String, int>> parents,
    required this.folder,
  }) : version = ownSyncVersion(version),
       parents = ownSyncParents(parents) {
    _folderId(folderId);
    _identifier(revisionId);
    if (folder != null) {
      _validateFolder(folder!);
      if (folder!.id != folderId) {
        throw const FormatException('文件夹身份不匹配');
      }
    }
  }

  factory NoteFolderSyncMessage.upsert({
    required NoteFolder folder,
    required String revisionId,
    required Map<String, int> version,
    List<Map<String, int>> parents = const [],
  }) => NoteFolderSyncMessage._(
    folderId: folder.id,
    revisionId: revisionId,
    version: version,
    parents: parents,
    folder: folder,
  );

  factory NoteFolderSyncMessage.delete({
    required String folderId,
    required String revisionId,
    required Map<String, int> version,
    List<Map<String, int>> parents = const [],
  }) => NoteFolderSyncMessage._(
    folderId: folderId,
    revisionId: revisionId,
    version: version,
    parents: parents,
    folder: null,
  );

  final String folderId, revisionId;
  final Map<String, int> version;
  final List<Map<String, int>> parents;
  final NoteFolder? folder;
  bool get deleted => folder == null;

  Map<String, dynamic> toJson() => {
    'folderId': folderId,
    'revisionId': revisionId,
    'version': version,
    'parents': parents,
    'deleted': deleted,
    'data': folder?.toJson(),
  };

  static NoteFolderSyncMessage fromJson(Map<String, dynamic> json) {
    try {
      _exactFields(json, const {
        'folderId',
        'revisionId',
        'version',
        'parents',
        'deleted',
        'data',
      });
      final deleted = json['deleted'] as bool;
      NoteFolder? folder;
      if (deleted) {
        if (json['data'] != null) {
          throw const FormatException('删除文件夹不能包含数据');
        }
      } else {
        final data = Map<String, dynamic>.from(json['data'] as Map);
        _exactFields(data, const {
          'id',
          'name',
          'parentId',
          'deletedAt',
          'createdAt',
          'color',
        });
        // The model accepts a missing/null color for old local files. The sync
        // envelope requires the complete, typed metadata emitted by toJson.
        if (data['color'] is! int) {
          throw const FormatException('文件夹颜色无效');
        }
        folder = NoteFolder.fromJson(data);
      }
      return NoteFolderSyncMessage._(
        folderId: _identifier(json['folderId']),
        revisionId: _identifier(json['revisionId']),
        version: ownSyncVersion(json['version'] as Map),
        parents: [
          for (final raw in json['parents'] as List) ownSyncVersion(raw as Map),
        ],
        folder: folder,
      );
    } on FormatException {
      rethrow;
    } on Object catch (error) {
      throw FormatException('文件夹同步消息格式无效：$error');
    }
  }
}

/// An explicitly declared business transaction, independent of transport batches.
class NoteLibraryTransaction {
  NoteLibraryTransaction({
    required this.id,
    List<NoteSyncMessage> notebooks = const [],
    List<NoteFolderSyncMessage> folders = const [],
  }) : notebooks = _ownSorted(notebooks, (note) => note.noteId),
       folders = _ownSorted(folders, (folder) => folder.folderId) {
    _identifier(id);
    if (this.notebooks.isEmpty && this.folders.isEmpty) {
      throw const FormatException('资料库事务不能为空');
    }
  }

  final String id;
  final List<NoteSyncMessage> notebooks;
  final List<NoteFolderSyncMessage> folders;

  Map<String, dynamic> toJson() => {
    'id': id,
    'notebooks': [for (final note in notebooks) note.toJson()],
    'folders': [for (final folder in folders) folder.toJson()],
  };

  static NoteLibraryTransaction fromJson(Map<String, dynamic> json) {
    _exactFields(json, const {'id', 'notebooks', 'folders'});
    return NoteLibraryTransaction(
      id: _identifier(json['id']),
      notebooks: [
        for (final raw in json['notebooks'] as List)
          NoteSyncMessage.fromJson(Map<String, dynamic>.from(raw as Map)),
      ],
      folders: [
        for (final raw in json['folders'] as List)
          NoteFolderSyncMessage.fromJson(Map<String, dynamic>.from(raw as Map)),
      ],
    );
  }
}

class NoteLibrarySyncMessage {
  NoteLibrarySyncMessage({required List<NoteLibraryTransaction> transactions})
    : transactions = _ownSorted(transactions, (transaction) => transaction.id) {
    final notes = <String>{}, folders = <String>{};
    for (final transaction in this.transactions) {
      for (final note in transaction.notebooks) {
        if (!notes.add(note.noteId)) {
          throw const FormatException('笔记出现在多个事务中');
        }
      }
      for (final folder in transaction.folders) {
        if (!folders.add(folder.folderId)) {
          throw const FormatException('文件夹出现在多个事务中');
        }
      }
    }
  }

  final List<NoteLibraryTransaction> transactions;

  Uint8List encode() => encodeJson({
    'format': 'dongrannote.library-sync',
    'schemaVersion': 1,
    'transactions': [
      for (final transaction in transactions) transaction.toJson(),
    ],
  });

  static NoteLibrarySyncMessage decode(Uint8List bytes) {
    try {
      return fromJson(decodeJsonMap(bytes));
    } on FormatException {
      rethrow;
    } on Object catch (error) {
      throw FormatException('资料库同步消息格式无效：$error');
    }
  }

  static NoteLibrarySyncMessage fromJson(Map<String, dynamic> json) {
    try {
      _exactFields(json, const {'format', 'schemaVersion', 'transactions'});
      if (json['format'] != 'dongrannote.library-sync' ||
          json['schemaVersion'] is! int ||
          json['schemaVersion'] != 1) {
        throw const FormatException('不支持的资料库同步格式或版本');
      }
      return NoteLibrarySyncMessage(
        transactions: [
          for (final raw in json['transactions'] as List)
            NoteLibraryTransaction.fromJson(
              Map<String, dynamic>.from(raw as Map),
            ),
        ],
      );
    } on FormatException {
      rethrow;
    } on Object catch (error) {
      throw FormatException('资料库同步消息格式无效：$error');
    }
  }
}

List<T> _ownSorted<T>(List<T> input, String Function(T) identity) {
  final result = List<T>.of(input)
    ..sort((a, b) => identity(a).compareTo(identity(b)));
  final ids = <String>{};
  for (final item in result) {
    if (!ids.add(identity(item))) {
      throw const FormatException('同步事务包含重复标识符');
    }
  }
  return List<T>.unmodifiable(result);
}

void _exactFields(Map value, Set<String> fields) {
  if (value.length != fields.length || !value.keys.every(fields.contains)) {
    throw const FormatException('同步消息包含不支持或缺失的字段');
  }
}

String _identifier(Object? value) {
  if (value is! String || value.isEmpty) {
    throw const FormatException('同步标识符不能为空');
  }
  return value;
}

void _folderId(String value) {
  if (!RegExp(r'^[a-zA-Z0-9_-]{1,128}$').hasMatch(value)) {
    throw const FormatException('非法文件夹标识符');
  }
}

void _validateFolder(NoteFolder folder) {
  _folderId(folder.id);
  if (folder.parentId != null) _folderId(folder.parentId!);
  if (folder.color < 0 || folder.color > 0xffffffff) {
    throw const FormatException('文件夹颜色超出范围');
  }
}
