import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/page_block_store.dart';

void main() {
  test(
    'diagnostics keep useful stage order without form or note data',
    () async {
      final logs = <String>[];
      await runZoned(
        () async {
          final repository = await LibraryRepository.openCatalog(
            store: await PageBlockStore.open(
              MemoryKeyValueStore(),
              snapshots: AutomaticSnapshotPolicy.standard,
            ),
          );
          try {
            final note = await repository.createNotebook('PRIVATE NOTE TITLE');
            final snapshot = (await repository.noteSnapshots(note.id)).single;
            await repository.restoreNoteSnapshot(note.id, snapshot.id);
            final backup = await repository.exportBackup();
            final prepared = await repository.prepareBackup(backup);
            await repository.restorePreparedBackups([prepared], replace: true);
            await expectLater(
              repository.prepareBackup(Uint8List.fromList([0xff])),
              throwsFormatException,
            );
          } finally {
            await repository.close();
          }
        },
        zoneSpecification: ZoneSpecification(
          print: (_, _, _, line) {
            if (line.startsWith('[note-library]')) logs.add(line);
          },
        ),
      );

      if (!const bool.fromEnvironment('NOTE_TRACE_LIBRARY')) {
        expect(logs, isEmpty);
        return;
      }
      final format = RegExp(
        r'^\[note-library\] \+(\d+)us note\.library\.([a-z_.]+)$',
      );
      final names = <String>[];
      var lastUs = 0;
      for (final line in logs) {
        final match = format.firstMatch(line);
        expect(match, isNotNull);
        final us = int.parse(match!.group(1)!);
        expect(us, greaterThanOrEqualTo(lastUs));
        lastUs = us;
        names.add(match.group(2)!);
      }
      expect(names, [
        'catalog.store.begin',
        'catalog.store.done',
        'catalog.metadata.begin',
        'catalog.metadata.done',
        'snapshot.restore.begin',
        'snapshot.read.begin',
        'snapshot.read.done',
        'snapshot.commit.begin',
        'snapshot.commit.done',
        'backup.verify.begin',
        'backup.verify.done',
        'backup.restore.begin',
        'backup.previous_archive.ready',
        'backup.commit.begin',
        'backup.commit.done',
        'backup.verify.begin',
        'backup.verify.failed',
      ]);
    },
  );
}
