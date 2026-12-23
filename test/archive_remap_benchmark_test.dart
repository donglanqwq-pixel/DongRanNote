import 'dart:async';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/page_block_store.dart';

void main() {
  test('measure the first event-loop opportunity during a verified restore', () async {
    const pages = 10, objects = 4500;
    final content = Notebook(
      id: 'original',
      title: 'Dense generated fixture',
      pages: [
        for (int p = 0; p < pages; p++)
          NotePage(
            id: 'p$p',
            objects: [
              for (int i = 0; i < objects; i++)
                NoteObject(
                  id: 's${p}_$i',
                  type: ObjectType.shape,
                  position: Offset(i / 19, i % 690.0),
                  width: 3.0 + (i % 24),
                  groupId: i % 3 == 0 ? 'shared' : null,
                ),
            ],
          ),
      ],
    );
    final archive = const SafeArchiveCodec().encode(
      LibrarySnapshot(
        notebooks: [content],
        folders: [],
        settings: {},
        assets: {},
        assetBytes: {},
        recent: {},
      ),
      backup: true,
    );
    final store = MemoryKeyValueStore();
    final blocks = await PageBlockStore.open(store);
    final repo = await LibraryRepository.open(store: blocks);
    final original = await repo.createNotebook('Preserved');
    final prepared = await repo.prepareBackup(archive);
    final ready = Completer<int>();
    final complete = Stopwatch();
    repo.addListener(() {
      if (repo.isSaving && !complete.isRunning) {
        complete.start();
        Timer.run(() {
          ready.complete(complete.elapsedMicroseconds);
          expect(repo.catalogEntries.single.id, original.id);
        });
      }
    });
    final count = store.commitCount;
    final summary = await repo.restorePreparedBackups([prepared]);
    final duration = complete.elapsedMicroseconds;
    print(
      'REMAP first=${await ready.future}us total=${duration}us pages=${summary.pageCount} objects=${pages * objects}',
    );
    expect(store.commitCount, count + 1);
    final imported = repo.notebooks.singleWhere((n) => n.id != original.id);
    expect(
      imported.pages.expand((p) => p.objects).map((o) => o.id).toSet(),
      hasLength(pages * objects),
    );
    expect(
      imported.pages.first.objects.first.groupId,
      imported.pages.last.objects.first.groupId,
    );
    await repo.close();
  }, timeout: const Timeout(Duration(seconds: 150)));
}
