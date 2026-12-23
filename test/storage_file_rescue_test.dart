import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/page_block_store.dart';
import 'package:lightweight_notes/platform/storage_io.dart';

void main() {
  test('a corrupt or missing native reading-position blob cannot hide a valid notebook', () async {
    final parent = await Directory('build').create(recursive: true);
    final root = await parent.createTemp('reading-position-');
    final canonical = await root.resolveSymbolicLinks();
    final expectedParent = await parent.resolveSymbolicLinks();
    addTearDown(() async {
      if (!canonical.startsWith(
        '$expectedParent${Platform.pathSeparator}reading-position-',
      )) {
        throw StateError('Unexpected fixture folder');
      }
      await Directory(canonical).delete(recursive: true);
    });
    Future<LibraryRepository> open() async => LibraryRepository.openCatalog(
      store: await PageBlockStore.open(await FileKeyValueStore.open(root)),
    );
    const key = 'navigation/last-page/note';
    final note = Notebook(
      id: 'note',
      title: 'original',
      pages: [
        NotePage(
          id: 'first',
          objects: [NoteObject(id: 'a', type: ObjectType.text, text: 'first')],
        ),
        NotePage(
          id: 'second',
          objects: [NoteObject(id: 'b', type: ObjectType.text, text: 'second')],
        ),
      ],
    );
    final seed = await open();
    try {
      await seed.saveNotebook(note);
      await seed.rememberNotebookPage('note', 'second');
    } finally {
      await seed.close();
    }
    final index = File('${root.path}/index.json');
    final envelope = jsonDecode(await index.readAsString()) as Map;
    final records = jsonDecode(envelope['payload'] as String) as Map;
    final blob = File('${root.path}/blobs/${records[key]}');

    for (final missing in [false, true]) {
      final before = await index.readAsBytes();
      if (missing) {
        await blob.delete();
      } else {
        // Valid position JSON with a digest mismatch must not reach the parser.
        await blob.writeAsString('{"pageId":"third"}');
      }
      final reader = await open();
      try {
        await expectLater(reader.store.read(key), throwsFormatException);
        final opening = await reader.openNotebookPage('note');
        expect(opening.initialPageId, 'first');
        expect(
          opening.notebook.pages.single.toJson(),
          note.pages.first.toJson(),
        );
        expect((await reader.loadNotebook('note')).toJson(), note.toJson());
        expect(await index.readAsBytes(), before);

        await reader.rememberNotebookPage('note', 'second');
        expect((await reader.openNotebookPage('note')).initialPageId, 'second');
      } finally {
        await reader.close();
      }
    }
  });

  test('conflicting asset notebook exports old immutable resources after GC and restores', () async {
    final root = await (await Directory('build').create(recursive: true))
        .createTemp('rescue-');
    try {
      final aStore = await FileKeyValueStore.open(root);
      final a = await LibraryRepository.open(store: aStore);
      final imageBytes = Uint8List.fromList([1, 2, 3, 4]);
      final pdfBytes = Uint8List.fromList([37, 80, 68, 70, 45]);
      final image = await a.putAsset(
        imageBytes,
        filename: 'synthetic.png',
        mimeType: 'image/png',
      );
      final pdf = await a.putAsset(
        pdfBytes,
        filename: 'synthetic.pdf',
        mimeType: 'application/pdf',
      );
      final note = Notebook(
        id: 'note',
        title: 'original',
        pages: [
          NotePage(
            id: 'page',
            background: PageBackground(
              kind: BackgroundKind.pdf,
              assetId: pdf.id,
            ),
            objects: [
              NoteObject(
                id: 'image',
                type: ObjectType.image,
                assetId: image.id,
              ),
            ],
          ),
        ],
      );
      await a.saveNotebook(note);
      final bStore = await FileKeyValueStore.open(root);
      final b = await LibraryRepository.open(store: bStore);
      // A newer instance removes old resource refs, then advances beyond previous index.
      final winner = await FileKeyValueStore.open(root);
      await winner.commit(
        {
          'other': Uint8List.fromList([8]),
        },
        deletes: {'asset/${image.id}', 'asset/${pdf.id}'},
      );
      await winner.commit({
        'other': Uint8List.fromList([9]),
      });
      await a.close();
      await winner.compact();
      final edited = b.notebook('note')!.copyWith(title: 'unsaved rescue');
      await expectLater(
        b.saveNotebook(edited),
        throwsA(isA<StoreConflictException>()),
      );
      final archive = await b.exportNotebookSnapshot(edited);
      final restored = await LibraryRepository.open(
        store: MemoryKeyValueStore(),
      );
      final imported = await restored.importNative(archive);
      expect(imported.title, 'unsaved rescue');
      expect(
        await restored.readAsset(imported.pages.first.objects.first.assetId!),
        imageBytes,
      );
      expect(
        await restored.readAsset(imported.pages.first.background.assetId!),
        pdfBytes,
      );
      expect((await restored.checkIntegrity()).errors, isEmpty);
      expect(await winner.read('asset/${image.id}'), isNull);
      await b.close();
      await restored.close();
      await winner.close();
    } finally {
      await root.delete(recursive: true);
    }
  });
}
