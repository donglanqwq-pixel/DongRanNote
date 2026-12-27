import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/platform/note_sync_controller_io.dart';
import 'package:lightweight_notes/platform/note_sync_profile_store.dart';
import 'package:lightweight_notes/platform/storage_io.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('offline startup clears the old store and preserves local writing and new sends', () async {
    final root = await Directory('build/tool-temp').absolute
        .createTemp('upgrade-');
    addTearDown(() => root.delete(recursive: true));
    Future<LibraryRepository> open() async => LibraryRepository.openCatalog(
      store: await openNativeLibraryStore(root),
    );
    final original = await open();
    final note = await original.createNotebook('Before upgrade');
    const size = 1024 * 1024 + 31;
    await original.store.commit({
      'sync/revisions-v1/old/body': Uint8List(size),
    });
    final base = NoteSyncProfileStore.forProvider(original.store)
        .directory
        .path;
    await original.close();
    Future<File> seed(String name) async {
      final file = File('$base/$name');
      await file.parent.create(recursive: true);
      return file.writeAsBytes([8, 2]);
    }

    final db = await seed('journal.sqlite');
    final body = await seed(
      'attachments/gs-attachment-0123456789abcdef0123456789abcdef/body',
    );
    final next = await seed('file-delivery-v1/journal.sqlite');
    Future<bool> hasLegacyBlob() async =>
        Directory('${root.path}/blobs')
            .list()
            .any((e) => e is File && e.lengthSync() == size);
    expect(await hasLegacyBlob(), isTrue);
    final repo = await open();
    final controller = WindowsNoteSyncController.forIsolatedTest(
      repo,
      dllPath: File('third_party/globalsend_sdk/windows/globalsend_sdk.dll')
          .absolute
          .path,
      centerCaPem: Uint8List(0),
    );
    try {
      await controller.initialize();
      expect(await db.exists(), isFalse);
      expect(await body.exists(), isFalse);
      expect(await next.readAsBytes(), [8, 2]);
      while (repo.hasIdleWork) {
        await repo.prepareIdleStep(() => true);
      }
      expect(await hasLegacyBlob(), isFalse);
      final local = await repo.loadNotebook(note.id);
      expect(local.title, 'Before upgrade');
      await repo.saveNotebook(local.copyWith(title: 'Edited after upgrade'));
    } finally {
      await controller.close();
      await repo.close();
    }
    final reopened = await open();
    try {
      expect(
        (await reopened.loadNotebook(note.id)).title,
        'Edited after upgrade',
      );
      expect(await reopened.exportBackup(), isNotEmpty);
      expect(
        (await reopened.store.keys()).where((k) => k.startsWith('sync/')),
        isEmpty,
      );
    } finally {
      await reopened.close();
    }
  }, skip: !Platform.isWindows);
}
