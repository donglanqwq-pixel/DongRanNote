import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/derived_cache.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/data/note_ocr_index.dart';
import 'package:lightweight_notes/data/note_search.dart';
import 'package:lightweight_notes/data/page_block_store.dart';
import 'package:lightweight_notes/platform/system_ocr.dart';

class _Ocr extends SystemOcr {
  bool enabled = true, fail = false;
  int calls = 0;
  @override
  Future<SystemOcrCapabilities> capabilities() async => enabled
      ? const SystemOcrCapabilities(
          languages: ['en-US'],
          maxImageDimension: 1000,
        )
      : SystemOcrCapabilities.unavailable;
  @override
  Future<SystemOcrResult?> recognize(
    Uint8List bytes, {
    String? language,
  }) async {
    calls++;
    if (fail) throw StateError('system recognition failed');
    return const SystemOcrResult(
      size: Size(100, 200),
      language: 'en-US',
      lines: [
        SystemOcrLine('needle 😀 needle', [
          SystemOcrWord('needle', Rect.fromLTWH(10, 20, 30, 10)),
          SystemOcrWord('😀', Rect.fromLTWH(45, 20, 10, 10)),
          SystemOcrWord('needle', Rect.fromLTWH(60, 20, 30, 10)),
        ]),
      ],
    );
  }
}

class _Cache implements DerivedCache {
  final rows = <String, (String, Uint8List)>{};
  @override
  Future<Uint8List?> get(String key, String version) async =>
      rows[key]?.$1 == version ? rows[key]?.$2 : null;
  @override
  Future<void> put(String key, String version, Uint8List data) async {
    rows[key] = (version, data);
  }

  @override
  Future<bool> containsVersion(String key, String version) async =>
      rows[key]?.$1 == version;
  @override
  Future<void> remove(String key) async {
    rows.remove(key);
  }

  @override
  Future<void> retainKeys(Set<String> keys) async {
    rows.removeWhere((k, _) => !keys.contains(k));
  }

  @override
  Future<void> close() async {}
}

class _Store extends MemoryKeyValueStore implements DerivedCacheProvider {
  @override
  final _Cache derivedCache = _Cache();
}

class _SearchReads extends MemoryKeyValueStore {
  final reads = <String>[];

  @override
  Future<Uint8List?> read(String key) async {
    if (key.startsWith('page/') || key.startsWith('navigation/')) {
      reads.add(key);
    }
    return super.read(key);
  }
}

