import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/page_block_store.dart';
import 'package:lightweight_notes/platform/storage_io.dart' as native;
import 'package:lightweight_notes/platform/storage_stub.dart' as stub;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'production policy captures changed saves at 15 minutes and retains 20',
    () async {
      var now = DateTime.utc(2026, 11, 15);
      final raw = MemoryKeyValueStore();
      final store = await PageBlockStore.open(
        raw,
        snapshots: AutomaticSnapshotPolicy.standard,
        now: () => now,
      );
      final repo = await LibraryRepository.open(store: store);
      addTearDown(repo.close);
      var note = await repo.createNotebook('initial');
      expect(await repo.noteSnapshots(note.id), hasLength(1));
      now = now.add(const Duration(minutes: 14, seconds: 59));
      note = note.copyWith(title: 'before interval');
      await repo.saveNotebook(note);
      expect(await repo.noteSnapshots(note.id), hasLength(1));
      now = now.add(const Duration(seconds: 1));
      await repo.saveNotebook(note);
      expect(await repo.noteSnapshots(note.id), hasLength(2));
      for (var i = 2; i <= 20; i++) {
        now = now.add(const Duration(minutes: 15));
        note = note.copyWith(title: 'version $i');
        await repo.saveNotebook(note);
      }
      final snapshots = await repo.noteSnapshots(note.id);
      expect(snapshots, hasLength(20));
      expect(snapshots.first.title, 'version 20');
      expect(snapshots.last.title, 'initial');
      now = now.add(const Duration(minutes: 15));
      await repo.saveNotebook(note);
      expect(
        (await repo.noteSnapshots(note.id)).map((s) => s.id),
        snapshots.map((s) => s.id),
      );
      await repo.restoreNoteSnapshot(note.id, snapshots.last.id);
      expect(repo.notebooks.single.title, 'initial');
      expect(await repo.noteSnapshots(note.id), hasLength(20));
      expect((await repo.checkIntegrity()).isValid, isTrue);
    },
  );

  test(
    'stub platform entry creates an automatic snapshot without opt-in',
    () async {
      final repo = await LibraryRepository.open(
        store: await stub.openPlatformStore(),
      );
      addTearDown(repo.close);
      final note = await repo.createNotebook('stub');
      expect((await repo.noteSnapshots(note.id)).single.title, 'stub');
    },
  );

  test(
    'native default entry captures history and reopens the same data directory',
    () async {
      final parent = await Directory('build/tool-temp/verification')
          .create(recursive: true);
      final directory = await parent.createTemp('snapshot-defaults-');
      addTearDown(() => directory.delete(recursive: true));
      const channel = MethodChannel('plugins.flutter.io/path_provider');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            if (call.method == 'getApplicationSupportDirectory') {
              return directory.path;
            }
            throw MissingPluginException(call.method);
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );
      final repo = await LibraryRepository.open(
        store: await native.openPlatformStore(),
      );
      final note = await repo.createNotebook('native');
      expect((await repo.noteSnapshots(note.id)).single.title, 'native');
      await repo.close();
      final reopened = await LibraryRepository.open(
        store: await native.openPlatformStore(),
      );
      addTearDown(reopened.close);
      expect(reopened.notebooks.single.id, note.id);
      expect((await reopened.noteSnapshots(note.id)).single.title, 'native');
      expect(
        await Directory('${directory.path}/lightweight_notes_v1').exists(),
        isTrue,
      );
    },
  );
}
