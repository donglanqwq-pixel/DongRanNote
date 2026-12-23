import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/note_sync_projection.dart';
import 'package:lightweight_notes/data/page_block_store.dart';

class PausedAttachmentStore extends MemoryKeyValueStore {
  final entered = Completer<void>(), release = Completer<void>();
  bool pause = false;

  @override
  Future<Uint8List?> read(String key) async {
    if (pause && key.startsWith('asset/')) {
      pause = false;
      entered.complete();
      await release.future;
    }
    return super.read(key);
  }
}

LibrarySnapshot snapshot(Notebook note) => LibrarySnapshot(
  notebooks: [note],
  folders: [],
  settings: {},
  assets: {},
  assetBytes: {},
);

Notebook fixture() => Notebook(
  id: 'note',
  title: '原始身份',
  pages: [
    NotePage(
      id: 'page1',
      objects: [
        NoteObject(
          id: 'ink1',
          type: ObjectType.ink,
          groupId: 'group',
          crossPageId: 'cross',
          points: [
            const InkPoint(
              1.23456789,
              2.3,
              time: 19,
              pressure: .7,
              tilt: .4,
              orientation: .6,
            ),
          ],
        ),
        NoteObject(id: 'text', type: ObjectType.text, text: '原文'),
      ],
    ),
    NotePage(
      id: 'page2',
      objects: [
        NoteObject(id: 'ink2', type: ObjectType.ink, crossPageId: 'cross'),
      ],
    ),
    NotePage(id: 'tail', automaticBlank: true),
  ],
  chapters: [NoteChapter(id: 'chapter', title: '第一章', pageId: 'page1')],
);

