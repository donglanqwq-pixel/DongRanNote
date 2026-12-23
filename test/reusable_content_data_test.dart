import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/data/note_search.dart';
import 'package:lightweight_notes/data/page_block_store.dart';

Future<Notebook> _save(
  LibraryRepository repo,
  Notebook source,
  NotebookKind kind, {
  NotePage? page,
  String title = 'Needle reusable',
  int? epoch,
}) => repo.createReusableContent(
  source: source,
  page: page ?? source.pages.first,
  kind: kind,
  title: title,
  expectedRestoreEpoch: epoch ?? repo.restoreEpoch,
);

Notebook _source({String? assetId}) => Notebook(
  id: 'source',
  title: 'Needle source',
  pinned: true,
  favorite: true,
  chapters: [NoteChapter(id: 'chapter', title: 'Chapter', pageId: 'page')],
  pages: [
    NotePage(
      id: 'page',
      automaticBlank: true,
      background: assetId == null
          ? const PageBackground()
          : PageBackground(kind: BackgroundKind.image, assetId: assetId),
      objects: [
        NoteObject(
          id: 'ink',
          type: ObjectType.ink,
          points: const [InkPoint(1.125, 2.25), InkPoint(3.5, 4.75)],
          groupId: 'group',
          crossPageId: 'cross',
          link: NoteLink(noteId: 'source', pageId: 'page'),
        ),
        if (assetId != null)
          NoteObject(id: 'image', type: ObjectType.image, assetId: assetId),
      ],
    ),
    NotePage(id: 'other'),
  ],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('legacy kind defaults and invalid explicit kinds are rejected', () {
    final json = _source().toJson();
    expect(json.containsKey('kind'), isFalse);
    expect(Notebook.fromJson(json).kind, NotebookKind.note);
    final metadata = {
      ...json,
      'pageIds': ['page', 'other'],
    };
    expect(NotebookCatalogEntry(metadata, 1).kind, NotebookKind.note);
    for (final invalid in ['unknown', 3, null]) {
      expect(
        () => Notebook.fromJson({...json, 'kind': invalid}),
        throwsFormatException,
      );
      expect(
        () => NotebookCatalogEntry({...metadata, 'kind': invalid}, 1),
        throwsFormatException,
      );
    }
    for (final kind in NotebookKind.values) {
      expect(
        Notebook.fromJson(_source().copyWith(kind: kind).toJson()).kind,
        kind,
      );
    }
  });

  for (final blocked in [false, true]) {
    test(
      'save current page, cold reopen and rename preserve kind (blocks=$blocked)',
      () async {
        final memory = MemoryKeyValueStore();
        final KeyValueStore store = blocked
            ? await PageBlockStore.open(memory)
            : memory;
        var repo = await LibraryRepository.open(store: store);
        final bytes = Uint8List.fromList([0, 1, 255, 7]);
        final asset = await repo.putAsset(
          bytes,
          filename: 'original.png',
          mimeType: 'image/png',
        );
        final source = _source(assetId: asset.id);
        await repo.saveNotebook(source);
        final before = source.toJson();
        final edited = source.pages.first.copyWith(
          label: 'unsaved current page',
        );
        final saved = await _save(
          repo,
          source,
          NotebookKind.template,
          page: edited,
        );
        final material = await _save(repo, source, NotebookKind.material);
        expect(saved.kind, NotebookKind.template);
        expect(saved.pages, hasLength(1));
        expect(saved.pages.single.label, 'unsaved current page');
        expect(saved.pages.single.automaticBlank, isFalse);
        expect(saved.chapters, isEmpty);
        expect(saved.folderId, isNull);
        expect(saved.pinned, isFalse);
        expect(saved.favorite, isFalse);
        expect(saved.deletedAt, isNull);
        expect(saved.id, isNot(source.id));
        expect(saved.pages.single.id, isNot('page'));
        final ink = saved.pages.single.objects.first;
        expect(ink.id, isNot('ink'));
        expect(ink.groupId, isNot('group'));
        expect(ink.crossPageId, isNot('cross'));
        expect(
          ink.points.map((p) => p.toJson()).toList(),
          source.pages.first.objects.first.points
              .map((p) => p.toJson())
              .toList(),
        );
        expect(ink.link!.noteId, saved.id);
        expect(ink.link!.pageId, saved.pages.single.id);
        expect(material.pages.single.objects.first.link!.noteId, source.id);
        expect(material.pages.single.objects.first.link!.pageId, 'page');
        expect(saved.pages.single.background.assetId, asset.id);
        expect(saved.pages.single.objects.last.assetId, asset.id);
        expect(await repo.readAsset(asset.id), bytes);
        expect(source.toJson(), before);
        expect((await repo.loadNotebook(source.id)).toJson(), before);
        await repo.close();
        repo = await LibraryRepository.openCatalog(
          store: blocked ? await PageBlockStore.open(memory) : memory,
        );
        expect(repo.catalogEntry(saved.id)!.kind, NotebookKind.template);
        expect(repo.queryCatalog().map((e) => e.id), [source.id]);
        expect(repo.queryCatalog(kind: null, allFolders: true), hasLength(3));
        await repo.renameNotebook(saved.id, 'Renamed');
        expect((await repo.loadNotebook(saved.id)).kind, NotebookKind.template);
        expect(repo.catalogEntry(saved.id)!.kind, NotebookKind.template);
        expect((await repo.loadNotebook(saved.id)).title, 'Renamed');
        await repo.trashNotebooks([material.id]);
        expect(
          repo.queryCatalog(trash: true).single.kind,
          NotebookKind.material,
        );
        await repo.close();
        repo = await LibraryRepository.openCatalog(
          store: blocked ? await PageBlockStore.open(memory) : memory,
        );
        expect(repo.catalogEntry(saved.id)!.kind, NotebookKind.template);
        expect(repo.catalogEntry(material.id)!.kind, NotebookKind.material);
        await repo.close();
      },
    );
  }

  test(
    'template external links remain directed to original other pages',
    () async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      addTearDown(repo.close);
      final source = _source();
      await repo.saveNotebook(source);
      final page = source.pages.first.copyWith(
        objects: [
          NoteObject(
            id: 'link',
            type: ObjectType.text,
            text: 'Other page',
            link: NoteLink(noteId: source.id, pageId: 'other'),
          ),
        ],
      );
      final saved = await _save(
        repo,
        source,
        NotebookKind.template,
        page: page,
      );
      expect(saved.pages.single.objects.single.link!.noteId, source.id);
      expect(saved.pages.single.objects.single.link!.pageId, 'other');
      final before = await repo.store.read('catalog');
      await expectLater(
        _save(
          repo,
          source,
          NotebookKind.material,
          page: page.copyWith(
            background: const PageBackground(
              kind: BackgroundKind.image,
              assetId: 'missing',
            ),
          ),
        ),
        throwsFormatException,
      );
      expect(await repo.store.read('catalog'), before);
      expect(repo.catalogEntries, hasLength(2));
    },
  );

  test(
    'ordinary queries and default full text search isolate reusable content',
    () async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      addTearDown(repo.close);
      final source = _source();
      await repo.saveNotebook(source);
      await _save(repo, source, NotebookKind.template);
      await _save(repo, source, NotebookKind.material);
      expect(repo.queryNotebooks().map((e) => e.id), [source.id]);
      expect(
        repo
            .queryNotebooks(kind: NotebookKind.template, allFolders: true)
            .single
            .kind,
        NotebookKind.template,
      );
      final media = MediaService(repo);
      addTearDown(media.dispose);
      final updates = await NoteSearch(
        repo,
        media,
      ).library('Needle', shouldContinue: () => true).toList();
      expect(
        [for (final update in updates) ...update.hits.map((hit) => hit.noteId)],
        [source.id],
      );
    },
  );

  test(
    'backup merge and replacement preserve categories and original media',
    () async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      addTearDown(repo.close);
      final bytes = Uint8List.fromList([5, 4, 3, 2]);
      final asset = await repo.putAsset(
        bytes,
        filename: 'source.png',
        mimeType: 'image/png',
      );
      final source = _source(assetId: asset.id);
      await repo.saveNotebook(source);
      await _save(repo, source, NotebookKind.template);
      await _save(repo, source, NotebookKind.material);
      final backup = await repo.exportBackup();
      for (final replace in [false, true]) {
        final restored = await LibraryRepository.open(
          store: await PageBlockStore.open(MemoryKeyValueStore()),
        );
        try {
          await restored.createNotebook('Existing');
          await restored.restoreBackup(backup, replace: replace);
          final all = restored.queryCatalog(kind: null, allFolders: true);
          expect(all, hasLength(replace ? 3 : 4));
          for (final kind in [NotebookKind.template, NotebookKind.material]) {
            final entry = restored
                .queryCatalog(kind: kind, allFolders: true)
                .single;
            final note = await restored.loadNotebook(entry.id);
            expect(note.kind, kind);
            expect(
              await restored.readAsset(note.pages.single.background.assetId!),
              bytes,
            );
          }
        } finally {
          await restored.close();
        }
      }
    },
  );

  test('purging source retains shared material originals', () async {
    final repo = await LibraryRepository.open(
      store: await PageBlockStore.open(MemoryKeyValueStore()),
    );
    addTearDown(repo.close);
    final bytes = Uint8List.fromList([9, 8, 7]);
    final asset = await repo.putAsset(
      bytes,
      filename: 'source.png',
      mimeType: 'image/png',
    );
    final source = _source(assetId: asset.id);
    await repo.saveNotebook(source);
    final material = await _save(repo, source, NotebookKind.material);
    await repo.trashNotebooks([source.id]);
    await repo.purgeTrashedItems(noteIds: [source.id]);
    expect(repo.catalogEntry(source.id), isNull);
    expect(
      (await repo.loadNotebook(material.id)).pages.single.background.assetId,
      asset.id,
    );
    expect(await repo.readAsset(asset.id), bytes);
  });

  test('failed commits, invalid arguments and stale epochs leave catalog unchanged', () async {
    final store = MemoryKeyValueStore();
    final repo = await LibraryRepository.open(store: store);
    addTearDown(repo.close);
    final source = _source();
    await repo.saveNotebook(source);
    final keys = Set.of(await store.keys());
    final catalog = await store.read('catalog');
    store.failNextCommit = true;
    await expectLater(
      _save(repo, source, NotebookKind.template),
      throwsStateError,
    );
    expect(repo.catalogEntries, hasLength(1));
    expect(await store.read('catalog'), catalog);
    expect(Set.of(await store.keys()), keys);
    expect(repo.hasUnsavedChanges, isFalse);
    await expectLater(
      _save(repo, source, NotebookKind.note),
      throwsArgumentError,
    );
    await expectLater(
      _save(repo, source, NotebookKind.material, title: '  '),
      throwsFormatException,
    );
    final epoch = repo.restoreEpoch;
    final backup = await repo.exportBackup();
    await repo.restoreBackup(backup, replace: true);
    await expectLater(
      _save(repo, source, NotebookKind.material, epoch: epoch),
      throwsStateError,
    );
    expect(repo.catalogEntries, hasLength(1));
    await _save(repo, source, NotebookKind.material);
    expect(repo.catalogEntries, hasLength(2));
  });
}
