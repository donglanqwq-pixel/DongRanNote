import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';

class _NavigationStore extends MemoryKeyValueStore {
  Object? navigationFailure;
  int navigationReads = 0;

  @override
  Future<Uint8List?> read(String key) async {
    if (key.startsWith('navigation/last-page/')) {
      navigationReads++;
      if (navigationFailure case final error?) throw error;
    }
    return super.read(key);
  }
}

MemoryKeyValueStore _seed(Object? recent, {MemoryKeyValueStore? target}) {
  final store = target ?? MemoryKeyValueStore();
  store.records['catalog'] = encodeJson({
    'version': 1,
    'folders': [],
    'notebooks': ['first', 'second'],
    'assets': [],
    'settings': {},
    'recent': recent,
  });
  for (final id in ['first', 'second']) {
    final page = NotePage(id: '$id-page');
    final note = Notebook(id: id, title: id, pages: [page]);
    store.records['notebook/$id'] = encodeJson({
      ...note.toJson()..remove('pages'),
      'pageIds': [page.id],
      'visiblePageCount': 1,
    });
    store.records['page/$id/${page.id}'] = encodeJson(page.toJson());
  }
  return store;
}

void _addNextPage(MemoryKeyValueStore store) {
  final metadata = decodeJsonMap(store.records['notebook/first']!);
  metadata['pageIds'] = ['first-page', 'first-next'];
  metadata['visiblePageCount'] = 2;
  store.records['notebook/first'] = encodeJson(metadata);
  store.records['page/first/first-next'] = encodeJson(
    NotePage(id: 'first-next').toJson(),
  );
}

