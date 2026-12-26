import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/library_sync_message.dart';
import 'package:lightweight_notes/data/note_sync_commit.dart';
import 'package:lightweight_notes/data/note_sync_message.dart';
import 'package:lightweight_notes/data/note_sync_projection.dart';
import 'package:lightweight_notes/data/note_sync_revision.dart';
import 'package:lightweight_notes/data/page_block_store.dart';
import 'package:lightweight_notes/platform/native_sync_sdk.dart';
import 'package:lightweight_notes/platform/note_sync_business.dart';
import 'package:lightweight_notes/platform/note_sync_metadata.dart';
import 'package:lightweight_notes/platform/storage_io.dart';

Future<Map<String, Object>> reconcileOnWorker(
  String directory,
  NoteSyncCommitReceipt first,
  NoteSyncCommitReceipt second,
  Map<String, NativeArchivedRevision> firstRefs,
  Map<String, NativeArchivedRevision> secondRefs,
) => Isolate.run(
  () => reconcileNative(directory, first, second, firstRefs, secondRefs),
);

Future<void> reconcileUnknownOnWorker(
  String directory,
  NoteSyncCommitReceipt result,
  Map<String, NativeArchivedRevision> refs,
) => Isolate.run(() async {
  final sdk = loadNoteSyncSdk(
    packagedLibraryPath: File(
      'third_party/globalsend_sdk/windows/globalsend_sdk.dll',
    ).absolute.path,
  );
  final custody = await Directory('$directory/custody').create(recursive: true);
  final store = sdk.openBatchStore(
    NativeBatchOptions(
      databasePath: '$directory/sdk.sqlite',
      privateAttachmentRoot: custody.path,
      applicationId: 'note-app',
      spaceId: 'space',
      replicaId: 'receiver',
      maxRecordBytes: 1048576,
      maxAttachmentBytes: 1048576,
    ),
  );
  try {
    final records = NoteSyncMetadata(sdk: sdk, store: store)
        .reconcileLibraryBusinessReceipt(
          result: result,
          revisions: refs,
          catalogId: 'library',
          traversalBudget: 100,
        );
    if (records.isNotEmpty ||
        store.conflictsList('library') != null ||
        refs.values.any(
          (r) => store.revisionLookup(r.objectId, r.version) == null,
        )) {
      throw StateError(
        'Unknown provenance must preserve the graph without inventing a device',
      );
    }
  } finally {
    store.close();
  }
});

