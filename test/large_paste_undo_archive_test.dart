import 'dart:async';
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/notebook_autosave.dart';
import 'package:lightweight_notes/data/page_block_store.dart';

class _HeldCommit extends MemoryKeyValueStore {
  bool hold = false;
  final entered = Completer<void>(), resume = Completer<void>();
  @override
  Future<void> commit(
    Map<String, Uint8List> writes, {
    Set<String> deletes = const {},
  }) async {
    if (hold && writes.keys.any((k) => k.startsWith('notebook/'))) {
      hold = false;
      entered.complete();
      await resume.future;
    }
    await super.commit(writes, deletes: deletes);
  }
}

void main() {
  test('archive after undo excludes 4100 copies even when their commit was in flight', () async {
    const baseCount = 410, copies = 10;
    final original = Notebook(
      id: 'dense',
      title: '复制后撤销',
      pages: [
        NotePage(
          id: 'p',
          objects: [
            for (var i = 0; i < baseCount; i++)
              NoteObject(
                id: 'original-$i',
                type: ObjectType.ink,
                position: Offset(15 + (i % 19) * 23.0, 10 + (i ~/ 19) * 25.0),
                width: 12,
                height: 12,
                points: [
                  for (var j = 0; j < 12; j++)
                    InkPoint(j.toDouble(), (i + j) % 4.0, time: j * 12.0),
                ],
              ),
          ],
        ),
      ],
    );
    final raw = _HeldCommit();
    final repo = await LibraryRepository.open(
      store: await PageBlockStore.open(raw),
    );
    final queue = NotebookAutosave(
      save: repo.saveNotebook,
      onErrorChanged: (_) {},
    );
    final editor = EditorController(
      original,
      clipboard: EditorClipboard(),
      onChanged: queue.schedule,
    );
    try {
      await repo.saveNotebook(original);
      editor.selectAll();
      editor.copySelection();
      for (var i = 0; i < copies; i++) {
        editor.paste();
      }
      expect(editor.page.objects, hasLength(4510));
      raw.hold = true;
      final saving = queue.flush();
      await raw.entered.future;
      for (var i = 0; i < copies; i++) {
        editor.undo();
      }
      expect(editor.page.objects, original.pages.single.objects);
      final export = () async {
        // Match editable export's ordering: flush admitted changes, persist
        // the current editor snapshot, then read the durable archive.
        await queue.flush();
        await repo.saveNotebook(editor.notebook);
        return repo.exportNative(original.id);
      }();
      raw.resume.complete();
      await saving;
      final bytes = await export;
      final decoded = const SafeArchiveCodec().decode(
        bytes,
        expectBackup: false,
      );
      expect(
        decoded.snapshot.notebooks.single.pages.single.toJson(),
        original.pages.single.toJson(),
      );
      expect(queue.hasPendingChanges, isFalse);
      expect((await repo.checkIntegrity()).isValid, isTrue);
    } finally {
      if (!raw.resume.isCompleted) raw.resume.complete();
      editor.dispose();
      await queue.settle();
      await repo.close();
    }
  }, timeout: const Timeout(Duration(seconds: 15)));
}
