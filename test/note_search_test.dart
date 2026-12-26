import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/geometry.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/note_text_layout.dart';
import 'package:lightweight_notes/data/derived_cache.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/data/note_search.dart';
import 'package:lightweight_notes/data/page_block_store.dart';
import 'package:lightweight_notes/data/pdf_search_text.dart';

class _Cache implements DerivedCache {
  final entries = <String, (String, Uint8List)>{};
  Completer<void>? pauseSearchWrite;
  final searchWriteStarted = Completer<void>();
  bool failSearchWrite = false;
  @override
  Future<Uint8List?> get(String key, String version) async =>
      entries[key]?.$1 == version ? entries[key]?.$2 : null;
  @override
  Future<bool> containsVersion(String key, String version) async =>
      entries[key]?.$1 == version;
  @override
  Future<void> put(String key, String version, Uint8List data) async {
    if (key.startsWith('s/')) {
      if (!searchWriteStarted.isCompleted) searchWriteStarted.complete();
      await pauseSearchWrite?.future;
      if (failSearchWrite) throw StateError('Cache unavailable');
    }
    entries[key] = (version, data);
  }
  @override
  Future<void> remove(String key) async => entries.remove(key);
  @override
  Future<void> retainKeys(Set<String> keys) async =>
      entries.removeWhere((key, _) => !keys.contains(key));
  @override
  Future<void> close() async {}
}

class _Store extends MemoryKeyValueStore implements DerivedCacheProvider {
  @override
  final _Cache derivedCache = _Cache();
}

class _Media extends MediaService {
  _Media(super.repository);
  int reads = 0;
  bool fail = false;
  Completer<void>? pause;
  @override
  Future<PdfSearchText?> readPdfSearchText(NotePage page) async {
    reads++;
    if (pause != null) await pause!.future;
    if (page.background.kind != BackgroundKind.pdf) return null;
    if (fail) throw const FormatException('PDF unavailable');
    return PdfSearchText(
      text: 'needle needle',
      characterBounds: [
        for (var i = 0; i < 13; i++) Rect.fromLTWH(i * 8, 60, 8, 12),
      ],
    );
  }
}

NoteObject _text(String id, String text, {double rotation = 0}) => NoteObject(
  id: id,
  type: ObjectType.text,
  text: text,
  width: 380,
  height: 120,
  fontSize: 18,
  position: const Offset(40, 80),
  rotation: rotation,
);

Notebook _note(String id, {String title = 'Lecture', List<NotePage>? pages}) =>
    Notebook(
      id: id,
      title: title,
      pages:
          pages ??
          [
            NotePage(id: 'p-$id', objects: [_text('t-$id', 'Needle + needle')]),
          ],
    );

