import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/page_model_store.dart';

class SpyObject extends NoteObject {
  SpyObject()
    : super(id: 'spy', type: ObjectType.ink, points: [const InkPoint(1, 2)]);
  int encodes = 0;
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