void main() {
  test('snapshot retains identities, order, chapters and all ink fields', () {
    final note = fixture();
    final projection = NoteSyncProjection.fromSnapshot(snapshot(note));
    expect(projection.toSnapshot().notebooks.single.toJson(), note.toJson());
    expect(
      projection.records.keys.where((k) => k.kind == NoteSyncRecordKind.object),
      hasLength(3),
    );
    expect(() => projection.records.clear(), throwsUnsupportedError);
    expect(
      () => projection.records.values.first[0] = 0,
      throwsUnsupportedError,
    );
  });

  test('one object edit omits unchanged sampling records', () {
    final note = fixture();
    final next = note.copyWith(
      pages: [
        note.pages[0].copyWith(
          objects: [
            note.pages[0].objects[0],
            note.pages[0].objects[1].copyWith(text: '修改'),
          ],
        ),
        ...note.pages.skip(1),
      ],
    );
    final base = NoteSyncProjection.fromSnapshot(snapshot(note));
    final delta = NoteSyncDelta.between(
      base,
      NoteSyncProjection.fromSnapshot(snapshot(next)),
    );
    expect(delta.upserts.keys.single, (
      kind: NoteSyncRecordKind.object,
      parentId: 'page1',
      id: 'text',
    ));
    expect(delta.removed, isEmpty);
    expect(
      delta.materialize(base).toSnapshot().notebooks.single.toJson(),
      next.toJson(),
    );
  });

  test('page removal, object move and order are reconstructed together', () {
    final note = fixture();
    final next = note.copyWith(
      pages: [
        note.pages[1].copyWith(
          objects: [note.pages[1].objects[0], note.pages[0].objects[1]],
        ),
        note.pages[0].copyWith(objects: [note.pages[0].objects[0]]),
      ],
    );
    final base = NoteSyncProjection.fromSnapshot(snapshot(note));
    final delta = NoteSyncDelta.between(
      base,
      NoteSyncProjection.fromSnapshot(snapshot(next)),
    );
    expect(
      delta.removed,
      contains((kind: NoteSyncRecordKind.page, parentId: 'note', id: 'tail')),
    );
    expect(
      delta.removed,
      contains((
        kind: NoteSyncRecordKind.object,
        parentId: 'page1',
        id: 'text',
      )),
    );
    expect(
      delta.materialize(base).toSnapshot().notebooks.single.toJson(),
      next.toJson(),
    );
    final edited = NoteSyncProjection.fromSnapshot(
      snapshot(note.copyWith(title: '本地新编辑')),
    );
    expect(() => delta.materialize(edited), throwsStateError);
    final other = NoteSyncProjection.fromSnapshot(
      snapshot(note.copyWith(id: 'other')),
    );
    expect(() => NoteSyncDelta.between(base, other), throwsArgumentError);
  });

  test(
    'cold committed snapshot owns only referenced verified attachments',
    () async {
      final raw = MemoryKeyValueStore();
      var repo = await LibraryRepository.open(
        store: await PageBlockStore.open(raw),
      );
      final folder = await repo.createFolder('课程');
      final asset = await repo.putAsset(
        Uint8List.fromList([1, 2, 3]),
        filename: '图.png',
      );
      await repo.putAsset(Uint8List.fromList([9]), filename: '无关.png');
      final note = fixture().copyWith(
        folderId: folder.id,
        pages: [
          NotePage(
            id: 'image_page',
            objects: [
              NoteObject(
                id: 'image',
                type: ObjectType.image,
                assetId: asset.id,
              ),
            ],
          ),
        ],
        chapters: [],
      );
      await repo.saveNotebook(note);
      await repo.close();
      repo = await LibraryRepository.openCatalog(
        store: await PageBlockStore.open(raw),
      );
      addTearDown(repo.close);
      final commits = raw.commitCount;
      final read = (await repo.readCommittedSyncSnapshot(
        'note',
        shouldContinue: () => true,
      ))!;
      final base = NoteSyncProjection.fromSnapshot(read);
      expect(base.toSnapshot().notebooks.single.toJson(), note.toJson());
      expect(base.attachments.keys, [asset.id]);
      expect(() => base.attachments[asset.id]![0] = 9, throwsUnsupportedError);
      final renamed = LibrarySnapshot(
        notebooks: read.notebooks,
        folders: read.folders,
        settings: {},
        assets: {
          asset.id: AssetRecord(
            id: asset.id,
            filename: '改名.png',
            mimeType: asset.mimeType,
            size: asset.size,
            sha256: asset.sha256,
          ),
        },
        assetBytes: read.assetBytes,
      );
      final delta = NoteSyncDelta.between(
        base,
        NoteSyncProjection.fromSnapshot(renamed),
      );
      expect(delta.attachmentWrites, isEmpty);
      expect(delta.upserts.keys.single.kind, NoteSyncRecordKind.asset);
      expect(raw.commitCount, commits);
      expect(repo.notebook('note'), isNull);
    },
  );

  test(
    'bad attachment, missing reference and unsupported schema are rejected',
    () {
      final note = fixture();
      expect(
        () => NoteSyncProjection.fromSnapshot(
          snapshot(
            Notebook(
              id: 'note',
              title: '新格式',
              schemaVersion: 2,
              pages: note.pages,
            ),
          ),
        ),
        throwsFormatException,
      );
      expect(
        () => NoteSyncProjection.fromSnapshot(
          snapshot(
            note.copyWith(
              pages: [
                NotePage(
                  id: 'p',
                  objects: [
                    NoteObject(
                      id: 'i',
                      type: ObjectType.image,
                      assetId: 'missing',
                    ),
                  ],
                ),
              ],
              chapters: [],
            ),
          ),
        ),
        throwsFormatException,
      );
      expect(
        () => NoteSyncProjection.fromSnapshot(
          LibrarySnapshot(
            notebooks: [note],
            folders: [],
            settings: {},
            assets: {
              'asset': const AssetRecord(
                id: 'asset',
                filename: 'x',
                mimeType: 'image/png',
                size: 1,
                sha256: 'bad',
              ),
            },
            assetBytes: {
              'asset': Uint8List.fromList([1]),
            },
          ),
        ),
        throwsFormatException,
      );
    },
  );

  test('cancelled snapshot is not published', () async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    addTearDown(repo.close);
    await repo.saveNotebook(fixture());
    expect(
      await repo.readCommittedSyncSnapshot('note', shouldContinue: () => false),
      isNull,
    );
  });

  test(
    'save while acquiring attachment invalidates the complete snapshot',
    () async {
      final store = PausedAttachmentStore();
      final repo = await LibraryRepository.open(store: store);
      addTearDown(repo.close);
      final asset = await repo.putAsset(
        Uint8List.fromList([1]),
        filename: '图.png',
      );
      await repo.saveNotebook(
        Notebook(
          id: 'note',
          title: '原文',
          pages: [
            NotePage(
              id: 'p',
              objects: [
                NoteObject(id: 'i', type: ObjectType.image, assetId: asset.id),
              ],
            ),
          ],
        ),
      );
      store.pause = true;
      final pending = repo.readCommittedSyncSnapshot(
        'note',
        shouldContinue: () => true,
      );
      await store.entered.future;
      await repo.renameNotebook('note', '新版本');
      store.release.complete();
      expect(await pending, isNull);
    },
  );

  test(
    'attachment delta includes new bytes and removes obsolete references',
    () async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      addTearDown(repo.close);
      final original = fixture();
      final base = NoteSyncProjection.fromSnapshot(snapshot(original));
      final bytes = Uint8List.fromList([4, 5, 6]);
      final asset = await repo.putAsset(bytes, filename: '图.png');
      final nextNote = original.copyWith(
        pages: [
          original.pages.first.copyWith(
            objects: [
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
      final next = NoteSyncProjection.fromSnapshot(
        LibrarySnapshot(
          notebooks: [nextNote],
          folders: [],
          settings: {},
          assets: {asset.id: asset},
          assetBytes: {asset.id: bytes},
        ),
      );
      bytes[0] = 0;
      final delta = NoteSyncDelta.between(base, next);
      expect(delta.attachmentWrites[asset.id], [4, 5, 6]);
      expect(delta.materialize(base).toSnapshot().assetBytes[asset.id], [
        4,
        5,
        6,
      ]);
      final reverse = NoteSyncDelta.between(next, base);
      expect(reverse.materialize(next).attachments, isEmpty);
      expect(
        reverse.removed,
        contains((kind: NoteSyncRecordKind.asset, parentId: '', id: asset.id)),
      );
    },
  );
}