Future<List<NoteSearchHit>> _all(Stream<NoteSearchUpdate> stream) async => [
  for (final update in await stream.toList()) ...update.hits,
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'all literal occurrences keep UTF16 offsets and rotated text boxes',
    () async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      addTearDown(repo.close);
      final media = _Media(repo);
      addTearDown(media.dispose);
      final object = _text('text', '🙂 NeedLe needle +', rotation: math.pi / 3);
      final note = _note(
        'n',
        pages: [
          NotePage(id: 'p', objects: [object]),
        ],
      );
      final hits = await _all(
        NoteSearch(
          repo,
          media,
        ).notebook(note, 'needle', shouldContinue: () => true),
      );
      expect(hits.map((h) => h.start), [3, 10]);
      final painter = layoutNoteText(object);
      final box = painter
          .getBoxesForSelection(
            const TextSelection(baseOffset: 3, extentOffset: 9),
          )
          .single
          .toRect();
      painter.dispose();
      expect(
        hits.first.polygons.single.first,
        objectToPage(object, box.topLeft),
      );
      expect(hits.first.objectId, 'text');
      final plus = await _all(
        NoteSearch(repo, media).notebook(note, '+', shouldContinue: () => true),
      );
      expect(plus, hasLength(1));
    },
  );

  test('cold library searches across notes, preserves data and reuses derived pages', () async {
    final raw = _Store();
    var repo = await LibraryRepository.open(
      store: await PageBlockStore.open(raw),
    );
    await repo.saveNotebook(_note('one', title: 'Needle index'));
    await repo.saveNotebook(_note('two'));
    await repo.close();
    repo = await LibraryRepository.openCatalog(
      store: await PageBlockStore.open(raw),
    );
    addTearDown(repo.close);
    final media = _Media(repo);
    addTearDown(media.dispose);
    final search = NoteSearch(repo, media);
    final before = raw.commitCount;
    final hits = await _all(
      search.library('needle', shouldContinue: () => true),
    );
    expect(hits, hasLength(5));
    expect(hits.where((h) => h.source == NoteSearchSource.title), hasLength(1));
    expect(repo.notebooks, isEmpty);
    expect(raw.commitCount, before);
    expect(media.reads, 2);
    await _all(search.library('needle', shouldContinue: () => true));
    expect(media.reads, 2);
    expect(
      raw.derivedCache.entries.keys.where((k) => k.startsWith('s/')),
      hasLength(2),
    );
    final model = await repo.loadNotebook('two');
    await repo.saveNotebook(
      model.copyWith(
        pages: [
          model.pages.single.copyWith(objects: [_text('t-two', 'changed')]),
        ],
      ),
    );
    final changed = await _all(
      search.library('needle', shouldContinue: () => true),
    );
    expect(changed, hasLength(3));
    expect(media.reads, 3);
    // Derived caches remain outside the logical export/backup record inventory.
    expect((await raw.keys()).any((k) => k.startsWith('s/')), isFalse);
  });

  test(
    'clipped text remains searchable in editor and committed cache',
    () async {
      final raw = _Store();
      final repo = await LibraryRepository.open(
        store: await PageBlockStore.open(raw),
      );
      addTearDown(repo.close);
      final media = _Media(repo);
      addTearDown(media.dispose);
      final object = _text(
        'clipped',
        'First line\nNeedle',
        rotation: .4,
      ).copyWith(height: 20);
      final note = _note(
        'clipped',
        pages: [
          NotePage(id: 'p', objects: [object]),
        ],
      );
      await repo.saveNotebook(note);
      final search = NoteSearch(repo, media);
      for (final stream in [
        search.notebook(note, 'needle', shouldContinue: () => true),
        search.library('needle', shouldContinue: () => true),
        search.library('needle', shouldContinue: () => true),
      ]) {
        final hits = await _all(stream);
        expect(hits, hasLength(1));
        expect(hits.single.start, 11);
        expect(hits.single.polygons, isEmpty);
        expect(hits.single.bounds, objectBounds(object));
        expect(hits.single.objectId, object.id);
      }
    },
  );

  test(
    'PDF has all occurrences; unreadable PDF keeps searchable annotations',
    () async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      addTearDown(repo.close);
      final media = _Media(repo);
      addTearDown(media.dispose);
      final note = _note(
        'n',
        pages: [
          NotePage(
            id: 'p',
            background: const PageBackground(
              kind: BackgroundKind.pdf,
              assetId: 'asset',
            ),
            objects: [_text('annotation', 'needle')],
          ),
        ],
      );
      final search = NoteSearch(repo, media);
      expect(
        await _all(search.notebook(note, 'needle', shouldContinue: () => true)),
        hasLength(3),
      );
      media.fail = true;
      final updates = await search
          .notebook(note, 'needle', shouldContinue: () => true)
          .toList();
      expect(updates.expand((e) => e.hits), hasLength(1));
      expect(updates.where((e) => e.issue != null), hasLength(1));
    },
  );

  test(
    'cancel during extraction does not publish stale result or cache',
    () async {
      final raw = _Store();
      final repo = await LibraryRepository.open(
        store: await PageBlockStore.open(raw),
      );
      addTearDown(repo.close);
      await repo.saveNotebook(_note('one'));
      final media = _Media(repo)..pause = Completer<void>();
      addTearDown(media.dispose);
      var active = true;
      final pending = _all(
        NoteSearch(repo, media).library('needle', shouldContinue: () => active),
      );
      while (media.reads == 0) {
        await Future<void>.delayed(Duration.zero);
      }
      active = false;
      media.pause!.complete();
      expect(await pending, isEmpty);
      expect(raw.derivedCache.entries, isEmpty);
    },
  );

  test(
    'matches precede slow cache admission and writes retain backpressure',
    () async {
      final raw = _Store();
      final repo = await LibraryRepository.open(
        store: await PageBlockStore.open(raw),
      );
      addTearDown(repo.close);
      await repo.saveNotebook(
        _note(
          'one',
          pages: [
            NotePage(id: 'p1', objects: [_text('t1', 'needle')]),
            NotePage(id: 'p2', objects: [_text('t2', 'needle')]),
          ],
        ),
      );
      final media = _Media(repo);
      addTearDown(media.dispose);
      final gate = raw.derivedCache.pauseSearchWrite = Completer<void>();
      final iterator = StreamIterator(
        NoteSearch(repo, media).library('needle', shouldContinue: () => true),
      );
      expect(await iterator.moveNext(), isTrue);
      expect(iterator.current.hits.single.pageId, 'p1');
      expect(raw.derivedCache.searchWriteStarted.isCompleted, isFalse);
      final next = iterator.moveNext();
      await raw.derivedCache.searchWriteStarted.future;
      expect(media.reads, 1);
      gate.complete();
      expect(await next, isTrue);
      expect(iterator.current.hits.single.pageId, 'p2');
      await iterator.cancel();
    },
  );

  test(
    'cancellation after publishing skips optional cache admission',
    () async {
      final raw = _Store();
      final repo = await LibraryRepository.open(
        store: await PageBlockStore.open(raw),
      );
      addTearDown(repo.close);
      await repo.saveNotebook(_note('one'));
      final media = _Media(repo);
      addTearDown(media.dispose);
      var active = true;
      final iterator = StreamIterator(
        NoteSearch(repo, media).library('needle', shouldContinue: () => active),
      );
      expect(await iterator.moveNext(), isTrue);
      active = false;
      expect(await iterator.moveNext(), isFalse);
      expect(raw.derivedCache.searchWriteStarted.isCompleted, isFalse);
    },
  );

  test(
    'cache failure preserves published results without a search issue',
    () async {
      final raw = _Store();
      final repo = await LibraryRepository.open(
        store: await PageBlockStore.open(raw),
      );
      addTearDown(repo.close);
      await repo.saveNotebook(_note('one'));
      final media = _Media(repo);
      addTearDown(media.dispose);
      raw.derivedCache.failSearchWrite = true;
      final updates = await NoteSearch(
        repo,
        media,
      ).library('needle', shouldContinue: () => true).toList();
      expect(updates.expand((update) => update.hits), hasLength(2));
      expect(updates.where((update) => update.issue != null), isEmpty);
    },
  );

  test(
    'replacement after publishing prevents cache writes for the old generation',
    () async {
      final raw = _Store();
      final repo = await LibraryRepository.open(
        store: await PageBlockStore.open(raw),
      );
      addTearDown(repo.close);
      await repo.saveNotebook(_note('one'));
      final backup = await repo.exportBackup();
      final media = _Media(repo);
      addTearDown(media.dispose);
      final iterator = StreamIterator(
        NoteSearch(repo, media).library('needle', shouldContinue: () => true),
      );
      expect(await iterator.moveNext(), isTrue);
      await repo.restoreBackup(backup, replace: true);
      expect(await iterator.moveNext(), isFalse);
      expect(raw.derivedCache.searchWriteStarted.isCompleted, isFalse);
    },
  );
}