void main() {
  test('a single page needs no navigation lookup', () async {
    final store = _NavigationStore();
    _seed({}, target: store);
    final repo = await LibraryRepository.openCatalog(store: store);
    addTearDown(repo.close);
    store.navigationFailure = StateError('navigation unavailable');
    final opening = await repo.openNotebookPage('first');
    expect(opening.notebook.pages.single.id, 'first-page');
    expect(store.navigationReads, 0);
    await expectLater(
      repo.openNotebookPage('first', initialPageId: 'missing'),
      throwsArgumentError,
    );
  });

  for (final navigation in <Object?>[
    null,
    [],
    'broken',
    {},
    {'pageId': 1},
    {'pageId': 'removed-page'},
  ]) {
    test('invalid navigation $navigation can be opened and replaced', () async {
      final store = _seed({});
      _addNextPage(store);
      store.records['navigation/last-page/first'] = Uint8List.fromList(
        utf8.encode(jsonEncode(navigation)),
      );
      final repo = await LibraryRepository.openCatalog(store: store);
      expect(
        (await repo.openNotebookPage('first')).initialPageId,
        'first-page',
      );
      await repo.rememberNotebookPage('first', 'first-next');
      final commits = store.commitCount;
      await repo.rememberNotebookPage('first', 'first-next');
      expect(
        store.commitCount,
        commits,
        reason: 'unchanged navigation does not write',
      );
      await repo.close();
      final reopened = await LibraryRepository.openCatalog(store: store);
      expect(
        (await reopened.openNotebookPage('first')).initialPageId,
        'first-next',
      );
      await reopened.close();
    });
  }

  test(
    'invalid navigation encoding is disposable, not the requested page',
    () async {
      final store = _seed({});
      _addNextPage(store);
      store.records['navigation/last-page/first'] = Uint8List.fromList([255]);
      final repo = await LibraryRepository.openCatalog(store: store);
      expect(
        (await repo.openNotebookPage('first')).initialPageId,
        'first-page',
      );
      await repo.rememberNotebookPage('first', 'first-page');
      expect(
        decodeJsonMap(store.records['navigation/last-page/first']!)['pageId'],
        'first-page',
      );
      store.records.remove('page/first/first-page');
      await expectLater(repo.openNotebookPage('first'), throwsFormatException);
      await repo.close();
    },
  );

  test(
    'explicit target bypasses navigation and unexpected read errors propagate',
    () async {
      final store = _NavigationStore();
      _seed({}, target: store);
      _addNextPage(store);
      final repo = await LibraryRepository.openCatalog(store: store);
      store.navigationFailure = StateError('injected read failure');
      expect(
        (await repo.openNotebookPage(
          'first',
          initialPageId: 'first-next',
        )).initialPageId,
        'first-next',
      );
      expect(store.navigationReads, 0);
      await expectLater(repo.openNotebookPage('first'), throwsStateError);
      await expectLater(
        repo.rememberNotebookPage('first', 'first-next'),
        throwsStateError,
      );
      await expectLater(
        repo.openNotebookPage('first', initialPageId: 'missing'),
        throwsArgumentError,
      );
      await repo.close();
    },
  );

  test(
    'history and navigation failures preserve last committed values',
    () async {
      final store = _seed({'first': '2026-12-20T12:00:00.000Z'});
      _addNextPage(store);
      final repo = await LibraryRepository.openCatalog(store: store);
      store.failNextCommit = true;
      await expectLater(repo.markOpened('first'), throwsStateError);
      expect(repo.recent['first'], '2026-12-20T12:00:00.000Z');
      await repo.markOpened('first');
      await repo.rememberNotebookPage('first', 'first-page');
      store.failNextCommit = true;
      await expectLater(
        repo.rememberNotebookPage('first', 'first-next'),
        throwsStateError,
      );
      expect(
        (await repo.openNotebookPage('first')).initialPageId,
        'first-page',
      );
      await repo.rememberNotebookPage('first', 'first-next');
      final history = repo.recent;
      await repo.close();
      final reopened = await LibraryRepository.openCatalog(store: store);
      expect(reopened.recent, history);
      expect(
        (await reopened.openNotebookPage('first')).initialPageId,
        'first-next',
      );
      await reopened.close();
    },
  );

  test(
    'local history keeps only existing notes with valid UTC times',
    () async {
      final store = _seed({
        'first': '2026-12-20T12:00:00+08:00',
        'second': '2026-12-20T05:00:00.000Z',
        'deleted-note': '2026-12-20T06:00:00.000Z',
      });
      _addNextPage(store);
      final repo = await LibraryRepository.openCatalog(store: store);
      expect(repo.recent, {
        'first': '2026-12-20T04:00:00.000Z',
        'second': '2026-12-20T05:00:00.000Z',
      });
      expect(
        repo.queryCatalog(sort: LibrarySort.recent).map((entry) => entry.id),
        ['second', 'first'],
      );
      await repo.rememberNotebookPage('first', 'first-next');
      final bytes = await repo.exportBackup();
      final restoredStore = MemoryKeyValueStore();
      final restored = await LibraryRepository.open(store: restoredStore);
      await restored.restoreBackup(bytes, replace: true);
      expect(restored.recent, repo.recent);
      await restored.close();
      final reopened = await LibraryRepository.open(store: restoredStore);
      expect(reopened.recent, repo.recent);
      expect(reopened.notebooks, hasLength(2));
      expect(
        (await reopened.openNotebookPage('first')).initialPageId,
        'first-page',
      );
      await reopened.markOpened('first');
      expect(
        reopened
            .queryCatalog(sort: LibrarySort.recent)
            .map((entry) => entry.id),
        ['first', 'second'],
      );
      final commits = restoredStore.commitCount;
      await reopened.markOpened('deleted-note');
      expect(restoredStore.commitCount, commits);
      await reopened.close();
      await repo.close();
    },
  );

  for (final invalidTime in ['', 'yesterday', 'not-a-date']) {
    test('invalid recent time "$invalidTime" is isolated', () async {
      final store = _seed({
        'first': invalidTime,
        'second': '2026-12-20T05:00:00Z',
      });
      final repo = await LibraryRepository.openCatalog(store: store);
      expect(repo.recent, {'second': '2026-12-20T05:00:00.000Z'});
      await repo.markOpened('first');
      expect(DateTime.tryParse(repo.recent['first']!), isNotNull);
      expect(repo.recent['second'], '2026-12-20T05:00:00.000Z');
      await repo.close();
      final reopened = await LibraryRepository.openCatalog(store: store);
      expect(
        (await reopened.openNotebookPage('first')).initialPageId,
        'first-page',
      );
      expect(reopened.recent, contains('first'));
      await reopened.close();
    });
  }

  for (final recent in <Object?>[null, [], 'broken', 12, true]) {
    test('invalid local recent root $recent leaves notebooks usable', () async {
      final store = _seed(recent);
      final repo = await LibraryRepository.openCatalog(store: store);
      expect(repo.catalogEntries, hasLength(2));
      expect(repo.recent, isEmpty);
      final opening = await repo.openNotebookPage('first');
      expect(opening.notebook.pages.single.id, 'first-page');
      final backup = repo.archiveCodec.decode(await repo.exportBackup());
      expect(backup.snapshot.notebooks, hasLength(2));
      expect(backup.snapshot.recent, isEmpty);
      await repo.markOpened('first');
      final saved = repo.recent['first'];
      expect(DateTime.tryParse(saved!), isNotNull);
      await repo.close();

      final reopened = await LibraryRepository.open(store: store);
      expect(reopened.notebook('first')!.pages.single.id, 'first-page');
      expect(reopened.recent, {'first': saved});
      await reopened.close();
    });
  }

  test(
    'damaged local history entries preserve valid history across saves',
    () async {
      final store = _seed({
        'first': '2026-12-20T12:00:00.000Z',
        'second': 42,
        'missing-value': null,
        'list-value': [],
        'map-value': {},
      });
      final repo = await LibraryRepository.openCatalog(store: store);
      expect(repo.recent, {'first': '2026-12-20T12:00:00.000Z'});
      expect(
        (await repo.openNotebookPage('second')).initialPageId,
        'second-page',
      );
      final backup = repo.archiveCodec.decode(await repo.exportBackup());
      expect(backup.snapshot.notebooks, hasLength(2));
      expect(backup.snapshot.recent, repo.recent);
      await repo.markOpened('second');
      final expected = repo.recent;
      expect(expected['first'], '2026-12-20T12:00:00.000Z');
      expect(DateTime.tryParse(expected['second']!), isNotNull);
      await repo.close();

      final reopened = await LibraryRepository.open(store: store);
      expect(reopened.notebooks, hasLength(2));
      expect(reopened.recent, expected);
      expect(reopened.notebook('second')!.pages.single.id, 'second-page');
      await reopened.close();
    },
  );

  test(
    'optional history recovery still rejects missing notebook metadata',
    () async {
      final store = _seed({'first': 42});
      store.records.remove('notebook/second');
      await expectLater(
        LibraryRepository.openCatalog(store: store),
        throwsFormatException,
      );
    },
  );
}
