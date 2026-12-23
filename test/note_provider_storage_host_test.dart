import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/note_provider_storage_host.dart';
import 'package:lightweight_notes/data/page_block_store.dart';
import 'package:lightweight_notes/platform/storage_io.dart';

class _ClosingStore extends MemoryKeyValueStore {
  bool closed = false;
  bool failClose = false;

  @override
  Future<void> close() async {
    if (failClose) throw StateError('could not release storage');
    closed = true;
  }
}

void main() {
  test('dormant host does not initialize storage, even when closed', () async {
    var opens = 0;
    final host = NoteProviderStorageHost(
      openRepository: () async {
        opens++;
        return LibraryRepository.openCatalog(store: MemoryKeyValueStore());
      },
    );
    expect(host.state, NoteProviderStorageState.dormant);
    await host.close();
    expect(opens, 0);
    expect(host.state, NoteProviderStorageState.closed);
  });

  test(
    'concurrent admissions share a single catalog-only repository',
    () async {
      final store = _ClosingStore();
      final seed = await LibraryRepository.open(store: store);
      await seed.createNotebook('提供者验收');
      await seed.close();
      store.closed = false;
      var opens = 0;
      final gate = Completer<LibraryRepository>();
      final host = NoteProviderStorageHost(
        openRepository: () {
          opens++;
          return gate.future;
        },
      );
      final first = host.withRepository((repo) async => repo);
      final second = host.withRepository((repo) async => repo);
      expect(host.state, NoteProviderStorageState.opening);
      expect(opens, 1);
      gate.complete(await LibraryRepository.openCatalog(store: store));
      final repository = await first;
      expect(await second, same(repository));
      expect(repository.catalogEntries, hasLength(1));
      expect(repository.notebooks, isEmpty);
      expect(host.activeOperations, 0);
      await host.close();
      expect(store.closed, isTrue);
      expect(host.state, NoteProviderStorageState.closed);
    },
  );

  test('shutdown waits for admitted work and refuses new admissions', () async {
    final store = _ClosingStore();
    final entered = Completer<void>(), release = Completer<void>();
    final host = NoteProviderStorageHost(
      openRepository: () => LibraryRepository.openCatalog(store: store),
    );
    final work = host.withRepository((repo) async {
      entered.complete();
      await release.future;
      return repo.createNotebook('提供者验收');
    });
    await entered.future;
    final closing = host.close();
    expect(host.state, NoteProviderStorageState.stopping);
    expect(store.closed, isFalse);
    expect(host.close(), same(closing));
    await expectLater(
      host.withRepository((repo) async => repo.catalogEntries),
      throwsStateError,
    );
    release.complete();
    await work;
    await closing;
    expect(store.closed, isTrue);
    expect(host.activeOperations, 0);
    expect(store.records.containsKey('catalog'), isTrue);
  });

  test('shutdown during opening drains the original request', () async {
    final store = _ClosingStore();
    final gate = Completer<LibraryRepository>();
    final host = NoteProviderStorageHost(openRepository: () => gate.future);
    final work = host.withRepository(
      (repo) async => repo.createNotebook('提供者验收'),
    );
    final closing = host.close();
    expect(host.state, NoteProviderStorageState.stopping);
    gate.complete(await LibraryRepository.openCatalog(store: store));
    await work;
    await closing;
    expect(store.closed, isTrue);
    expect(host.state, NoteProviderStorageState.closed);
  });

  test(
    'opening failure remains explicit and a later request can retry',
    () async {
      var opens = 0;
      final host = NoteProviderStorageHost(
        openRepository: () async {
          if (++opens == 1) throw StateError('storage unavailable');
          return LibraryRepository.openCatalog(store: MemoryKeyValueStore());
        },
      );
      await expectLater(
        host.withRepository((repo) async => repo),
        throwsStateError,
      );
      expect(host.state, NoteProviderStorageState.dormant);
      await host.withRepository((repo) async => repo.createNotebook('提供者验收'));
      expect(host.state, NoteProviderStorageState.ready);
      expect(opens, 2);
      await host.close();
    },
  );

  test(
    'borrowed foreground repository is never disposed by the host',
    () async {
      final store = _ClosingStore();
      final repository = await LibraryRepository.openCatalog(store: store);
      final host = NoteProviderStorageHost.borrowed(repository);
      expect(await host.withRepository((repo) async => repo), same(repository));
      await host.close();
      expect(store.closed, isFalse);
      await repository.createNotebook('提供者验收');
      expect(repository.catalogEntries, hasLength(1));
      await repository.close();
    },
  );

  test('failed save blocks owned shutdown until recovery succeeds', () async {
    final store = _ClosingStore();
    final host = NoteProviderStorageHost(
      openRepository: () => LibraryRepository.openCatalog(store: store),
    );
    final note = await host.withRepository(
      (repo) => repo.createNotebook('提供者验收'),
    );
    store.failNextCommit = true;
    await expectLater(
      host.withRepository(
        (repo) => repo.saveNotebook(note.copyWith(title: '修改')),
      ),
      throwsStateError,
    );
    await expectLater(host.close(), throwsStateError);
    expect(store.closed, isFalse);
    expect(host.state, NoteProviderStorageState.ready);
    await host.withRepository(
      (repo) => repo.saveNotebook(note.copyWith(title: '重试')),
    );
    await host.close();
    expect(store.closed, isTrue);
  });

  test(
    'failed disposal cannot report readiness or successful release',
    () async {
      final store = _ClosingStore()..failClose = true;
      final host = NoteProviderStorageHost(
        openRepository: () => LibraryRepository.openCatalog(store: store),
      );
      await host.withRepository((repo) => repo.createNotebook('提供者验收'));
      final closing = host.close();
      await expectLater(closing, throwsStateError);
      expect(host.state, NoteProviderStorageState.failed);
      expect(host.close(), same(closing));
      await expectLater(host.close(), throwsStateError);
      await expectLater(
        host.withRepository((repo) async => repo.catalogEntries),
        throwsStateError,
      );
    },
  );

  test(
    'native block storage can close and reopen without a UI owner',
    () async {
      final parent = Directory('build/tool-temp');
      await parent.create(recursive: true);
      final directory = await parent.createTemp('provider-storage-');
      addTearDown(() => directory.delete(recursive: true));
      Future<LibraryRepository> open() async => LibraryRepository.openCatalog(
        store: await PageBlockStore.open(
          await FileKeyValueStore.open(directory),
        ),
      );
      final first = NoteProviderStorageHost(openRepository: open);
      final note = await first.withRepository(
        (repo) => repo.createNotebook('原生提供者验收'),
      );
      await first.close();

      final second = NoteProviderStorageHost(openRepository: open);
      try {
        final read = await second.withRepository((repo) {
          expect(repo.notebooks, isEmpty);
          return repo.readCommittedSyncNote(
            note.id,
            shouldContinue: () => true,
          );
        });
        expect(read!.notebook.toJson(), note.toJson());
      } finally {
        await second.close();
      }
    },
  );
}
