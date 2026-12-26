import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/note_sync_message.dart';
import 'package:lightweight_notes/data/note_sync_projection.dart';
import 'package:lightweight_notes/data/note_sync_revision.dart';

class _CustodyStore extends MemoryKeyValueStore {
  final reads = <String, int>{};

  @override
  Future<Uint8List?> read(String key) async {
    reads.update(key, (count) => count + 1, ifAbsent: () => 1);
    // Deliberately lend mutable storage buffers to check cache ownership.
    return records[key];
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _CustodyStore store;
  late LibraryRepository repo;

  setUp(() async {
    store = _CustodyStore();
    repo = await LibraryRepository.openCatalog(store: store);
  });
  tearDown(() => repo.close());

  NoteSyncRevision revision(
    String id, {
    String title = 'note',
    String? text,
    AssetRecord? asset,
    Uint8List? attachment,
  }) {
    final projection = NoteSyncProjection.fromSnapshot(
      LibrarySnapshot(
        notebooks: [
          Notebook(
            id: 'note',
            title: title,
            pages: [
              NotePage(
                id: 'page',
                objects: [
                  if (text != null)
                    NoteObject(id: 'text', type: ObjectType.text, text: text),
                  if (asset != null)
                    NoteObject(
                      id: 'image',
                      type: ObjectType.image,
                      assetId: asset.id,
                    ),
                ],
              ),
            ],
          ),
        ],
        folders: const [],
        settings: const {},
        assets: asset == null ? const {} : {asset.id: asset},
        assetBytes: {if (asset != null) asset.id: attachment!},
      ),
    );
    return NoteSyncRevision.fromMessage(
      NoteSyncMessage.snapshot(
        projection: projection,
        revisionId: id,
        version: const {'device': 1},
      ),
      projection: projection,
    );
  }

  String bodyKey(NoteSyncRevision value) =>
      'sync/revisions-v1/${value.contentId.split(':').last}/body';

  Future<void> publish(NoteSyncRevision value) =>
      store.commit({bodyKey(value): value.message.encode()});

  test(
    'identical complete custody reuses only the decoded immutable result',
    () async {
      final value = revision('r1', text: 'ink source' * 60000);
      await publish(value);
      final first = (await repo.readSyncRevision(value.contentId))!;
      store.reads.clear();
      expect(await repo.readSyncRevision(value.contentId), same(first));
      expect(store.reads[bodyKey(value)], 1);
      expect(repo.notebooks, isEmpty);
      expect(
        () => first.message.upserts.values.first[0] = 0,
        throwsUnsupportedError,
      );
      await repo.close();
      repo = await LibraryRepository.openCatalog(store: store);
      expect(await repo.readSyncRevision(value.contentId), isNot(same(first)));
    },
  );

  test(
    'same content identity with changed valid bytes is decoded again',
    () async {
      final value = revision('r1');
      await publish(value);
      final first = await repo.readSyncRevision(value.contentId);
      final changed = revision('r1', title: 'changed');
      await publish(changed);
      final actual = (await repo.readSyncRevision(value.contentId))!;
      expect(actual, isNot(same(first)));
      expect(actual.projection!.toSnapshot().notebooks.single.title, 'changed');
      expect(await repo.readSyncRevision(value.contentId), same(actual));
    },
  );

  test(
    'in-place body damage and missing bodies cannot hit the cache',
    () async {
      final value = revision('r1');
      await publish(value);
      final first = await repo.readSyncRevision(value.contentId);
      final original = value.message.encode();
      store.records[bodyKey(value)]![0] = 0;
      await expectLater(
        repo.readSyncRevision(value.contentId),
        throwsFormatException,
      );
      await store.commit({bodyKey(value): original});
      final restored = await repo.readSyncRevision(value.contentId);
      expect(restored, isNot(same(first)));
      await store.commit({}, deletes: {bodyKey(value)});
      expect(await repo.readSyncRevision(value.contentId), isNull);
      await publish(value);
      expect(
        await repo.readSyncRevision(value.contentId),
        isNot(same(restored)),
      );
    },
  );

  test('attachment hit rereads bytes; corruption, absence and recovery stay visible', () async {
    final bytes = Uint8List.fromList([11, 22, 33]);
    final asset = await repo.putAsset(bytes, filename: 'image.png');
    final value = revision('r1', asset: asset, attachment: bytes);
    await publish(value);
    final root = bodyKey(value).replaceFirst('/body', '');
    final key =
        '$root/asset/${await contentDigest(Uint8List.fromList(asset.id.codeUnits))}';
    await store.commit({key: bytes});
    final first = await repo.readSyncRevision(value.contentId);
    store.reads.clear();
    expect(await repo.readSyncRevision(value.contentId), same(first));
    expect(store.reads[bodyKey(value)], 1);
    expect(store.reads[key], 1);
    store.records[key]![1] = 23;
    store.reads.clear();
    await expectLater(
      repo.readSyncRevision(value.contentId),
      throwsFormatException,
    );
    expect(store.reads[key], 1);
    await store.commit({key: bytes});
    final restored = await repo.readSyncRevision(value.contentId);
    expect(restored, isNot(same(first)));
    await store.commit({}, deletes: {key});
    await expectLater(
      repo.readSyncRevision(value.contentId),
      throwsFormatException,
    );
    await store.commit({key: bytes});
    expect(await repo.readSyncRevision(value.contentId), isNot(same(restored)));
  });

  test(
    'over-capacity scans preserve admitted historical revisions without churn',
    () async {
      final values = [for (var i = 0; i < 40; i++) revision('r$i')];
      for (final value in values) {
        await publish(value);
      }
      final first = await repo.readSyncRevision(values.first.contentId);
      for (var pass = 0; pass < 2; pass++) {
        for (final value in values.skip(1)) {
          await repo.readSyncRevision(value.contentId);
        }
        expect(
          await repo.readSyncRevision(values.first.contentId),
          same(first),
        );
      }
      final uncached = await repo.readSyncRevision(values.last.contentId);
      expect(
        await repo.readSyncRevision(values.last.contentId),
        isNot(same(uncached)),
      );
    },
  );

  test('body plus decoded record budget rejects an oversized entry', () async {
    final value = revision('oversized', text: 'x' * (11 * 1024 * 1024));
    await publish(value);
    final first = await repo.readSyncRevision(value.contentId);
    expect(await repo.readSyncRevision(value.contentId), isNot(same(first)));
    final small = revision('small');
    await publish(small);
    final cached = await repo.readSyncRevision(small.contentId);
    expect(await repo.readSyncRevision(small.contentId), same(cached));
  });

  test(
    'cumulative attachment budget keeps earlier admissions without eviction',
    () async {
      final bytes = Uint8List(9 * 1024 * 1024);
      final asset = await repo.putAsset(bytes, filename: 'large.png');
      final assetSuffix = await contentDigest(
        Uint8List.fromList(asset.id.codeUnits),
      );
      final values = [
        for (var i = 0; i < 3; i++)
          revision('asset-r$i', asset: asset, attachment: bytes),
      ];
      for (final value in values) {
        await publish(value);
        final root = bodyKey(value).replaceFirst('/body', '');
        await store.commit({'$root/asset/$assetSuffix': bytes});
      }
      final first = await repo.readSyncRevision(values.first.contentId);
      await repo.readSyncRevision(values[1].contentId);
      final excess = await repo.readSyncRevision(values.last.contentId);
      expect(
        await repo.readSyncRevision(values.last.contentId),
        isNot(same(excess)),
      );
      expect(await repo.readSyncRevision(values.first.contentId), same(first));
    },
  );
}
