import 'dart:convert';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/note_text_layout.dart';
import 'package:lightweight_notes/data/cooperative_page_encoder.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/page_block_store.dart';

Notebook linkedBook(String id, {String? target}) => Notebook(
  id: id,
  title: id,
  pages: [
    NotePage(
      id: '${id}_first',
      objects: [
        NoteObject(
          id: '${id}_internal',
          type: ObjectType.text,
          text: '内部链接',
          link: NoteLink(
            noteId: id,
            pageId: '${id}_last',
            region: const Rect.fromLTWH(12, 34, 56, 78),
          ),
        ),
        NoteObject(
          id: '${id}_external',
          type: ObjectType.text,
          text: '外部链接',
          link: NoteLink(
            noteId: target ?? 'outside',
            pageId: '${target ?? 'outside'}_last',
          ),
        ),
      ],
    ),
    NotePage(id: '${id}_last'),
  ],
);

NoteLink internal(Notebook book) => book.pages.first.objects.first.link!;
NoteLink external(Notebook book) => book.pages.first.objects.last.link!;

void expectInternalRemapped(Notebook book) {
  expect(internal(book).noteId, book.id);
  expect(internal(book).pageId, book.pages.last.id);
  expect(internal(book).region, const Rect.fromLTWH(12, 34, 56, 78));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('legacy defaults, strict link JSON and immutable nullable copy', () {
    final original = linkedBook('a').pages.first.objects.first;
    expect(
      NoteObject.fromJson({...original.toJson()}..remove('link')).link,
      isNull,
    );
    expect(
      NoteObject.fromJson(original.toJson()).link!.toJson(),
      original.link!.toJson(),
    );
    expect(
      original.copyWith(position: const Offset(2, 3)).link,
      same(original.link),
    );
    expect(original.clone().link, same(original.link));
    expect(original.copyWith(link: null).link, isNull);
    expect(original.link, isNotNull);
    expect(
      NoteLink(noteId: 'a', pageId: 'p').toJson().containsKey('region'),
      isFalse,
    );
    for (final value in [
      null,
      [],
      {},
      {'noteId': '', 'pageId': 'p'},
      {'noteId': 'a', 'pageId': 1},
      for (final region in [
        [0, 0, 0, 1],
        [0, 0, -1, 1],
        [0, 0, 1],
        [0, 0, double.infinity, 1],
        [0, 0, '1', 1],
      ])
        {'noteId': 'a', 'pageId': 'p', 'region': region},
    ]) {
      expect(() => NoteLink.fromJson(value), throwsFormatException);
    }
    expect(
      () => NoteLink(
        noteId: 'a',
        pageId: 'p',
        region: const Rect.fromLTRB(0, 0, double.nan, 1),
      ),
      throwsFormatException,
    );
    expect(
      () => NoteLink(
        noteId: 'a',
        pageId: 'p',
        region: const Rect.fromLTRB(-1e308, 0, 1e308, 1),
      ),
      throwsFormatException,
    );
  });

  test('cooperative encoding and ordinary text edits preserve archived link fields', () async {
    final source = linkedBook('a');
    final encoded = await encodePagesCooperatively(source.pages);
    expect(
      jsonDecode(utf8.decode(encoded[source.pages.first.id]!)),
      source.pages.first.toJson(),
    );
    final editor = EditorController(source);
    addTearDown(editor.dispose);
    final original = editor.page.objects.first;
    editor.updateObject(original.copyWith(text: '编辑后的普通文字'));
    expect(editor.page.objects.first.text, '编辑后的普通文字');
    expect(editor.page.objects.first.link, same(original.link));
    editor.undo();
    expect(editor.page.objects.first.link, same(original.link));
    editor.redo();
    expect(editor.page.objects.first.text, '编辑后的普通文字');
    expect(editor.page.objects.first.link, same(original.link));
  });

  test(
    'cold block storage, copy, import, backup and snapshot retain targets',
    () async {
      final raw = MemoryKeyValueStore();
      var repo = await LibraryRepository.open(
        store: await PageBlockStore.open(
          raw,
          snapshots: AutomaticSnapshotPolicy.standard,
        ),
      );
      await repo.saveNotebook(linkedBook('a'));
      final snapshot = (await repo.noteSnapshots('a')).single;
      repo = await LibraryRepository.openCatalog(
        store: await PageBlockStore.open(raw),
      );
      addTearDown(repo.close);
      final cold = await repo.loadNotebook('a');
      expectInternalRemapped(cold);
      final copy = await repo.copyNotebook('a');
      expect(copy.id, isNot('a'));
      expectInternalRemapped(copy);
      expect(external(copy).noteId, 'outside');
      final imported = await repo.importNative(await repo.exportNative('a'));
      expectInternalRemapped(imported);
      expect(external(imported).noteId, 'outside');
      final backup = await repo.exportBackup();
      final restored = await LibraryRepository.open(
        store: MemoryKeyValueStore(),
      );
      addTearDown(restored.close);
      await restored.restoreBackup(backup, replace: true);
      expect((await restored.loadNotebook('a')).toJson(), cold.toJson());
      final merged = await LibraryRepository.open(store: MemoryKeyValueStore());
      addTearDown(merged.close);
      await merged.restoreBackup(backup);
      for (final entry in merged.catalogEntries) {
        final book = await merged.loadNotebook(entry.id);
        expectInternalRemapped(book);
        expect(external(book).noteId, 'outside');
      }
      await repo.saveNotebook(
        cold.copyWith(
          pages: [
            cold.pages.first.copyWith(objects: []),
            cold.pages.last,
          ],
        ),
      );
      await repo.restoreNoteSnapshot('a', snapshot.id);
      expect(
        internal(await repo.loadNotebook('a')).toJson(),
        internal(cold).toJson(),
      );
      final snapshotCopy = await repo.copyNoteSnapshot('a', snapshot.id);
      expectInternalRemapped(snapshotCopy);
      await repo.recoverNoteSnapshotPages('a', snapshot.id, {'a_first'});
      final recovered = await repo.loadNotebook('a');
      final recoveredPage = recovered.pages.singleWhere(
        (page) => page.id == 'a_first',
      );
      expect(
        recoveredPage.objects.first.link!.toJson(),
        internal(cold).toJson(),
      );
    },
  );

  test('archived link fields do not decorate ordinary canvas text', () {
    final object = linkedBook('a').pages.first.objects.first;
    final painter = layoutNoteText(object);
    final plain = layoutNoteText(object.copyWith(link: null));
    try {
      expect(painter.text!.style!.decoration, isNull);
      expect(painter.size, plain.size);
      expect(painter.text!.toPlainText(), object.text);
      expect(object.link, isNotNull);
    } finally {
      painter.dispose();
      plain.dispose();
    }
  });

  test('archived links do not promote automatic pages during add or copy', () {
    final editor = EditorController(
      Notebook(
        id: 'local',
        title: 'Local',
        pages: [NotePage(id: 'first')],
      ),
      automaticBlankPages: 2,
      clipboard: EditorClipboard(),
    );
    addTearDown(editor.dispose);
    final tailIds = editor.notebook.pages
        .skip(1)
        .map((page) => page.id)
        .toList();
    final archived = NoteObject(
      id: 'archived',
      type: ObjectType.text,
      text: '保留的普通文字',
      crossPageId: 'cross',
      link: NoteLink(noteId: 'local', pageId: tailIds.last),
    );
    editor.addObjectsToPage('first', [archived]);
    expect(editor.undoCount, 1);
    expect(editor.page.objects.single.link, same(archived.link));
    for (final paste in [false, true]) {
      editor.selectIds(['archived']);
      if (paste) {
        editor.copySelection();
        editor.paste();
      } else {
        editor.cloneSelection();
      }
      expect(editor.page.objects, hasLength(2));
      expect(editor.page.objects.last.text, archived.text);
      expect(editor.page.objects.last.link, same(archived.link));
      expect(
        editor.notebook.pages.skip(1).map((page) => page.id).toList(),
        tailIds,
      );
      expect(
        editor.notebook.pages.skip(1).every((page) => page.automaticBlank),
        isTrue,
      );
      editor.undo();
      expect(editor.page.objects, hasLength(1));
    }
    editor.undo();
    expect(editor.page.objects, isEmpty);
    editor.redo();
    expect(editor.page.objects.single.link, same(archived.link));
    expect(
      editor.notebook.pages.skip(1).every((page) => page.automaticBlank),
      isTrue,
    );
  });

  test('batch remaps unique cross-archive targets, keeps ambiguous external identity', () async {
    final source = await LibraryRepository.open(store: MemoryKeyValueStore());
    addTearDown(source.close);
    await source.saveNotebook(linkedBook('a', target: 'b'));
    await source.saveNotebook(linkedBook('b', target: 'a'));
    final a = await source.exportNative('a');
    final b = await source.exportNative('b');
    final target = await LibraryRepository.open(store: MemoryKeyValueStore());
    addTearDown(target.close);
    final unique = await target.importNativeBatch([a, b]);
    expect(external(unique[0]).noteId, unique[1].id);
    expect(external(unique[0]).pageId, unique[1].pages.last.id);
    expect(external(unique[1]).noteId, unique[0].id);
    final repeated = await target.importNativeBatch([a, b, b]);
    expect(external(repeated[0]).noteId, 'b');
    expect(external(repeated[0]).pageId, 'b_last');
    for (final book in repeated) {
      expectInternalRemapped(book);
    }
    expect(internal(repeated[1]).noteId, isNot(internal(repeated[2]).noteId));
    final backup = await source.exportBackup();
    final merged = await LibraryRepository.open(store: MemoryKeyValueStore());
    addTearDown(merged.close);
    await merged.restoreBackup(backup);
    final books = [
      for (final entry in merged.catalogEntries)
        await merged.loadNotebook(entry.id),
    ];
    for (final book in books) {
      final other = books.singleWhere((candidate) => candidate.id != book.id);
      expect(external(book).noteId, other.id);
      expect(external(book).pageId, other.pages.last.id);
    }
  });
}