Future<Map<String, Object>> reconcileNative(
  String directory,
  NoteSyncCommitReceipt first,
  NoteSyncCommitReceipt second,
  Map<String, NativeArchivedRevision> firstRefs,
  Map<String, NativeArchivedRevision> secondRefs,
) async {
  final sdk = loadNoteSyncSdk(
    packagedLibraryPath: File(
      'third_party/globalsend_sdk/windows/globalsend_sdk.dll',
    ).absolute.path,
  );
  final custody = await Directory('$directory/custody').create(recursive: true);
  final options = NativeBatchOptions(
    databasePath: '$directory/sdk.sqlite',
    privateAttachmentRoot: custody.path,
    applicationId: 'note-app',
    spaceId: 'space',
    replicaId: 'receiver',
    maxRecordBytes: 8 * 1024 * 1024,
    maxAttachmentBytes: 16 * 1024 * 1024,
  );
  var store = sdk.openBatchStore(options);
  try {
    var metadata = NoteSyncMetadata(sdk: sdk, store: store);
    metadata.reconcileLibraryBusinessReceipt(
      result: first,
      revisions: firstRefs,
      catalogId: 'library',
      traversalBudget: 100,
    );
    final records = metadata.reconcileLibraryBusinessReceipt(
      result: second,
      revisions: secondRefs,
      catalogId: 'library',
      traversalBudget: 100,
    );
    final count = records.length;
    final seq = store.metadataSequence;
    store.close();
    store = sdk.openBatchStore(options);
    metadata = NoteSyncMetadata(sdk: sdk, store: store);
    metadata.reconcileLibraryBusinessReceipt(
      result: second,
      revisions: secondRefs,
      catalogId: 'library',
      traversalBudget: 100,
    );
    return {
      'count': count,
      'unchanged': seq == store.metadataSequence,
      'objects': store
          .conflictsList('library')!
          .conflicts
          .map((c) => c.metadata.objectId)
          .toList(),
    };
  } finally {
    store.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root, directory;
  late LibraryRepository source, receiver;
  late NoteSyncBusiness business;
  var counter = 0;
  Future<LibraryRepository> open(String name) async =>
      LibraryRepository.openCatalog(
        store: await PageBlockStore.open(
          await FileKeyValueStore.open(Directory('${directory.path}/$name')),
        ),
      );
  setUp(() async {
    root = Directory('build/tool-temp').absolute;
    await root.create(recursive: true);
    directory = await root.createTemp('note-library-business-');
    source = await open('source');
    receiver = await open('receiver');
    business = NoteSyncBusiness(
      repository: receiver,
      sdk: loadNoteSyncSdk(
        packagedLibraryPath: File(
          'third_party/globalsend_sdk/windows/globalsend_sdk.dll',
        ).absolute.path,
      ),
      replicaId: 'receiver',
      applicationId: 'note-app',
      spaceId: 'space',
    );
    counter = 0;
  });
  tearDown(() async {
    await source.close();
    await receiver.close();
    if (directory.absolute.parent.path != root.path) {
      throw StateError('Unsafe cleanup');
    }
    await directory.delete(recursive: true);
  });
  Future<NoteSyncProjection> projection(String id) async =>
      NoteSyncProjection.fromSnapshot(
        (await source.readCommittedSyncSnapshot(
          id,
          shouldContinue: () => true,
        ))!,
      );
  Future<NoteSyncCommitReceipt> apply(
    List<NoteLibraryTransaction> transactions, {
    Map<String, Uint8List> attachments = const {},
    String? sourceDeviceId = 'source-device',
  }) async {
    final key = NoteSyncCommitKey(
      applicationId: 'note-app',
      spaceId: 'space',
      replicaId: 'receiver',
      businessEpoch: await business.currentEpoch(),
      sourceReplicaId: 'source',
      batchId: 'b${++counter}',
      contentDigest: Uint8List.fromList(List.filled(32, counter)),
    );
    await business.apply(
      NoteSyncIncomingBatch(
        key: key,
        sourceDeviceId: sourceDeviceId,
        payload: NoteLibrarySyncMessage(transactions: transactions).encode(),
        attachments: attachments,
      ),
    );
    return (await business.lookup(key))!;
  }

  Future<
    ({
      NoteFolder folder,
      Notebook note,
      Notebook other,
      NoteSyncProjection first,
      NoteSyncProjection otherFirst,
      NoteSyncCommitReceipt receipt,
    })
  >
  seed() async {
    final folder = await source.createFolder('共同目录');
    final empty = await source.createFolder('空目录');
    final asset = await source.putAsset(
      Uint8List.fromList([0, 255, 127, 9]),
      filename: '原图.bin',
    );
    final note = Notebook(
      id: 'note',
      title: '原稿',
      folderId: folder.id,
      pages: [
        NotePage(
          id: 'p',
          objects: [
            NoteObject(
              id: 'ink',
              type: ObjectType.ink,
              points: [const InkPoint(1.23456789, 5.6, pressure: .7)],
            ),
            NoteObject(id: 'image', type: ObjectType.image, assetId: asset.id),
          ],
        ),
      ],
    );
    final other = Notebook(
      id: 'other',
      title: '独立原稿',
      pages: [NotePage(id: 'q', objects: [])],
    );
    await source.saveNotebook(note);
    await source.saveNotebook(other);
    final first = await projection('note'),
        otherFirst = await projection('other');
    final receipt = await apply([
      NoteLibraryTransaction(
        id: 'initial',
        notebooks: [
          NoteSyncMessage.snapshot(
            projection: first,
            revisionId: 'n1',
            version: {'source': 1},
          ),
          NoteSyncMessage.snapshot(
            projection: otherFirst,
            revisionId: 'm1',
            version: {'source': 1},
          ),
        ],
        folders: [
          for (final f in [folder, empty])
            NoteFolderSyncMessage.upsert(
              folder: f,
              revisionId: '${f.id}-1',
              version: {'source': 1},
            ),
        ],
      ),
    ], attachments: first.attachments);
    expect((await receiver.loadNotebook('note')).toJson(), note.toJson());
    expect(receiver.folder(empty.id)!.name, '空目录');
    expect(await receiver.readAsset(asset.id), [0, 255, 127, 9]);
    return (
      folder: folder,
      note: note,
      other: other,
      first: first,
      otherFirst: otherFirst,
      receipt: receipt,
    );
  }

  test('one library space retains a whole related conflict while applying independent delta and persists native conflict facts', () async {
    final s = await seed();
    final firstRefs = await business.revisionMetadata(s.receipt);
    final local = s.note.copyWith(title: '本地未发送原稿');
    await receiver.saveNotebook(local);
    await source.saveNotebook(s.note.copyWith(title: '远端改稿'));
    await source.saveNotebook(s.other.copyWith(title: '独立第二稿'));
    final next = await projection('note'),
        nextOther = await projection('other');
    final result = await apply([
      NoteLibraryTransaction(
        id: 'related',
        notebooks: [
          NoteSyncMessage.delta(
            base: s.first,
            next: next,
            baseRevisionId: 'n1',
            baseVersion: {'source': 1},
            revisionId: 'n2',
            version: {'source': 2},
          ),
        ],
        folders: [
          NoteFolderSyncMessage.upsert(
            folder: s.folder.copyWith(name: '关联改名'),
            revisionId: '${s.folder.id}-2',
            version: {'source': 2},
            parents: [
              {'source': 1},
            ],
          ),
        ],
      ),
      NoteLibraryTransaction(
        id: 'independent',
        notebooks: [
          NoteSyncMessage.delta(
            base: s.otherFirst,
            next: nextOther,
            baseRevisionId: 'm1',
            baseVersion: {'source': 1},
            revisionId: 'm2',
            version: {'source': 2},
          ),
        ],
      ),
    ]);
    expect((await receiver.loadNotebook('note')).title, local.title);
    expect(receiver.folder(s.folder.id)!.name, s.folder.name);
    expect((await receiver.loadNotebook('other')).title, '独立第二稿');
    final facts = (decodeJsonMap(result.receipt)['transactions'] as List)
        .cast<Map>();
    expect(
      facts.singleWhere((t) => t['id'] == 'related')['outcome'],
      'retainedConflict',
    );
    expect(
      facts.singleWhere((t) => t['id'] == 'independent')['outcome'],
      'applied',
    );
    final refs = await business.revisionMetadata(result);
    final sdkDirectory = '${directory.path}/sdk';
    final native = await reconcileOnWorker(
      sdkDirectory,
      s.receipt,
      result,
      firstRefs,
      refs,
    );
    expect(native['count'], 2);
    expect(
      native['objects'],
      containsAll(['notebook/note', 'folder/${s.folder.id}']),
    );
    expect(native['unchanged'], true);
    // A folder delete cannot consume an unseen local note, but does not block
    // an unrelated remote notebook in the same transport batch.
    await source.saveNotebook(s.other.copyWith(title: '独立第三稿'));
    final third = await projection('other');
    final blocked = await apply([
      NoteLibraryTransaction(
        id: 'delete-folder',
        folders: [
          NoteFolderSyncMessage.delete(
            folderId: s.folder.id,
            revisionId: 'folder-delete',
            version: {'source': 3},
            parents: [
              {'source': 1},
            ],
          ),
        ],
      ),
      NoteLibraryTransaction(
        id: 'independent',
        notebooks: [
          NoteSyncMessage.delta(
            base: nextOther,
            next: third,
            baseRevisionId: 'm2',
            baseVersion: {'source': 2},
            revisionId: 'm3',
            version: {'source': 3},
          ),
        ],
      ),
    ]);
    expect((await receiver.loadNotebook('other')).title, '独立第三稿');
    expect(receiver.folder(s.folder.id), isNotNull);
    final blockedFacts =
        (decodeJsonMap(blocked.receipt)['transactions'] as List).cast<Map>();
    expect(
      blockedFacts.singleWhere((t) => t['id'] == 'delete-folder')['reason'],
      'topology',
    );
    await receiver.close();
    receiver = await open('receiver');
    expect((await receiver.loadNotebook('note')).title, local.title);
    expect(
      (await receiver.lookupSyncApplication(result.key))!.toJson(),
      result.toJson(),
    );
    expect(
      await receiver.readSyncRevision(
        NoteSyncRevision.contentIdFor('note', 'n2'),
      ),
      isNotNull,
    );
  }, skip: !Platform.isWindows);

  test('related trash and permanent removal preserve history and complete proof across reopen', () async {
    final s = await seed();
    final deletedAt = DateTime.utc(2026, 12, 2);
    await source.saveNotebook(s.note.copyWith(deletedAt: deletedAt));
    final trashed = await projection('note');
    await apply([
      NoteLibraryTransaction(
        id: 'trash',
        notebooks: [
          NoteSyncMessage.snapshot(
            projection: trashed,
            revisionId: 'n2',
            version: {'source': 2},
            parents: [
              {'source': 1},
            ],
          ),
        ],
        folders: [
          NoteFolderSyncMessage.upsert(
            folder: s.folder.copyWith(deletedAt: deletedAt),
            revisionId: 'f2',
            version: {'source': 2},
            parents: [
              {'source': 1},
            ],
          ),
        ],
      ),
    ], attachments: trashed.attachments);
    expect(receiver.folder(s.folder.id)!.deletedAt, deletedAt);
    expect(receiver.catalogEntry('note')!.deletedAt, deletedAt);
    final proof = await apply([
      NoteLibraryTransaction(
        id: 'purge',
        notebooks: [
          NoteSyncMessage.delete(
            noteId: 'note',
            revisionId: 'n3',
            version: {'source': 3},
            parents: [
              {'source': 2},
            ],
          ),
        ],
        folders: [
          NoteFolderSyncMessage.delete(
            folderId: s.folder.id,
            revisionId: 'f3',
            version: {'source': 3},
            parents: [
              {'source': 2},
            ],
          ),
        ],
      ),
    ]);
    expect(receiver.catalogEntry('note'), isNull);
    expect(receiver.folder(s.folder.id), isNull);
    expect(receiver.catalogEntry('other'), isNotNull);
    await receiver.close();
    receiver = await open('receiver');
    expect(receiver.catalogEntry('note'), isNull);
    expect(
      (await receiver.lookupSyncApplication(proof.key))!.toJson(),
      proof.toJson(),
    );
    expect(
      await receiver.readSyncRevision(
        NoteSyncRevision.contentIdFor('note', 'n1'),
      ),
      isNotNull,
    );
    expect(
      (await receiver.readSyncRevision(
        NoteSyncRevision.contentIdFor('note', 'n3'),
      ))!.deleted,
      true,
    );
  }, skip: !Platform.isWindows);

  test('legacy source without device provenance keeps valid application and structured branch facts', () async {
    final s = await seed();
    await source.saveNotebook(s.note.copyWith(title: '无来源标签的合法更新'));
    final second = await projection('note');
    final accepted = await apply([
      NoteLibraryTransaction(
        id: 'legacy-update',
        notebooks: [
          NoteSyncMessage.delta(
            base: s.first,
            next: second,
            baseRevisionId: 'n1',
            baseVersion: {'source': 1},
            revisionId: 'legacy-2',
            version: {'source': 2},
          ),
        ],
      ),
    ], sourceDeviceId: null);
    expect((await receiver.loadNotebook('note')).title, '无来源标签的合法更新');
    expect(decodeJsonMap(accepted.receipt)['sourceDeviceId'], isNull);
    await receiver.saveNotebook(
      (await receiver.loadNotebook('note')).copyWith(title: '保留本地原稿'),
    );
    await source.saveNotebook(s.note.copyWith(title: '无标签并发分支'));
    final third = await projection('note');
    final conflict = await apply([
      NoteLibraryTransaction(
        id: 'legacy-conflict',
        notebooks: [
          NoteSyncMessage.delta(
            base: second,
            next: third,
            baseRevisionId: 'legacy-2',
            baseVersion: {'source': 2},
            revisionId: 'legacy-3',
            version: {'source': 3},
          ),
        ],
      ),
    ], sourceDeviceId: null);
    final facts =
        (decodeJsonMap(conflict.receipt)['transactions'] as List).single as Map;
    expect(facts['outcome'], 'retainedConflict');
    expect((await receiver.loadNotebook('note')).title, '保留本地原稿');
    expect(
      await receiver.readSyncRevision(
        NoteSyncRevision.contentIdFor('note', 'legacy-3'),
      ),
      isNotNull,
    );
    await reconcileUnknownOnWorker(
      '${directory.path}/unknown-sdk',
      conflict,
      await business.revisionMetadata(conflict),
    );
  }, skip: !Platform.isWindows);
}
