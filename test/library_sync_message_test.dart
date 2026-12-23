import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_models.dart';
import 'package:lightweight_notes/data/library_sync_message.dart';
import 'package:lightweight_notes/data/note_sync_message.dart';
import 'package:lightweight_notes/data/note_sync_projection.dart';

import 'note_sync_projection_test.dart' as fixtures;

NoteSyncMessage deletedNote(String id) => NoteSyncMessage.delete(
  noteId: id,
  revisionId: 'r-$id',
  version: const {'d': 1},
);
NoteFolderSyncMessage folderMessage(String id) => NoteFolderSyncMessage.upsert(
  folder: NoteFolder(id: id, name: '目录$id'),
  revisionId: 'r-$id',
  version: const {'d': 1},
);
NoteLibrarySyncMessage frame({
  List<NoteSyncMessage> notebooks = const [],
  List<NoteFolderSyncMessage> folders = const [],
}) => NoteLibrarySyncMessage(
  transactions: [
    NoteLibraryTransaction(id: 'tx', notebooks: notebooks, folders: folders),
  ],
);

void main() {
  test(
    'multiple notebooks and folders retain complete ink and asset declarations',
    () {
      final bytes = Uint8List.fromList([9, 8, 7]);
      final asset = AssetRecord(
        id: 'asset',
        filename: '中文.png',
        mimeType: 'image/png',
        size: bytes.length,
        sha256: sha256.convert(bytes).toString(),
      );
      final original = fixtures.fixture();
      final note = original.copyWith(
        pages: [
          original.pages.first.copyWith(
            objects: [
              ...original.pages.first.objects,
              NoteObject(
                id: 'image',
                type: ObjectType.image,
                assetId: asset.id,
              ),
            ],
          ),
          ...original.pages.skip(1),
        ],
      );
      final projection = NoteSyncProjection.fromSnapshot(
        LibrarySnapshot(
          notebooks: [note],
          folders: [],
          settings: {},
          assets: {asset.id: asset},
          assetBytes: {asset.id: bytes},
        ),
      );
      final snapshot = NoteSyncMessage.snapshot(
        projection: projection,
        revisionId: 'r',
        version: const {'d': 2},
      );
      final secondNote = original.copyWith(id: 'second-note');
      final second = NoteSyncMessage.snapshot(
        projection: NoteSyncProjection.fromSnapshot(
          fixtures.snapshot(secondNote),
        ),
        revisionId: 'second-r',
        version: const {'d': 1},
      );
      final message = frame(
        notebooks: [snapshot, second, deletedNote('other')],
        folders: [folderMessage('first'), folderMessage('second')],
      );
      final decoded = NoteLibrarySyncMessage.decode(message.encode());
      expect(decoded.encode(), message.encode());
      expect(
        decoded.transactions.single.notebooks
            .firstWhere((message) => message.noteId == secondNote.id)
            .materialize()
            .toSnapshot()
            .notebooks
            .single
            .toJson(),
        secondNote.toJson(),
      );
      final restored = decoded.transactions.single.notebooks.firstWhere(
        (message) => message.noteId == note.id,
      );
      expect(restored.toJson(), snapshot.toJson());
      expect(restored.outgoingAttachments, isEmpty);
      expect(
        restored
            .materialize(receivedAttachments: snapshot.outgoingAttachments)
            .toSnapshot()
            .notebooks
            .single
            .toJson(),
        note.toJson(),
      );
      expect(
        restored
            .materialize(receivedAttachments: snapshot.outgoingAttachments)
            .toSnapshot()
            .assets[asset.id]!
            .toJson(),
        asset.toJson(),
      );
      final json = decodeJsonMap(message.encode());
      expect(
        ((json['transactions'] as List).single as Map)['notebooks'],
        everyElement(isA<Map>()),
      );
    },
  );

  test('canonical ordering owns input lists and vectors deeply', () {
    final version = {'z': 2, 'a': 1};
    final parent = {'z': 1};
    final parents = [parent];
    final folder = NoteFolderSyncMessage.upsert(
      folder: const NoteFolder(id: 'folder', name: '名字'),
      revisionId: 'r',
      version: version,
      parents: parents,
    );
    final notebooks = [deletedNote('z'), deletedNote('a')];
    final folders = [folderMessage('z'), folder];
    final transaction = NoteLibraryTransaction(
      id: 'z',
      notebooks: notebooks,
      folders: folders,
    );
    final transactions = [
      transaction,
      NoteLibraryTransaction(id: 'a', notebooks: [deletedNote('first')]),
    ];
    final message = NoteLibrarySyncMessage(transactions: transactions);
    final encoded = message.encode();
    final reordered = NoteLibrarySyncMessage(
      transactions: transactions.reversed
          .map(
            (tx) => NoteLibraryTransaction(
              id: tx.id,
              notebooks: tx.notebooks.reversed.toList(),
              folders: tx.folders.reversed.toList(),
            ),
          )
          .toList(),
    );
    expect(reordered.encode(), encoded);
    version.clear();
    parent.clear();
    parents.clear();
    notebooks.clear();
    folders.clear();
    transactions.clear();
    expect(message.encode(), encoded);
    expect(() => message.transactions.clear(), throwsUnsupportedError);
    expect(() => transaction.notebooks.clear(), throwsUnsupportedError);
    expect(() => transaction.folders.clear(), throwsUnsupportedError);
    expect(() => folder.version.clear(), throwsUnsupportedError);
    expect(() => folder.parents.clear(), throwsUnsupportedError);
    expect(() => folder.parents.first.clear(), throwsUnsupportedError);
  });

  test(
    'empty frame is valid but empty transaction and duplicate identities fail',
    () {
      expect(
        NoteLibrarySyncMessage.decode(
          NoteLibrarySyncMessage(transactions: []).encode(),
        ).transactions,
        isEmpty,
      );
      expect(() => NoteLibraryTransaction(id: 'empty'), throwsFormatException);
      expect(
        () => NoteLibraryTransaction(id: '', notebooks: [deletedNote('x')]),
        throwsFormatException,
      );
      expect(
        () => frame(notebooks: [deletedNote('x'), deletedNote('x')]),
        throwsFormatException,
      );
      expect(
        () => frame(folders: [folderMessage('x'), folderMessage('x')]),
        throwsFormatException,
      );
      for (final duplicate in ['transaction', 'notebook', 'folder']) {
        expect(
          () => NoteLibrarySyncMessage(
            transactions: [
              NoteLibraryTransaction(
                id: 'a',
                notebooks: [deletedNote('a')],
                folders: [folderMessage('a')],
              ),
              NoteLibraryTransaction(
                id: duplicate == 'transaction' ? 'a' : 'b',
                notebooks: [deletedNote(duplicate == 'notebook' ? 'a' : 'b')],
                folders: [folderMessage(duplicate == 'folder' ? 'a' : 'b')],
              ),
            ],
          ),
          throwsFormatException,
        );
      }
      expect(
        frame(
          notebooks: [deletedNote('same')],
          folders: [folderMessage('same')],
        ).transactions,
        hasLength(1),
      );
    },
  );

  test(
    'folder move, trash and permanent deletion are distinct from omission',
    () {
      final moved = NoteFolder(
        id: 'moved',
        name: '移动',
        parentId: 'not-in-frame',
        deletedAt: DateTime.utc(2026, 12, 2),
        createdAt: DateTime.utc(2026),
        color: 0xff123456,
      );
      final message = frame(
        folders: [
          NoteFolderSyncMessage.upsert(
            folder: moved,
            revisionId: 'r',
            version: {},
          ),
          NoteFolderSyncMessage.delete(
            folderId: 'removed',
            revisionId: 'r',
            version: {},
          ),
        ],
      );
      final folders = NoteLibrarySyncMessage.decode(message.encode())
          .transactions
          .single
          .folders;
      expect(folders.first.folder!.toJson(), moved.toJson());
      expect(folders.first.deleted, isFalse);
      expect(folders.last.deleted, isTrue);
      expect(folders.last.folder, isNull);
      expect(folders.last.toJson()['data'], isNull);
      expect(folders.any((folder) => folder.folderId == 'absent'), isFalse);
    },
  );

  test('malformed folder data, identities, parent vectors and types fail', () {
    final source = folderMessage('folder').toJson();
    void rejects(void Function(Map<String, dynamic>) edit) {
      final json = decodeJsonMap(encodeJson(source));
      edit(json);
      expect(() => NoteFolderSyncMessage.fromJson(json), throwsFormatException);
    }

    rejects((j) => j['folderId'] = 'other');
    rejects((j) => j['deleted'] = 'false');
    rejects((j) => j['deleted'] = true);
    rejects((j) => j['data'] = null);
    for (final invalid in [null, '1', -1, 0x100000000]) {
      rejects((j) => (j['data'] as Map)['color'] = invalid);
    }
    rejects((j) => (j['data'] as Map)['id'] = '../invalid');
    rejects((j) => (j['data'] as Map)['parentId'] = '');
    rejects((j) => (j['data'] as Map)['name'] = 1);
    rejects((j) => (j['data'] as Map)['createdAt'] = 'not-date');
    rejects((j) => (j['data'] as Map)['deletedAt'] = 1);
    for (final invalid in <Object?>[
      null,
      {},
      [null],
      [
        {'': 1},
      ],
      [
        {'d': -1},
      ],
      [
        {'d': 1.5},
      ],
      [
        {'d': 9007199254740992},
      ],
      [
        {'d': 1},
        {'d': 1},
      ],
    ]) {
      rejects((j) => j['parents'] = invalid);
    }
    rejects((j) => j['version'] = {'d': -1});
    expect(
      () => NoteFolderSyncMessage.upsert(
        folder: const NoteFolder(id: '../invalid', name: 'n'),
        revisionId: 'r',
        version: {},
      ),
      throwsFormatException,
    );
    expect(
      () => NoteFolderSyncMessage.delete(
        folderId: 'ok',
        revisionId: 'r',
        version: {},
        parents: [
          {'d': 1},
          {'d': 1},
        ],
      ),
      throwsFormatException,
    );
  });

  test(
    'every envelope rejects unknown or missing fields and unknown schema',
    () {
      final message = frame(
        notebooks: [deletedNote('note')],
        folders: [folderMessage('folder')],
      );
      for (final level in [
        'root',
        'transaction',
        'folder',
        'data',
        'notebook',
      ]) {
        final root = decodeJsonMap(message.encode());
        final tx = (root['transactions'] as List).single as Map;
        final folder = (tx['folders'] as List).single as Map;
        final Map target = switch (level) {
          'root' => root,
          'transaction' => tx,
          'folder' => folder,
          'data' => folder['data'] as Map,
          _ => (tx['notebooks'] as List).single as Map,
        };
        for (final field in target.keys.toList()) {
          final old = target.remove(field);
          expect(
            () => NoteLibrarySyncMessage.decode(encodeJson(root)),
            throwsFormatException,
            reason: '$level missing $field',
          );
          target[field] = old;
        }
        target['unknown'] = null;
        expect(
          () => NoteLibrarySyncMessage.decode(encodeJson(root)),
          throwsFormatException,
        );
      }
      for (final schema in [null, 2, 1.0, '1']) {
        final root = decodeJsonMap(message.encode())
          ..['schemaVersion'] = schema;
        expect(
          () => NoteLibrarySyncMessage.decode(encodeJson(root)),
          throwsFormatException,
        );
      }
    },
  );
}
