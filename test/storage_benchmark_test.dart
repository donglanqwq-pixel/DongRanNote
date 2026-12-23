import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';

void main() {
  test('measure changed-page writes and native archive worker responsiveness', () async {
    final store = MemoryKeyValueStore();
    final repository = await LibraryRepository.open(store: store);
    final pages = List.generate(
      80,
      (page) => NotePage(
        id: 'page_$page',
        objects: [
          for (var stroke = 0; stroke < 3; stroke++)
            NoteObject(
              id: 'ink_${page}_$stroke',
              type: ObjectType.ink,
              points: List.generate(
                120,
                (i) => InkPoint(
                  i.toDouble(),
                  (i % 7).toDouble(),
                  time: i.toDouble(),
                  pressure: .3 + (i % 5) / 10,
                ),
              ),
            ),
        ],
      ),
    );
    final note = Notebook(
      id: 'benchmark',
      title: '80 pages / 28,800 samples',
      pages: pages,
    );
    final full = Stopwatch()..start();
    await repository.saveNotebook(note);
    full.stop();
    final fullBytes = store.bytesWritten;
    final times = <int>[];
    final byteCounts = <int>[];
    for (var i = 0; i < 20; i++) {
      final before = store.bytesWritten;
      final timer = Stopwatch()..start();
      await repository.saveNotebook(
        note.copyWith(
          pages: [
            pages.first.copyWith(label: '$i'),
            ...pages.skip(1),
          ],
        ),
      );
      timer.stop();
      times.add(timer.elapsedMicroseconds);
      byteCounts.add(store.bytesWritten - before);
    }
    var timerTicks = 0;
    final periodic = Timer.periodic(
      const Duration(milliseconds: 1),
      (_) => timerTicks++,
    );
    final archiveTime = Stopwatch()..start();
    final archive = await repository.exportBackup();
    archiveTime.stop();
    periodic.cancel();
    final validateTime = Stopwatch()..start();
    final summary = await repository.inspectArchiveAsync(
      archive,
      expectBackup: true,
    );
    validateTime.stop();
    expect(summary.pageCount, 80);
    expect(timerTicks, greaterThan(0));
    expect(
      byteCounts.reduce((a, b) => a > b ? a : b),
      lessThan(fullBytes / 20),
    );
    final original = Uint8List(8 * 1024 * 1024)..last = 7;
    var digestTimerTicks = 0;
    final digestTimer = Timer.periodic(
      const Duration(milliseconds: 1),
      (_) => digestTimerTicks++,
    );
    final digestTime = Stopwatch()..start();
    final resource = await repository.putAsset(original, filename: '8MiB.bin');
    final roundTrip = await repository.readAsset(resource.id);
    digestTime.stop();
    digestTimer.cancel();
    expect(roundTrip!.length, original.length);
    expect(roundTrip.last, 7);
    expect(
      digestTimerTicks,
      greaterThan(0),
      reason:
          'Large original hashing must leave the native UI isolate responsive',
    );
    times.sort();
    final result = {
      'environment':
          'Flutter test / ${Platform.operatingSystem} / debug VM; not iPad performance',
      'pages': 80,
      'ink_samples': 28800,
      'iterations': 20,
      'initial_commit_ms': full.elapsedMicroseconds / 1000,
      'initial_commit_bytes': fullBytes,
      'single_page_bytes': byteCounts.last,
      'bytes_reduction_percent': (1 - byteCounts.last / fullBytes) * 100,
      'single_page_p50_ms': times[10] / 1000,
      'single_page_p95_ms': times[18] / 1000,
      'archive_encode_wall_ms': archiveTime.elapsedMicroseconds / 1000,
      'archive_decode_wall_ms': validateTime.elapsedMicroseconds / 1000,
      'archive_size_bytes': archive.length,
      'main_isolate_timer_ticks_during_encode': timerTicks,
      'resource_hash_roundtrip_bytes': original.length,
      'resource_hash_roundtrip_ms': digestTime.elapsedMicroseconds / 1000,
      'main_isolate_timer_ticks_during_resource_hash': digestTimerTicks,
      'notes': 'Native archive processing runs on a background isolate. Web compute is not a worker.',
    };
    await Directory('artifacts/reports/verification').create(recursive: true);
    await File('artifacts/reports/verification/storage-benchmark.json')
        .writeAsString(const JsonEncoder.withIndent('  ').convert(result));
    print(jsonEncode(result));
  });
}
