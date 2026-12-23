@TestOn('browser')
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:idb_shim/idb_browser.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/indexed_db_key_value_store.dart';
import 'package:lightweight_notes/data/idle_page_scope.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/page_block_store.dart';

class _ObservedInkPoint extends InkPoint {
  _ObservedInkPoint(int i, this.onEncode)
    : super(i * .125, (i % 7) * .5, time: i * 2.0, tilt: .35, orientation: -.4);
  final void Function() onEncode;

  @override
  List<double> toJson() {
    onEncode();
    return super.toJson();
  }
}

Future<void> exercise(KeyValueStore raw, String backend) async {
  final store = await PageBlockStore.open(
    raw,
    snapshots: AutomaticSnapshotPolicy.standard,
  );
  final repo = await LibraryRepository.open(store: store);
  try {
    final note = Notebook(
      id: 'export-note',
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
    await repo.saveNotebook(note);
    for (var run = 0; run < 3; run++) {
      final watch = Stopwatch()..start();
      var last = 0, peak = 0;
      void tick() {
        final now = watch.elapsedMicroseconds;
        if (now - last > peak) peak = now - last;
        last = now;
      }

      final timer = Timer.periodic(
        const Duration(milliseconds: 4),
        (_) => tick(),
      );
      final bytes = await repo.exportBackup();
      tick();
      timer.cancel();
      print(
        'EXPORT $backend run=$run points=40000 elapsedMs=${watch.elapsedMicroseconds / 1000} peakMs=${peak / 1000} bytes=${bytes.length}',
      );
      final decoded = await decodeArchiveAsync(bytes, expectBackup: true);
      expect(decoded.snapshot.notebooks.single.toJson(), note.toJson());
      expect(
        decoded.snapshot.notebooks.single.pages
            .expand((p) => p.objects)
            .fold<int>(0, (n, o) => n + o.points.length),
        40000,
      );
    }
  } finally {
    await repo.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'cancelled drag preparation stops during a dense archive entry',
    () async {
      const total = 20000;
      var active = true, encoded = 0;
      void observe() {
        if (++encoded == 128) Timer.run(() => active = false);
      }

      final note = Notebook(
        id: 'cancelled-drag',
        title: 'Cancelled drag',
        pages: [
          NotePage(
            id: 'dense-page',
            objects: [
              NoteObject(
                id: 'ink',
                type: ObjectType.ink,
                inkCompacted: true,
                points: List.generate(
                  total,
                  (i) => _ObservedInkPoint(i, observe),
                ),
              ),
            ],
          ),
        ],
      );
      final snapshot = LibrarySnapshot(
        notebooks: [note],
        folders: [],
        settings: {},
        assets: {},
        assetBytes: {},
        recent: {},
      );
      await expectLater(
        withIdlePagePriority(
          () => encodeArchiveAsync(snapshot, backup: false),
          () => active,
        ),
        throwsA(isA<IdlePageWorkCancelled>()),
      );
      expect(encoded, inInclusiveRange(128, total - 1));
    },
  );

  test('editable export yields during one dense notebook JSON entry', () async {
    const objects = 120, samples = 1000, total = objects * samples;
    var encoded = 0;
    var measuring = true;
    final firstTurn = Completer<int>();
    final watch = Stopwatch();
    void observe() {
      if (!measuring) return;
      if (++encoded == 1) {
        watch.start();
        Timer.run(() => firstTurn.complete(encoded));
      }
    }

    final note = Notebook(
      id: 'dense-export',
      title: '开放的雪窗 🖋',
      pages: [
        NotePage(
          id: 'dense-page',
          objects: [
            for (var i = 0; i < objects; i++)
              NoteObject(
                id: 'ink-$i',
                type: ObjectType.ink,
                inkCompacted: true,
                points: List.generate(
                  samples,
                  (j) => _ObservedInkPoint(i * samples + j, observe),
                ),
              ),
          ],
        ),
      ],
    );
    final bytes = await encodeArchiveAsync(
      LibrarySnapshot(
        notebooks: [note],
        folders: [],
        settings: {},
        assets: {},
        assetBytes: {},
        recent: {},
      ),
      backup: false,
    );
    watch.stop();
    final atFirstTurn = await firstTurn.future;
    print(
      'EDITABLE count=$total firstTurn=$atFirstTurn exportMs=${watch.elapsedMilliseconds}',
    );
    expect(encoded, total);
    expect(
      atFirstTurn,
      lessThan(total),
      reason:
          'the browser must regain control before all samples are serialized',
    );
    measuring = false;
    final decoded = const SafeArchiveCodec().decode(bytes, expectBackup: false);
    expect(decoded.snapshot.notebooks.single.toJson(), note.toJson());
  });

  test('memory 40000 point backup export and roundtrip', () async {
    await exercise(MemoryKeyValueStore(), 'memory');
  });
  test('isolated IndexedDB 40000 point backup export and roundtrip', () async {
    final name = 'synthetic-export-${DateTime.now().microsecondsSinceEpoch}';
    final db = await idbFactoryBrowser.open(
      name,
      version: 1,
      onUpgradeNeeded: (e) => e.database.createObjectStore('records'),
    );
    try {
      await exercise(IndexedDbKeyValueStore(db), 'indexeddb');
    } finally {
      await idbFactoryBrowser.deleteDatabase(name);
    }
  });
}
