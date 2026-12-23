import 'dart:collection';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:idb_shim/idb_client_memory.dart';
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/indexed_db_key_value_store.dart';
import 'package:lightweight_notes/data/library_repository.dart';

NoteObject _text(String id, String text) => NoteObject(
  id: id,
  type: ObjectType.text,
  text: text,
  position: const Offset(20, 30),
);

Notebook _withText(Notebook note, String id, String text) => note.copyWith(
  pages: [
    note.pages.first.copyWith(
      objects: [...note.pages.first.objects, _text(id, text)],
    ),
    ...note.pages.skip(1),
  ],
);

void main() {
  test('external read-only ink views cannot mutate immutable snapshots', () {
    final source = [const InkPoint(1, 2), const InkPoint(5, 6)];
    final stroke = NoteObject(
      id: 'ink',
      type: ObjectType.ink,
      points: UnmodifiableListView(source),
    );
    final moved = stroke.copyWith(position: const Offset(10, 20));
    source[0] = const InkPoint(500, 600);
    source.add(const InkPoint(700, 800));
    expect(stroke.points, hasLength(2));
    expect(stroke.points.first.offset, const Offset(1, 2));
    expect(
      identical(stroke.points, moved.points),
      isTrue,
      reason: 'Trusted immutable samples must still be shared by transforms',
    );
  });

  for (final action in ['insert', 'duplicate', 'delete', 'reorder']) {
    test(
      'page $action cancels prior edit before recording its own command',
      () {
        var commits = 0;
        final original = _text('object', 'kept');
        final note = Notebook(
          id: 'note',
          title: 'test',
          pages: [
            NotePage(id: 'first', objects: [original]),
            NotePage(id: 'second'),
          ],
        );
        final editor = EditorController(note, onChanged: (_) => commits++);
        editor.selectIds([original.id]);
        editor.beginTransaction('uncommitted drag');
        editor.transformSelection(delta: const Offset(100, 0));
        switch (action) {
          case 'insert':
            editor.insertPage(NotePage(id: 'inserted'));
          case 'duplicate':
            editor.duplicatePage();
          case 'delete':
            editor.deletePage();
          case 'reorder':
            editor.reorderPage(0, 1);
        }
        expect(editor.hasTransaction, isFalse);
        expect(editor.undoCount, 1);
        expect(commits, 1);
        for (final page in editor.notebook.pages) {
          for (final object in page.objects) {
            expect(
              object.position,
              original.position,
              reason: 'The page command must not publish a canceled transform',
            );
          }
        }
        editor.undo();
        expect(editor.notebook.pages.map((page) => page.id), [
          'first',
          'second',
        ]);
        expect(
          editor.notebook.pages.first.objects.single.position,
          original.position,
        );
        editor.dispose();
      },
    );
  }

  test(
    'concurrent title favorite pin mutations retain the latest page',
    () async {
      final store = MemoryKeyValueStore();
      final repository = await LibraryRepository.open(store: store);
      final note = await repository.createNotebook('before');
      final beforeRevision =
          decodeJsonMap((await store.read('catalog'))!)['revision'] as int;
      final edited = _withText(note, 'new-object', 'new content');
      await Future.wait([
        repository.saveNotebook(edited),
        repository.setFavorite(note.id, true),
        repository.setPinned(note.id, true),
        repository.renameNotebook(note.id, 'after'),
      ]);
      final saved = repository.notebook(note.id)!;
      expect(saved.title, 'after');
      expect(saved.favorite, isTrue);
      expect(saved.pinned, isTrue);
      expect(saved.pages.single.objects.single.text, 'new content');
      final revision =
          decodeJsonMap((await store.read('catalog'))!)['revision'] as int;
      expect(revision, greaterThan(beforeRevision));
      await repository.saveNotebook(
        _withText(saved, 'next-object', 'another edit'),
      );
      expect(
        decodeJsonMap((await store.read('catalog'))!)['revision'],
        greaterThan(revision),
        reason: 'Page-only edits also need a distinct browser conflict token',
      );
      await repository.close();
      final reopened = await LibraryRepository.open(store: store);
      expect(reopened.notebook(note.id)!.pages.single.objects, hasLength(2));
      expect(reopened.notebook(note.id)!.favorite, isTrue);
      expect(reopened.notebook(note.id)!.pinned, isTrue);
      await reopened.close();
    },
  );

  test(
    'nested brush settings snapshot inputs and reject read-side mutation',
    () async {
      final store = MemoryKeyValueStore();
      final repository = await LibraryRepository.open(store: store);
      final preset = const BrushPreset(width: 3).toJson();
      final presets = [preset];
      final saving = repository.saveSettings({'brushPresets': presets});
      preset['width'] = 99;
      presets.clear();
      await saving;
      final saved = repository.settings['brushPresets'] as List;
      expect(saved, hasLength(1));
      expect((saved.single as Map)['width'], 3);
      expect(() => (saved.single as Map)['width'] = 77, throwsUnsupportedError);
      expect(() => saved.clear(), throwsUnsupportedError);
      await repository.close();
      final reopened = await LibraryRepository.open(store: store);
      expect(
        ((reopened.settings['brushPresets'] as List).single as Map)['width'],
        3,
      );
      await reopened.close();
    },
  );

  test('failed save can export edited snapshot without clearing close blocker', () async {
    final store = MemoryKeyValueStore();
    final repository = await LibraryRepository.open(store: store);
    final folder = await repository.createFolder('folder');
    var note = await repository.createNotebook('rescue', folderId: folder.id);
    final asset = await repository.putAsset(
      Uint8List.fromList([1, 2, 3, 4]),
      filename: 'original.bin',
    );
    note = note.copyWith(
      pages: [
        note.pages.first.copyWith(
          objects: [
            NoteObject(
              id: 'image',
              type: ObjectType.image,
              assetId: asset.id,
              crop: const Rect.fromLTWH(.25, .1, .5, .8),
              locked: true,
            ),
          ],
        ),
      ],
    );
    await repository.saveNotebook(note);
    final edited = _withText(note, 'new-text', 'unsaved content');
    store.failNextCommit = true;
    await expectLater(repository.saveNotebook(edited), throwsStateError);
    expect(repository.hasUnsavedChanges, isTrue);
    await repository.flushOrThrow(notebookId: 'another-window');
    await expectLater(
      repository.flushOrThrow(notebookId: edited.id),
      throwsStateError,
    );
    final commits = store.commitCount;
    // A second failure stays armed: read-only recovery must not touch storage.
    store.failNextCommit = true;
    final bytes = await repository.exportNotebookSnapshot(edited);
    expect(store.failNextCommit, isTrue);
    expect(store.commitCount, commits);
    final archive = repository.archiveCodec.decode(bytes, expectBackup: false);
    final recovered = archive.snapshot.notebooks.single;
    expect(recovered.folderId, isNull);
    expect(recovered.pages.single.objects.last.text, 'unsaved content');
    expect(recovered.pages.single.objects.first.locked, isTrue);
    expect(
      recovered.pages.single.objects.first.crop,
      note.pages.single.objects.first.crop,
    );
    expect(archive.snapshot.assetBytes[asset.id], [1, 2, 3, 4]);
    final durable = NotePage.fromJson(
      decodeJsonMap(
        (await store.read('page/${note.id}/${note.pages.single.id}'))!,
      ),
    );
    expect(durable.objects, hasLength(1));
    expect(repository.hasUnsavedChanges, isTrue);
    await expectLater(repository.flushOrThrow(), throwsStateError);
    store.failNextCommit = false;
    await repository.saveSettings({'theme': 'dark'});
    expect(repository.lastError, isNull);
    await expectLater(
      repository.flushOrThrow(),
      throwsStateError,
      reason:
          'An unrelated successful transaction must not conceal a failed edit',
    );
    await repository.saveNotebook(edited);
    expect(repository.hasUnsavedChanges, isFalse);
    await repository.flushOrThrow();
    await repository.close();
  });

  test(
    'browser repositories reject stale content and rescue local snapshot',
    () async {
      final factory = newIdbFactoryMemory();
      Future<IndexedDbKeyValueStore> openStore() async =>
          IndexedDbKeyValueStore(
            await factory.open(
              'library',
              version: 1,
              onUpgradeNeeded: (event) =>
                  event.database.createObjectStore('records'),
            ),
          );
      final first = await LibraryRepository.open(store: await openStore());
      final note = await first.createNotebook('shared');
      final second = await LibraryRepository.open(store: await openStore());
      final fromFirst = _withText(note, 'first-text', 'first tab');
      final fromSecond = _withText(
        second.notebook(note.id)!,
        'second-text',
        'second tab',
      );
      await first.saveNotebook(fromFirst);
      await expectLater(
        second.saveNotebook(fromSecond),
        throwsA(isA<StoreConflictException>()),
      );
      expect(second.hasUnsavedChanges, isTrue);
      final bytes = await second.exportNotebookSnapshot(fromSecond);
      final rescue = second.archiveCodec.decode(bytes, expectBackup: false);
      expect(
        rescue.snapshot.notebooks.single.pages.single.objects.single.text,
        'second tab',
      );
      await expectLater(second.flushOrThrow(), throwsStateError);
      final third = await LibraryRepository.open(store: await openStore());
      expect(
        third.notebook(note.id)!.pages.single.objects.single.text,
        'first tab',
      );
      await first.close();
      await second.close();
      await third.close();
    },
  );

  test(
    'old catalog without revision opens and advances on next commit',
    () async {
      final store = MemoryKeyValueStore();
      final repository = await LibraryRepository.open(store: store);
      final note = await repository.createNotebook('legacy');
      await repository.close();
      final catalog = decodeJsonMap((await store.read('catalog'))!)
        ..remove('revision');
      store.records['catalog'] = Uint8List.fromList(
        utf8.encode(jsonEncode(catalog)),
      );
      final reopened = await LibraryRepository.open(store: store);
      await reopened.setPinned(note.id, true);
      expect(decodeJsonMap((await store.read('catalog'))!)['revision'], 1);
      expect(reopened.notebook(note.id)!.pinned, isTrue);
      await reopened.close();
    },
  );
}