NotePage _page({PageBackground background = const PageBackground()}) =>
    NotePage(
      id: 'page',
      width: 400,
      height: 800,
      background: background,
      objects: [
        NoteObject(
          id: 'ink',
          type: ObjectType.ink,
          points: [const InkPoint(10, 20)],
        ),
        NoteObject(
          id: 'text',
          type: ObjectType.text,
          text: 'already searchable',
        ),
      ],
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('a missing last page cannot hide other text or OCR hits', () async {
    final store = _SearchReads();
    final writer = await LibraryRepository.open(store: store);
    await writer.saveNotebook(
      Notebook(
        id: 'book',
        title: 'Course',
        pages: [
          NotePage(id: 'missing'),
          NotePage(
            id: 'typed',
            objects: [
              NoteObject(
                id: 'typed-text',
                type: ObjectType.text,
                text: 'needle',
              ),
            ],
          ),
          _page(),
        ],
      ),
    );
    await writer.rememberNotebookPage('book', 'missing');
    await writer.close();
    store.records.remove('page/book/missing');
    final repo = await LibraryRepository.openCatalog(store: store);
    addTearDown(repo.close);
    final media = MediaService(repo);
    addTearDown(media.dispose);
    final ocr = NoteOcrIndex(
      repo,
      media,
      system: _Ocr(),
      rasterize: (_, _) async => Uint8List(1),
    );
    store.reads.clear();
    final updates = await NoteSearch(
      repo,
      media,
      ocr: ocr,
    ).library('needle', shouldContinue: () => true).toList();
    expect(
      updates.where((u) => u.issue != null).single.issue,
      contains('第 1 页'),
    );
    final hits = updates.expand((u) => u.hits);
    expect(hits.map((hit) => hit.pageId), ['typed', 'page', 'page']);
    expect(hits.last.source, NoteSearchSource.ocr);
    expect(store.reads, [
      'page/book/missing',
      'page/book/typed',
      'page/book/page',
      'page/book/page',
    ]);
    expect(repo.notebooks, isEmpty);
    final opened = await repo.openNotebookPage(
      'book',
      initialPageId: hits.first.pageId,
    );
    expect(opened.notebook.pages.single.objects.single.text, 'needle');
    await expectLater(repo.loadNotebook('book'), throwsFormatException);
  });

  for (final library in [false, true]) {
    test(
      'slow first-page OCR cannot block later ordinary hits library=$library',
      () async {
        final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
        addTearDown(repo.close);
        final media = MediaService(repo);
        addTearDown(media.dispose);
        final note = Notebook(
          id: 'first',
          title: 'first',
          pages: [
            _page(),
            NotePage(
              id: 'later',
              objects: [
                NoteObject(
                  id: 'later-text',
                  type: ObjectType.text,
                  text: 'needle',
                ),
              ],
            ),
          ],
        );
        await repo.saveNotebook(note);
        await repo.saveNotebook(
          Notebook(
            id: 'second',
            title: 'needle title',
            pages: [NotePage(id: 'second-page')],
          ),
        );
        final gate = Completer<Uint8List>(), started = Completer<void>();
        final service = NoteOcrIndex(
          repo,
          media,
          system: _Ocr(),
          rasterize: (_, _) {
            started.complete();
            return gate.future;
          },
        );
        final search = NoteSearch(repo, media, ocr: service);
        final updates = <NoteSearchUpdate>[];
        final stream = library
            ? search.library('needle', shouldContinue: () => true)
            : search.notebook(note, 'needle', shouldContinue: () => true);
        final pending = stream.forEach(updates.add);
        await started.future;
        final beforeRecognition = updates.expand((u) => u.hits).toList();
        expect(
          beforeRecognition.any((h) => h.objectId == 'later-text'),
          isTrue,
        );
        if (library) {
          expect(
            beforeRecognition.any(
              (h) => h.noteId == 'second' && h.source == NoteSearchSource.title,
            ),
            isTrue,
          );
        }
        expect(
          beforeRecognition.where((h) => h.source == NoteSearchSource.ocr),
          isEmpty,
        );
        gate.complete(Uint8List(1));
        await pending;
        expect(
          updates
              .expand((u) => u.hits)
              .where((h) => h.source == NoteSearchSource.ocr),
          hasLength(2),
        );
      },
    );
  }
  test(
    'search delivers ordinary matches before OCR and maps recognized hits',
    () async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      addTearDown(repo.close);
      final media = MediaService(repo);
      addTearDown(media.dispose);
      final gate = Completer<Uint8List>(), started = Completer<void>();
      final page = _page().copyWith(
        objects: [
          ..._page().objects,
          NoteObject(
            id: 'query',
            type: ObjectType.text,
            text: 'needle',
            width: 100,
            height: 30,
          ),
        ],
      );
      final index = NoteOcrIndex(
        repo,
        media,
        system: _Ocr(),
        rasterize: (_, _) {
          started.complete();
          return gate.future;
        },
      );
      final updates = <NoteSearchUpdate>[];
      final pending = NoteSearch(repo, media, ocr: index)
          .notebook(
            Notebook(id: 'n', title: 'test', pages: [page]),
            'needle',
            shouldContinue: () => true,
          )
          .forEach(updates.add);
      await started.future;
      expect(
        updates.expand((u) => u.hits).single.source,
        NoteSearchSource.text,
      );
      gate.complete(Uint8List(1));
      await pending;
      final hits = updates
          .expand((u) => u.hits)
          .where((h) => h.source == NoteSearchSource.ocr)
          .toList();
      expect(hits, hasLength(2));
      expect(hits.first.location, '第 1 页 · 识别文字');
      expect(
        (hits.first.bounds!.center - const Offset(100, 100)).distance,
        lessThan(.001),
      );
      expect(hits.last.start, 10);
    },
  );
  test('library search retains committed OCR and cancellation suppresses late hits', () async {
    final repo = await LibraryRepository.open(
      store: await PageBlockStore.open(_Store()),
    );
    addTearDown(repo.close);
    final media = MediaService(repo);
    addTearDown(media.dispose);
    final note = Notebook(id: 'n', title: 'not matching', pages: [_page()]);
    await repo.saveNotebook(note);
    final engine = _Ocr();
    final index = NoteOcrIndex(
      repo,
      media,
      system: engine,
      rasterize: (_, _) async => Uint8List(1),
    );
    Future<List<NoteSearchHit>> find() async => [
      for (final update in await NoteSearch(
        repo,
        media,
        ocr: index,
      ).library('needle', shouldContinue: () => true).toList())
        ...update.hits,
    ];
    expect(await find(), hasLength(2));
    expect(await find(), hasLength(2));
    expect(engine.calls, 1);
    final gate = Completer<Uint8List>(), started = Completer<void>();
    var active = true;
    final held = NoteOcrIndex(
      repo,
      media,
      system: _Ocr(),
      rasterize: (_, _) {
        started.complete();
        return gate.future;
      },
    );
    final fresh = note.copyWith(
      pages: [_page().copyWith(label: 'new revision')],
    );
    await repo.saveNotebook(fresh);
    final pending = NoteSearch(
      repo,
      media,
      ocr: held,
    ).library('needle', shouldContinue: () => active).toList();
    await started.future;
    active = false;
    gate.complete(Uint8List(1));
    expect((await pending).expand((u) => u.hits), isEmpty);
  });
  test(
    'UTF16 positions, repeated words and line breaks map to paper pixels',
    () async {
      final result = (await _Ocr().recognize(Uint8List(1)))!;
      final indexed = NoteOcrText.fromResult(result, const Size(400, 800));
      expect(indexed.text, 'needle 😀 needle');
      expect(indexed.characterBounds.length, indexed.text.length);
      expect(indexed.characterBounds[7], indexed.characterBounds[8]);
      expect(
        (indexed.characterBounds[7].center - const Offset(200, 100)).distance,
        lessThan(.001),
      );
      expect(
        (indexed.characterBounds[10].center - const Offset(300, 100)).distance,
        lessThan(.001),
      );
      final decoded = NoteOcrText.fromJson(indexed.toJson());
      expect(decoded.characterBounds, indexed.characterBounds);
      expect(() => NoteOcrText('a', []), throwsFormatException);
    },
  );
  test(
    'only ink and image pixels are rendered within the system budget',
    () async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      addTearDown(repo.close);
      final media = MediaService(repo);
      addTearDown(media.dispose);
      final page = _page();
      final original = page.toJson();
      var renders = 0;
      final service = NoteOcrIndex(
        repo,
        media,
        system: _Ocr(),
        rasterize: (raster, scale) async {
          renders++;
          expect(raster.objects.map((o) => o.id), ['ink']);
          expect(raster.background.kind, BackgroundKind.blank);
          expect(scale, 1.25);
          return Uint8List.fromList([1]);
        },
      );
      final text = await service.read(
        page,
        hasPdfText: false,
        shouldContinue: () => true,
      );
      expect(text!.text, contains('needle'));
      expect(page.toJson(), original);
      await service.read(page, hasPdfText: false, shouldContinue: () => true);
      expect(
        renders,
        1,
        reason: 'the same immutable page reuses a bounded memo',
      );
    },
  );
  test(
    'unavailable system and ordinary editable text require no raster',
    () async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      addTearDown(repo.close);
      final media = MediaService(repo);
      addTearDown(media.dispose);
      final engine = _Ocr()..enabled = false;
      final service = NoteOcrIndex(
        repo,
        media,
        system: engine,
        rasterize: (_, _) async => throw StateError('must not render'),
      );
      expect(
        await service.read(
          _page(),
          hasPdfText: false,
          shouldContinue: () => true,
        ),
        isNull,
      );
      engine.enabled = true;
      expect(
        await service.read(
          NotePage(
            id: 'plain',
            objects: [NoteObject(id: 't', type: ObjectType.text)],
          ),
          hasPdfText: false,
          shouldContinue: () => true,
        ),
        isNull,
      );
      expect(engine.calls, 0);
    },
  );
  test('a PDF text layer skips background OCR but keeps handwriting', () async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    addTearDown(repo.close);
    final media = MediaService(repo);
    addTearDown(media.dispose);
    final service = NoteOcrIndex(
      repo,
      media,
      system: _Ocr(),
      rasterize: (page, _) async {
        expect(page.background.kind, BackgroundKind.blank);
        expect(page.objects.single.type, ObjectType.ink);
        return Uint8List(1);
      },
    );
    await service.read(
      _page(
        background: const PageBackground(
          kind: BackgroundKind.pdf,
          assetId: 'pdf',
        ),
      ),
      hasPdfText: true,
      shouldContinue: () => true,
    );
  });
  test(
    'cancellation after raster avoids recognition and cache admission',
    () async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      addTearDown(repo.close);
      final media = MediaService(repo);
      addTearDown(media.dispose);
      final gate = Completer<Uint8List>(), started = Completer<void>();
      var active = true;
      final engine = _Ocr();
      final service = NoteOcrIndex(
        repo,
        media,
        system: engine,
        rasterize: (_, _) {
          started.complete();
          return gate.future;
        },
      );
      final pending = service.read(
        _page(),
        hasPdfText: false,
        shouldContinue: () => active,
      );
      await started.future;
      active = false;
      gate.complete(Uint8List(1));
      expect(await pending, isNull);
      expect(engine.calls, 0);
    },
  );
  test('committed cache is reusable, corrupt entries rebuild and revisions invalidate', () async {
    final backing = _Store();
    final repo = await LibraryRepository.open(
      store: await PageBlockStore.open(backing),
    );
    addTearDown(repo.close);
    final media = MediaService(repo);
    addTearDown(media.dispose);
    final engine = _Ocr();
    final service = NoteOcrIndex(
      repo,
      media,
      system: engine,
      rasterize: (_, _) async => Uint8List(1),
    );
    Future<void> read(String version) async {
      await service.read(
        _page(),
        hasPdfText: false,
        shouldContinue: () => true,
        committedKey: 'page/n/p',
        committedVersion: version,
      );
    }

    await read('root-1');
    await read('root-1');
    expect(engine.calls, 1);
    final row = backing.derivedCache.rows['ocr/page/n/p']!;
    backing.derivedCache.rows['ocr/page/n/p'] = (
      row.$1,
      Uint8List.fromList([0xff]),
    );
    await read('root-1');
    expect(engine.calls, 2);
    await read('root-2');
    expect(engine.calls, 3);
  });
  test(
    'warm OCR validates assets before loading or rendering a committed page',
    () async {
      final backing = _Store();
      final repo = await LibraryRepository.open(
        store: await PageBlockStore.open(backing),
      );
      addTearDown(repo.close);
      final media = MediaService(repo);
      addTearDown(media.dispose);
      final engine = _Ocr();
      final service = NoteOcrIndex(
        repo,
        media,
        system: engine,
        rasterize: (_, _) async => Uint8List(1),
      );
      var loads = 0;
      Future<NoteOcrText?> find() => service.readPage(
        () async {
          loads++;
          return _page(
            background: const PageBackground(
              kind: BackgroundKind.image,
              assetId: 'photo',
            ),
          );
        },
        hasPdfText: false,
        shouldContinue: () => true,
        committedKey: 'page/n/p',
        committedVersion: 'root',
      );
      final first = await find();
      expect(first!.text, contains('needle'));
      expect((await find())!.text, first.text);
      expect(loads, 1);
      const key = 'ocr/page/n/p';
      final (version, data) = backing.derivedCache.rows[key]!;
      final row = decodeJsonMap(data);
      row['assets'] = {'photo': 'different'};
      backing.derivedCache.rows[key] = (version, encodeJson(row));
      expect((await find())!.text, first.text);
      expect(loads, 2);
      expect(engine.calls, 2);
    },
  );

  test('system failures remain errors and can be retried', () async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    addTearDown(repo.close);
    final media = MediaService(repo);
    addTearDown(media.dispose);
    final engine = _Ocr()..fail = true;
    final service = NoteOcrIndex(
      repo,
      media,
      system: engine,
      rasterize: (_, _) async => Uint8List(1),
    );
    final page = _page();
    await expectLater(
      service.read(page, hasPdfText: false, shouldContinue: () => true),
      throwsStateError,
    );
    engine.fail = false;
    expect(
      (await service.read(
        page,
        hasPdfText: false,
        shouldContinue: () => true,
      ))!.text,
      contains('needle'),
    );
  });
}
