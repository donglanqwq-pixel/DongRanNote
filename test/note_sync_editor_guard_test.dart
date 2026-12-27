import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/note_sync_commit.dart';
import 'package:lightweight_notes/data/note_sync_editor_guard.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'opening another note skips admitted unrelated and queued work',
    () async {
      final guard = NoteSyncEditorGuard.forRepository(Object());
      final entered = Completer<void>(), release = Completer<void>();
      final active = guard.withSavedEditor('a', () async {
        entered.complete();
        await release.future;
      });
      await entered.future;
      var queuedApplied = false;
      final queued = expectLater(
        guard.withUnopenedNote('b', () async => queuedApplied = true),
        throwsA(isA<NoteSyncEditorBusyException>()),
      );
      final opening = guard.beginOpening('b');
      var ready = false;
      final waiting = opening.ready.then((_) => ready = true);
      try {
        await Future<void>.delayed(Duration.zero);
        expect(
          ready,
          isTrue,
          reason: 'Only an admitted writer for B can delay B',
        );
        expect(queuedApplied, isFalse);
      } finally {
        release.complete();
        await active;
        await queued;
        await waiting;
        opening.close();
      }
      await guard.withUnopenedNote('b', () async => queuedApplied = true);
      expect(queuedApplied, isTrue);
    },
  );

  test(
    'multi-note admission waits only for covered notes through reload',
    () async {
      final guard = NoteSyncEditorGuard.forRepository(Object());
      final entered = Completer<void>(), release = Completer<void>();
      final remove = guard.register('a', (apply) async {
        await apply();
        entered.complete();
        await release.future;
      });
      final active = guard.withSavedEditors(['a', 'b'], () async {});
      await entered.future;
      final a = guard.beginOpening('a');
      final b = guard.beginOpening('b');
      final c = guard.beginOpening('c');
      var aReady = false, bReady = false, cReady = false;
      final waits = [
        a.ready.then((_) => aReady = true),
        b.ready.then((_) => bReady = true),
        c.ready.then((_) => cReady = true),
      ];
      try {
        await Future<void>.delayed(Duration.zero);
        expect(aReady, isFalse);
        expect(bReady, isFalse);
        expect(cReady, isTrue);
      } finally {
        release.complete();
        await active;
        await Future.wait(waits);
        a.close();
        b.close();
        c.close();
        remove();
      }
      expect(aReady, isTrue);
      expect(bReady, isTrue);
    },
  );

  test(
    'all-editor admission drains before opening even an unmounted note',
    () async {
      final guard = NoteSyncEditorGuard.forRepository(Object());
      final entered = Completer<void>(), release = Completer<void>();
      final active = guard.withAllSavedEditors(() async {
        entered.complete();
        await release.future;
      });
      await entered.future;
      final opening = guard.beginOpening('unmounted');
      var ready = false;
      final waiting = opening.ready.then((_) => ready = true);
      await Future<void>.delayed(Duration.zero);
      expect(ready, isFalse);
      release.complete();
      await active;
      await waiting;
      expect(ready, isTrue);
      opening.close();
    },
  );

  test(
    'failed admission releases its opening scope and the write queue',
    () async {
      final guard = NoteSyncEditorGuard.forRepository(Object());
      final entered = Completer<void>(), release = Completer<void>();
      final failure = expectLater(
        guard.withSavedEditor('a', () async {
          entered.complete();
          await release.future;
          throw StateError('write failed');
        }),
        throwsStateError,
      );
      await entered.future;
      final opening = guard.beginOpening('a');
      release.complete();
      await failure;
      await opening.ready;
      opening.close();
      final nextOpening = guard.beginOpening('b');
      await nextOpening.ready;
      nextOpening.close();
      expect(await guard.withSavedEditor('a', () async => 1), 1);
    },
  );

  test(
    'publication watches are scoped to one barrier on a mounted editor',
    () async {
      final guard = NoteSyncEditorGuard.forRepository(Object());
      final events = <String>[];
      final remove = guard.register('note', (apply) async {
        final unwatch = guard.watchPublication(
          'note',
          () => events.add('protect'),
        );
        try {
          await apply();
        } finally {
          unwatch();
          unwatch();
        }
      });
      for (var attempt = 0; attempt < 2; attempt++) {
        await guard.withSavedEditor('note', () async {
          expect(events.length, attempt);
          guard.beforePublish(['other']);
          expect(events.length, attempt);
          guard.beforePublish(['note', 'note']);
          expect(events.length, attempt + 1);
        });
        guard.beforePublish(['note']);
        expect(events.length, attempt + 1);
      }
      remove();
    },
  );

  test('batch publication rejection unwinds every admitted owner and permits retry', () async {
    final guard = NoteSyncEditorGuard.forRepository(Object());
    final protected = <String>{};
    final released = <String>[];
    var reject = true;
    void Function() register(String id) => guard.register(id, (apply) async {
      final unwatch = guard.watchPublication(id, () {
        if (id == 'b' && reject) throw const NoteSyncEditorBusyException();
        protected.add(id);
      });
      try {
        await apply();
      } finally {
        unwatch();
        protected.remove(id);
        released.add(id);
      }
    });
    final a = register('a'), b = register('b');
    Future<void> publish() => guard.withSavedEditors(['a', 'b'], () async {
      guard.beforePublish(['a', 'b']);
      expect(protected, {'a', 'b'});
    });
    await expectLater(publish(), throwsA(isA<NoteSyncEditorBusyException>()));
    expect(protected, isEmpty);
    expect(released, ['b', 'a']);
    guard.beforePublish(['a', 'b']);
    reject = false;
    await publish();
    expect(protected, isEmpty);
    expect(released, ['b', 'a', 'b', 'a']);
    a();
    b();
  });

  for (final delete in [false, true]) {
    test(
      'publication pause keeps content and receipt intact for ${delete ? 'delete' : 'snapshot'}',
      () async {
        final store = MemoryKeyValueStore();
        final repository = await LibraryRepository.open(store: store);
        addTearDown(repository.close);
        final note = Notebook(
          id: 'note',
          title: 'local',
          pages: [NotePage(id: 'page')],
        );
        await repository.saveNotebook(note);
        final epoch = await repository.syncBusinessEpoch();
        final read = await repository.readCommittedSyncNote(
          'note',
          shouldContinue: () => true,
        );
        final receipt = NoteSyncCommitReceipt(
          key: NoteSyncCommitKey(
            applicationId: 'app',
            spaceId: 'space',
            replicaId: 'local',
            businessEpoch: epoch,
            sourceReplicaId: 'remote',
            batchId: 'batch',
            contentDigest: Uint8List(32),
          ),
          receipt: Uint8List.fromList([1]),
        );
        final guard = NoteSyncEditorGuard.forRepository(repository);
        var publications = 0;
        final unwatch = guard.watchPublication('note', () {
          publications++;
          throw const NoteSyncEditorBusyException();
        });
        addTearDown(unwatch);
        Future<NoteSyncCommitReceipt> apply({required bool writeContent}) =>
            repository.commitSyncApplication(
              noteId: 'note',
              result: receipt,
              expectedRestoreEpoch: repository.restoreEpoch,
              localRead: read,
              syncRecords: const {},
              deleteNote: writeContent && delete,
              snapshot: writeContent && !delete
                  ? LibrarySnapshot(
                      notebooks: [note.copyWith(title: 'remote')],
                      folders: const [],
                      settings: const {},
                      assets: const {},
                      assetBytes: const {},
                    )
                  : null,
            );
        final commits = store.commitCount;
        await expectLater(
          apply(writeContent: true),
          throwsA(isA<NoteSyncEditorBusyException>()),
        );
        expect(publications, 1);
        expect(store.commitCount, commits);
        expect(repository.notebook('note')!.title, 'local');
        expect(await repository.lookupSyncApplication(receipt.key), isNull);
        expect(repository.lastError, isNull);
        await apply(writeContent: false);
        expect(
          publications,
          1,
          reason: 'Receipt-only retention does not protect the editor',
        );
        expect(await repository.lookupSyncApplication(receipt.key), isNotNull);
        expect(repository.notebook('note')!.title, 'local');
      },
    );
  }

  test(
    'multi-notebook transaction saves every owner and reloads after one apply',
    () async {
      final guard = NoteSyncEditorGuard.forRepository(Object());
      final events = <String>[];
      final a = guard.register('a', (apply) async {
        events.add('save-a');
        await apply();
        events.add('reload-a');
      });
      final b = guard.register('b', (apply) async {
        events.add('save-b');
        await apply();
        events.add('reload-b');
      });
      expect(
        await guard.withSavedEditors(['b', 'a', 'a'], () async {
          events.add('apply');
          return 7;
        }),
        7,
      );
      expect(events, ['save-a', 'save-b', 'apply', 'reload-b', 'reload-a']);
      a();
      b();
    },
  );
  test(
    'opening waits for admitted apply and defers later apply until mounted',
    () async {
      final guard = NoteSyncEditorGuard.forRepository(Object());
      final release = Completer<void>();
      final admitted = guard.withSavedEditor('note', () => release.future);
      await Future<void>.delayed(Duration.zero);
      final opening = guard.beginOpening('note');
      var ready = false;
      final readyFuture = opening.ready.then((_) => ready = true);
      final deferred = expectLater(
        guard.withSavedEditor(
          'note',
          () async => fail('opening must own the note'),
        ),
        throwsA(isA<NoteSyncEditorBusyException>()),
      );
      await Future<void>.delayed(Duration.zero);
      expect(ready, isFalse);
      release.complete();
      await admitted;
      await readyFuture;
      await deferred;
      var saved = false;
      final remove = guard.register('note', (apply) async {
        saved = true;
        await apply();
      });
      opening.close();
      opening.close();
      await guard.withSavedEditor('note', () async {});
      expect(saved, isTrue);
      remove();
    },
  );
  test(
    'editor save precedes apply and a failed operation releases the queue',
    () async {
      final guard = NoteSyncEditorGuard.forRepository(Object());
      final saved = Completer<void>();
      final events = <String>[];
      final remove = guard.register('note', (apply) async {
        await saved.future;
        events.add('saved');
        await apply();
        events.add('reloaded');
      });
      final first = guard.withSavedEditor('note', () async {
        events.add('apply');
        return 7;
      });
      await Future<void>.delayed(Duration.zero);
      expect(events, isEmpty);
      saved.complete();
      expect(await first, 7);
      expect(events, ['saved', 'apply', 'reloaded']);
      await expectLater(
        guard.withSavedEditor(
          'note',
          () async => throw StateError('disk full'),
        ),
        throwsStateError,
      );
      remove();
      expect(await guard.withSavedEditor('note', () async => 9), 9);
    },
  );

  test(
    'multiple editor owners defer without invoking business apply',
    () async {
      final guard = NoteSyncEditorGuard.forRepository(Object());
      final first = guard.register('note', (apply) => apply());
      final second = guard.register('note', (apply) => apply());
      var applied = false;
      await expectLater(
        guard.withSavedEditor('note', () async {
          applied = true;
        }),
        throwsA(isA<NoteSyncEditorBusyException>()),
      );
      expect(applied, isFalse);
      first();
      second();
      await guard.withSavedEditor('note', () async {
        applied = true;
      });
      expect(applied, isTrue);
    },
  );
}
