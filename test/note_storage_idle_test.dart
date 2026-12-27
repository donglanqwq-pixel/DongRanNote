import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/data/derived_cache.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/platform/idle_library_maintenance.dart';
import 'package:lightweight_notes/platform/storage_io.dart';

void main() {
  testWidgets('idle storage eviction needs no page work and waits for input', (
    tester,
  ) async {
    late Directory root;
    late LibraryRepository repository;
    late File old, recent, protected;
    await tester.runAsync(() async {
      final parent = await Directory('build/tool-temp/note-storage-idle')
          .create(recursive: true);
      root = await parent.createTemp('idle-');
      repository = await LibraryRepository.open(
        store: await FileKeyValueStore.open(root),
      );
      final cache = await Directory('${root.path}/derived-cache-v1').create();
      old = File('${cache.path}/old.entry');
      final handle = await old.open(mode: FileMode.write);
      try {
        await handle.truncate(derivedCacheMaxBytes);
      } finally {
        await handle.close();
      }
      await old.setLastModified(DateTime.utc(2020));
      recent = await File('${cache.path}/recent.entry').writeAsBytes([1, 2]);
      protected = File('${root.path}/sync-sdk-v1/app/attachments/a.entry');
      await protected.parent.create(recursive: true);
      await protected.writeAsBytes([3, 4]);
    });
    try {
      expect(repository.hasIdleWork, isTrue);
      await tester.pumpWidget(
        IdleLibraryMaintenance(
          repository: repository,
          child: const SizedBox.expand(),
        ),
      );
      final pen = await tester.startGesture(const Offset(10, 10));
      await tester.pump(const Duration(seconds: 10));
      await pen.up();
      await tester.pump(const Duration(seconds: 4));
      expect(old.existsSync(), isTrue);
      await tester.pump(const Duration(seconds: 1));
      for (var i = 0; i < 100 && old.existsSync(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 15)),
        );
        // Advance the widget clock as well as real filesystem completions: the
        // namespace cleanup and cache eviction are separate 32 ms idle jobs.
        await tester.pump(const Duration(milliseconds: 32));
      }
      expect(old.existsSync(), isFalse);
      expect(recent.readAsBytesSync(), [1, 2]);
      expect(protected.readAsBytesSync(), [3, 4]);
    } finally {
      await tester.pumpWidget(const SizedBox());
      // The filesystem and the widget binding deliver completions on
      // different queues. Drive both until the actual close has returned.
      var closed = false;
      final close = repository.close().whenComplete(() => closed = true);
      for (var i = 0; i < 100 && !closed; i++) {
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
      }
      await tester.pump();
      expect(closed, isTrue);
      await close;
      await tester.runAsync(() => root.delete(recursive: true));
    }
  });
}
