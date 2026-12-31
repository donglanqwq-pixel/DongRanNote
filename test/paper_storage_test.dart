import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/reusable_content.dart';
import 'package:lightweight_notes/data/cooperative_page_encoder.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/page_block_store.dart';
import 'package:lightweight_notes/data/page_blocks.dart';

NoteObject _ink(String id) => NoteObject(
  id: id,
  type: ObjectType.ink,
  groupId: 'group',
  points: List.generate(
    260,
    (i) => InkPoint(i.toDouble(), 2, time: i.toDouble()),
  ),
);

NotePage _paper({String? assetId}) => NotePage(
  id: 'p',
  height: 942,
  objects: [_ink('visible')],
  faces: [
    PaperFace(id: 'base', name: 'Original'),
    PaperFace(id: 'answer', name: 'Answer', objects: [_ink('other')]),
  ],
  folds: [
    PaperFold(
      id: 'closed',
      y: 200,
      extent: 80,
      collapsed: true,
      hidden: {
        'base': [
          (
            slot: 1,
            object: assetId == null
                ? _ink('hidden')
                : NoteObject(
                    id: 'hidden',
                    type: ObjectType.image,
                    assetId: assetId,
                  ),
          ),
        ],
        'answer': [(slot: 0, object: _ink('other-hidden'))],
      },
    ),
    PaperFold(id: 'open', y: 500, extent: 100),
  ],
);

