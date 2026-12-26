import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/notebook_autosave.dart';
import 'package:lightweight_notes/data/page_block_store.dart';
import 'package:lightweight_notes/platform/storage_io.dart';

void main() {
  test(
    'the latest distinct edit survives file-store close and reopen',
    () async {
      final parent = await Directory('build/tool-temp/cleanup-save-pipeline')
          .create(recursive: true);
      final directory = await parent.createTemp('case-');
      addTearDown(() => directory.delete(recursive: true));
      final repo = await LibraryRepository.open(
        store: await PageBlockStore.open(
          await FileKeyValueStore.open(directory),
        ),
      );
      final original = Notebook(
        id: 'disk-note',
        title: 'original',
        pages: [NotePage(id: 'disk-page')],
      );
      final latest = original.copyWith(
        title: 'latest',
        pages: [
          original.pages.single.copyWith(
            objects: [
              NoteObject(
                id: 'latest-ink',
                type: ObjectType.ink,
                inkCompacted: true,
                points: List.generate(1600, (i) => InkPoint(i * .2, i * .1)),
              ),
            ],
          ),
        ],
      );
      final gate = Completer<void>();
      final writes = <Notebook>[];
      final queue = NotebookAutosave(
        save: (note) async {
          writes.add(note);
          if (writes.length == 1) await gate.future;
          await repo.saveNotebook(note);
        },
        onErrorChanged: (_) {},
      );
      queue.schedule(original);
      final first = queue.flush();
      queue.schedule(original);
      queue.schedule(latest);
      gate.complete();
      await first;
      await repo.close();
      final reopened = await LibraryRepository.open(
        store: await PageBlockStore.open(
          await FileKeyValueStore.open(directory),
        ),
      );
      expect(writes, [original, latest]);
      expect(reopened.notebook('disk-note')!.toJson(), latest.toJson());
      expect((await reopened.checkIntegrity()).isValid, isTrue);
      await reopened.close();
    },
  );

  test(
    'an identical pending snapshot shares the successful in-flight save',
    () async {
      final raw = MemoryKeyValueStore();
      final repo = await LibraryRepository.open(
        store: await PageBlockStore.open(raw),
      );
      final original = Notebook(
        id: 'n',
        title: '保存对照',
        pages: [NotePage(id: 'p')],
      );
      await repo.saveNotebook(original);
      final changed = original.copyWith(
        pages: [
          original.pages.single.copyWith(
            objects: [
              NoteObject(
                id: 'ink',
                type: ObjectType.ink,
                points: List.generate(1600, (i) => InkPoint(i * .1, i * .2)),
              ),
            ],
          ),
        ],
      );
      final gate = Completer<void>();
      var saves = 0;
      final queue = NotebookAutosave(
        save: (note) async {
          saves++;
          await gate.future;
          await repo.saveNotebook(note);
        },
        onErrorChanged: (_) {},
      );
      final before = raw.commitCount;
      queue.schedule(changed);
      final first = queue.flush();
      for (var i = 0; i < 100; i++) {
        queue.schedule(changed, syncing: true);
      }
      final second = queue.flush();
      gate.complete();
      await Future.wait([first, second]);
      final commits = raw.commitCount - before;
      await repo.close();
      final reopened = await LibraryRepository.open(
        store: await PageBlockStore.open(raw),
      );
      expect(reopened.notebook('n')!.toJson(), changed.toJson());
      await reopened.close();
      // The count is the same-input comparison, not an inferred timing gain.
      print(
        'identical in-flight: saves=$saves commits=$commits reopened=equal',
      );
      expect(saves, 1);
      expect(commits, 1);
      expect(queue.hasPendingChanges, isFalse);
    },
  );

  test(
    'an identical pending snapshot still retries a failed in-flight save',
    () async {
      final gate = Completer<void>();
      final note = Notebook.blank(title: 'retry');
      var saves = 0;
      final queue = NotebookAutosave(
        save: (_) async {
          saves++;
          if (saves == 1) await gate.future;
        },
        onErrorChanged: (_) {},
      );
      queue.schedule(note);
      final first = queue.flush();
      queue.schedule(note);
      final second = queue.flush();
      gate.completeError(StateError('write failed'));
      await Future.wait([first, second]);
      expect(saves, 2);
      expect(queue.hasPendingChanges, isFalse);
    },
  );

  test('a distinct equal snapshot retains its explicit save attempt', () async {
    final gate = Completer<void>();
    final note = Notebook.blank(title: 'original');
    final writes = <Notebook>[];
    final queue = NotebookAutosave(
      save: (value) async {
        writes.add(value);
        if (writes.length == 1) await gate.future;
      },
      onErrorChanged: (_) {},
    );
    queue.schedule(note);
    final first = queue.flush();
    final distinct = note.copyWith();
    queue.schedule(distinct);
    gate.complete();
    await first;
    expect(writes, [note, distinct]);
  });

  testWidgets('a shared successful save cancels stale sync and dirty timers', (
    tester,
  ) async {
    final gate = Completer<void>();
    final note = Notebook.blank(title: 'timers');
    var saves = 0;
    final queue = NotebookAutosave(
      save: (_) async {
        saves++;
        if (saves == 1) await gate.future;
      },
      onErrorChanged: (_) {},
    );
    queue.schedule(note);
    final first = queue.flush();
    queue.schedule(note, syncing: true);
    gate.complete();
    await first;
    await tester.pump(const Duration(minutes: 3));
    expect(saves, 1);
    queue.schedule(note.copyWith(title: 'new'), syncing: true);
    await tester.pump(const Duration(milliseconds: 801));
    expect(saves, 2);
    expect(queue.hasPendingChanges, isFalse);
  });
}
