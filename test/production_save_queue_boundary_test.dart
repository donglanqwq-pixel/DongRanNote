import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/platform/storage_io.dart';

/// Delays one real publication, not object encoding or the repository queue.
class _DelayedPublication implements KeyValueStore {
  _DelayedPublication(this.inner);
  final KeyValueStore inner;
  Completer<void>? release;
  final entered = Completer<void>();
  @override
  Future<Uint8List?> read(String key) => inner.read(key);
  @override
  Future<List<String>> keys() => inner.keys();
  @override
  Future<void> commit(
    Map<String, Uint8List> writes, {
    Set<String> deletes = const {},
  }) async {
    final gate = release;
    if (gate != null) {
      release = null;
      entered.complete();
      await gate.future;
    }
    await inner.commit(writes, deletes: deletes);
  }

  @override
  Future<void> close() => inner.close();
}

void main() {
  test('production queue accepts over twenty snapshots while publication stalls', () async {
    await Directory('build').create(recursive: true);
    final dir = await Directory('build').createTemp('save-budget-baseline-');
    addTearDown(() => dir.delete(recursive: true));
    final store = _DelayedPublication(await FileKeyValueStore.open(dir));
    final repo = await LibraryRepository.open(store: store);
    var note = await repo.createNotebook('synthetic queue boundary');
    final gate = Completer<void>();
    store.release = gate;
    final saves = <Future<void>>[];
    var acknowledged = 0;
    for (var i = 0; i < 25; i++) {
      note = note.copyWith(
        pages: [
          note.pages.first.copyWith(
            objects: [
              ...note.pages.first.objects,
              NoteObject(
                id: 'stroke-$i',
                type: ObjectType.ink,
                points: [InkPoint(i.toDouble(), 2)],
              ),
            ],
          ),
        ],
      );
      saves.add(
        repo.saveNotebook(note).then((_) {
          acknowledged++;
        }),
      );
    }
    await store.entered.future;
    // The event loop remains responsive, but accepting these snapshots provides
    // no twenty-stroke durability bound. A process loss here loses all 25.
    var timerRan = false;
    await Future<void>.delayed(const Duration(milliseconds: 5), () {
      timerRan = true;
    });
    expect(timerRan, isTrue);
    expect(saves.length, 25);
    expect(acknowledged, 0);
    final durable = await LibraryRepository.open(
      store: await FileKeyValueStore.open(dir),
    );
    expect(durable.notebook(note.id)!.pages.first.objects, isEmpty);
    await durable.close();
    var flushed = false;
    final flush = repo.flushOrThrow().then((_) {
      flushed = true;
    });
    await Future<void>.delayed(Duration.zero);
    expect(flushed, isFalse);
    gate.complete();
    await Future.wait(saves);
    await flush;
    expect(acknowledged, 25);
    expect(repo.notebook(note.id)!.pages.first.objects.length, 25);
    await repo.close();
    final reopened = await LibraryRepository.open(
      store: await FileKeyValueStore.open(dir),
    );
    expect(reopened.notebook(note.id)!.pages.first.objects.length, 25);
    await reopened.close();
  });
}