Notebook _note(NotePage page) =>
    Notebook(id: 'n', title: 'Paper', pages: [page]);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'ordinary sheets retain the original list format and reference fast path',
    () {
      final page = NotePage(id: 'p', objects: [_ink('a')]);
      expect(identical(page.objects, page.storedObjects), isTrue);
      expect(page.sourceHeight, page.height);
      expect(page.toJson()['objects'], isA<List>());
      expect(page.toJson().containsKey('paper'), isFalse);
      expect(NotePage.fromJson(page.toJson()).toJson(), page.toJson());
    },
  );

  test(
    'all faces and hidden slots round trip through bounded streaming JSON',
    () async {
      final page = _paper();
      final bytes = (await encodePagesCooperatively([page]))['p']!;
      expect(utf8.decode(bytes), jsonEncode(page.toJson()));
      final restored = NotePage.fromJson(
        jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>,
      );
      expect(restored.toJson(), page.toJson());
      expect(restored.objects.map((o) => o.id), ['visible']);
      expect(restored.storedObjects.map((o) => o.id), [
        'visible',
        'other',
        'hidden',
        'other-hidden',
      ]);
      expect(restored.folds.first.hidden['base']!.single.slot, 1);
      expect(restored.sourceHeight, 842);
      expect(PaperStyle.fromPage(restored).height, 842);
      expect(
        () => (page.toJson()['objects'] as List),
        throwsA(isA<TypeError>()),
      );
    },
  );

  test(
    'blocks keep topology outside metadata and reuse inactive samples',
    () async {
      final codec = PageBlockCodec();
      final page = _paper();
      final first = codec.encode(page);
      final root = jsonDecode(utf8.decode(first.manifest.sublist(5))) as Map;
      expect(root.keys.toSet(), {'page', 'paper', 'objects'});
      expect((root['page'] as Map).containsKey('paper'), isFalse);
      expect(jsonEncode(root['paper']).contains('points'), isFalse);
      final records = Map<String, Uint8List>.of(first.records);
      final next = page.appendObjects([_ink('new')]);
      final update = codec.encode(next, previous: first.state);
      records.addAll(update.records);
      expect(update.encodedObjects, 1);
      final decoded = await codec.decode(
        update.manifest,
        (key) async => records[key],
      );
      expect(decoded.page.toJson(), next.toJson());
    },
  );

  test(
    'hidden-only sheets remain nonblank and retain all asset references',
    () {
      final page = _paper(assetId: 'image').copyWith(objects: const []);
      expect(page.isBlank, isFalse);
      expect(page.assetIds, {'image'});
      expect(page.images, isEmpty);
      expect(
        () => page.folds.first.hidden['base']!.clear(),
        throwsUnsupportedError,
      );
    },
  );

  test('copy and template instantiate remap every stored object and preserve folds', () {
    final page = _paper().mapStoredObjects(
      (o) => o.copyWith(
        link: NoteLink(noteId: 'n', pageId: 'p'),
      ),
    );
    final template = _note(page).copyWith(kind: NotebookKind.template);
    final copied = instantiatePageTemplate(
      template,
      destinationNoteId: 'target',
    );
    expect(copied.storedObjects.length, page.storedObjects.length);
    expect(
      copied.storedObjects
          .map((o) => o.id)
          .toSet()
          .intersection(page.storedObjects.map((o) => o.id).toSet()),
      isEmpty,
    );
    expect(copied.storedObjects.map((o) => o.groupId).toSet(), hasLength(1));
    expect(
      copied.storedObjects.every(
        (o) => o.link!.noteId == 'target' && o.link!.pageId == copied.id,
      ),
      isTrue,
    );
    expect(copied.faces.map((f) => f.id), ['base', 'answer']);
    expect(copied.folds.map((f) => f.id), ['closed', 'open']);
  });

  for (final blocks in [false, true]) {
    test(
      'save, cold reopen, native copy, backup restore and snapshots preserve paper (blocks=$blocks)',
      () async {
        final memory = MemoryKeyValueStore();
        final repo = await LibraryRepository.open(
          store: blocks
              ? await PageBlockStore.open(
                  memory,
                  snapshots: AutomaticSnapshotPolicy.standard,
                )
              : memory,
        );
        addTearDown(repo.close);
        final asset = await repo.putAsset(
          Uint8List.fromList([1, 2, 3]),
          filename: 'hidden.png',
          mimeType: 'image/png',
        );
        final page = _paper(assetId: asset.id);
        await repo.saveNotebook(_note(page));
        final native = await repo.exportNotebookSnapshot(_note(page));
        final imported = await repo.importNative(native);
        expect(imported.pages.single.storedObjects, hasLength(4));
        expect(
          imported
              .pages
              .single
              .folds
              .first
              .hidden['base']!
              .single
              .object
              .assetId,
          asset.id,
        );
        final copy = await repo.copyNotebook('n');
        expect(copy.pages.single.storedObjects, hasLength(4));
        expect(copy.pages.single.faces.map((f) => f.id), ['base', 'answer']);
        final backup = await repo.exportBackup();
        final target = await LibraryRepository.open(
          store: await PageBlockStore.open(MemoryKeyValueStore()),
        );
        addTearDown(target.close);
        await target.restoreBackup(backup, replace: true);
        expect(
          (await target.loadNotebook('n')).pages.single.toJson(),
          page.toJson(),
        );
        expect((await target.checkIntegrity()).isValid, isTrue);
        if (blocks) {
          final saved = (await repo.noteSnapshots('n')).single;
          await repo.saveNotebook(_note(NotePage(id: 'p')));
          await repo.restoreNoteSnapshot('n', saved.id);
          expect(
            (await repo.loadNotebook('n')).pages.single.toJson(),
            page.toJson(),
          );
        }
        final cold = await LibraryRepository.open(
          store: blocks ? await PageBlockStore.open(memory) : memory,
        );
        addTearDown(cold.close);
        expect(
          (await cold.loadNotebook('n')).pages.single.toJson(),
          page.toJson(),
        );
      },
    );
  }

  test(
    'object exchange keeps hidden media dependencies and durable replay',
    () async {
      final source = await LibraryRepository.open(store: MemoryKeyValueStore());
      final targetRaw = MemoryKeyValueStore();
      var target = await LibraryRepository.open(
        store: await PageBlockStore.open(targetRaw),
      );
      addTearDown(source.close);
      final asset = await source.putAsset(
        Uint8List.fromList([9, 7, 5]),
        filename: 'hidden.png',
        mimeType: 'image/png',
      );
      final page = _paper(assetId: asset.id);
      await source.saveNotebook(_note(page));
      final outgoing = await source.exchangeInventory();
      expect(outgoing.dependencies['page/n/p'], contains('asset/${asset.id}'));
      final changes = <String, LibraryExchangeChange>{
        for (final e in outgoing.versions.entries)
          e.key: (
            previous: null,
            version: e.value,
            bytes: await source.readExchangeObject(e.key, e.value),
          ),
      };
      expect(
        await target.applyExchange(
          local: await target.exchangeInventory(),
          changes: changes,
          media: outgoing.assets,
          receipt: (scope: 'peer', id: 'paper-transaction'),
        ),
        isEmpty,
      );
      expect(
        (await target.loadNotebook('n')).pages.single.toJson(),
        page.toJson(),
      );
      await target.close();
      target = await LibraryRepository.open(
        store: await PageBlockStore.open(targetRaw),
      );
      addTearDown(target.close);
      expect(await target.exchangeReceipt('peer'), 'paper-transaction');
      expect(
        await target.applyExchange(
          local: await target.exchangeInventory(),
          changes: changes,
          media: outgoing.assets,
          receipt: (scope: 'peer', id: 'paper-transaction'),
        ),
        isEmpty,
      );
      expect(
        (await target.loadNotebook('n')).pages.single.storedObjects,
        hasLength(4),
      );
      expect(await target.readAsset(asset.id), Uint8List.fromList([9, 7, 5]));
    },
  );

  test('invalid topology rejects missing bodies, repeated face IDs and invalid fold order', () {
    final json = _paper().toJson();
    final group = json['objects'] as Map<String, dynamic>;
    final items = group['items'] as List;
    expect(
      () => NotePage.fromJson({
        ...json,
        'objects': {...group, 'items': items.sublist(1)},
      }),
      throwsFormatException,
    );
    expect(
      () => NotePage(
        id: 'p',
        faces: [
          PaperFace(id: 'same', name: 'a'),
          PaperFace(id: 'same', name: 'b'),
        ],
      ),
      throwsFormatException,
    );
    expect(
      () => NotePage(
        id: 'p',
        folds: [
          PaperFold(id: 'a', y: 100, extent: 10),
          PaperFold(id: 'b', y: 90, extent: 10),
        ],
      ),
      throwsFormatException,
    );
  });
}
