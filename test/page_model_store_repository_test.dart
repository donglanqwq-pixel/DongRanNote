import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/page_model_store.dart';

class SpyObject extends NoteObject {
  SpyObject()
    : super(id: 'spy', type: ObjectType.ink, points: [const InkPoint(1, 2)]);
  int encodes = 0;
  int assetReads = 0;
  @override
  String? get assetId {
    assetReads++;
    return super.assetId;
  }

  @override
  Map<String, dynamic> toJson() {
    encodes++;
    return super.toJson();
  }
}

class TypedFixture extends MemoryKeyValueStore implements PageModelStore {
  int typedCalls = 0, rawCalls = 0;
  Map<String, NotePage> lastPages = {};
  Map<String, Uint8List> lastRecords = {};
  void Function()? beforeEncoding;
  @override
  Future<void> commit(
    Map<String, Uint8List> writes, {
    Set<String> deletes = const {},
  }) {
    rawCalls++;
    return super.commit(writes, deletes: deletes);
  }

  @override
  Future<void> commitPages(
    Map<String, NotePage> pages, {
    Map<String, Uint8List> records = const {},
    Set<String> deletes = const {},
  }) async {
    typedCalls++;
    lastPages = Map.of(pages);
    lastRecords = Map.of(records);
    beforeEncoding?.call();
    await super.commit({
      ...records,
      for (final e in pages.entries) e.key: encodeJson(e.value.toJson()),
    }, deletes: deletes);
  }
}

void main() {
  test(
    'save checks the new references and validates the outline before commit',
    () async {
      final store = TypedFixture();
      final repo = await LibraryRepository.open(store: store);
      addTearDown(repo.close);
      final spy = SpyObject();
      final objects = <NoteObject>[spy];
      final original = NotePage(id: 'a', objects: objects);
      objects.clear();
      final note = Notebook(
        id: 'n',
        title: 'delta',
        pages: [
          original,
          NotePage(id: 'b'),
        ],
      );
      await repo.saveNotebook(note);
      expect(original.objects.single, same(spy));
      spy.assetReads = 0;
      final edited = note.copyWith(
        pages: [
          original,
          note.pages.last.copyWith(label: 'changed'),
        ],
      );
      await repo.saveNotebook(edited);
      expect(spy.assetReads, 0);
      expect(store.lastPages.keys, ['page/n/b']);
      expect(edited.copyWith(title: 'rename').pages, same(edited.pages));
      final entry = repo.catalogEntry('n');
      final count = store.commitCount;
      final invalid = [
        edited.copyWith(pages: [original, original]),
        edited.copyWith(
          chapters: [NoteChapter(id: 'c', title: 'chapter', pageId: 'absent')],
        ),
        edited.copyWith(
          pages: [
            original.copyWith(objects: [spy.copyWith(assetId: 'missing')]),
          ],
        ),
      ];
      for (final value in invalid) {
        await expectLater(repo.saveNotebook(value), throwsFormatException);
        expect(store.commitCount, count);
        expect(repo.catalogEntry('n'), same(entry));
        expect(repo.notebook('n'), same(edited));
      }
      await repo.saveNotebook(edited);
    },
  );

  test('explicit typed capability receives unchanged model before any object serialization', () async {
    final store = TypedFixture();
    final repo = await LibraryRepository.open(store: store);
    final object = SpyObject();
    final page = NotePage(id: 'p', objects: [object]);
    final note = Notebook(id: 'n', title: 'typed', pages: [page]);
    store.beforeEncoding = () {
      expect(object.encodes, 0);
    };
    await repo.saveNotebook(note);
    expect(store.lastPages['page/n/p'], same(page));
    expect(store.lastRecords.keys.where((k) => k.startsWith('page/')), isEmpty);
    expect(store.rawCalls, 0);
    expect(store.typedCalls, 1);
    expect(object.encodes, 1);
    store.beforeEncoding = null;
    await repo.saveNotebook(note.copyWith(title: 'metadata only'));
    expect(store.lastPages, isEmpty);
    expect(object.encodes, 1);
    await repo.close();
  });
  test(
    'typed failed commit does not advance repository or durable page',
    () async {
      final store = TypedFixture();
      final repo = await LibraryRepository.open(store: store);
      final note = await repo.createNotebook('old');
      final old = (await store.read('page/${note.id}/${note.pages.first.id}'))!;
      store.failNextCommit = true;
      await expectLater(
        repo.saveNotebook(
          note.copyWith(
            title: 'new',
            pages: [note.pages.first.copyWith(width: 999)],
          ),
        ),
        throwsStateError,
      );
      expect(repo.notebook(note.id)!.title, 'old');
      expect(await store.read('page/${note.id}/${note.pages.first.id}'), old);
    },
  );
  test('backup replacement dispatches all typed pages and catalog in one transaction', () async {
    final source = await LibraryRepository.open(store: MemoryKeyValueStore());
    await source.createNotebook('one');
    await source.createNotebook('two');
    final archive = await source.exportBackup();
    final store = TypedFixture();
    final target = await LibraryRepository.open(store: store);
    await target.restoreBackup(archive, replace: true);
    expect(store.typedCalls, 1);
    expect(store.rawCalls, 0);
    expect(store.lastPages.length, 2);
    expect(store.lastRecords.containsKey('catalog'), isTrue);
    expect((await target.checkIntegrity()).errors, isEmpty);
    final reopened = await LibraryRepository.open(store: store);
    expect(reopened.notebooks.length, 2);
  });
}
