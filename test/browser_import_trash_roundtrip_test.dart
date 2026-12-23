@TestOn('browser')
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:idb_shim/idb_browser.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/indexed_db_key_value_store.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/page_block_store.dart';

Future<void> exercise(KeyValueStore raw) async {
  final store = await PageBlockStore.open(
    raw,
    snapshots: AutomaticSnapshotPolicy.standard,
  );
  final repo = await LibraryRepository.open(store: store);
  Future<T> timed<T>(String name, Future<T> Function() f) async {
    final w = Stopwatch()..start();
    var last = 0, peak = 0;
    void tick() {
      final n = w.elapsedMicroseconds;
      final gap = n - last;
      if (gap > peak) peak = gap;
      last = n;
    }

    final t = Timer.periodic(const Duration(milliseconds: 4), (_) => tick());
    try {
      final result = await f();
      tick();
      print('$name elapsedMs=${w.elapsedMilliseconds} peakMs=${peak / 1000}');
      return result;
    } finally {
      t.cancel();
    }
  }

  try {
    final n = Notebook(
      id: 'original',
      title: 'synthetic',
      pages: [
        for (var p = 0; p < 4; p++)
          NotePage(
            id: 'p$p',
            objects: [
              for (var j = 0; j < 50; j++)
                NoteObject(
                  id: 'o$p-$j',
                  type: ObjectType.ink,
                  points: [
                    for (var i = 0; i < 200; i++)
                      InkPoint(i * .5, j * 2 + i * .2 + p, time: i * 2.0),
                  ],
                ),
            ],
          ),
      ],
    );
    await repo.saveNotebook(n);
    final bytes = await repo.exportNotebookSnapshot(n);
    final imported = await timed(
      'archive import (40000 points)',
      () => repo.importNative(bytes),
    );
    expect(imported.pages, hasLength(n.pages.length));
    for (var p = 0; p < n.pages.length; p++) {
      final source = n.pages[p].objects;
      final restored = imported.pages[p].objects;
      expect(restored, hasLength(source.length));
      for (var i = 0; i < restored.length; i++) {
        final ink = restored[i];
        final original = source[i];
        expect(ink.inkCompacted, isTrue);
        expect(ink.points.length, lessThan(original.points.length));
        expect(ink.points.first.toJson(), original.points.first.toJson());
        expect(ink.points.last.toJson(), original.points.last.toJson());
      }
    }
    await timed('trash', () => repo.trashNotebooks([imported.id]));
    await timed('empty trash and verify live graph', repo.emptyTrash);
    expect(repo.notebook(imported.id), isNull);
    expect((await repo.checkIntegrity()).isValid, isTrue);
  } finally {
    await repo.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('browser IndexedDB production repository', () async {
    final name =
        'synthetic-import-perf-${DateTime.now().microsecondsSinceEpoch}';
    final db = await idbFactoryBrowser.open(
      name,
      version: 1,
      onUpgradeNeeded: (e) => e.database.createObjectStore('records'),
    );
    try {
      await exercise(IndexedDbKeyValueStore(db));
    } finally {
      await idbFactoryBrowser.deleteDatabase(name);
    }
  });
}
