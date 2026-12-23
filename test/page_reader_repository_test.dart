import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/platform/storage_io.dart';
import 'support/page_record_fixture.dart';

void main() {
  late Directory dir;
  setUp(() async {
    await Directory('build').create(recursive: true);
    dir = await Directory('build').createTemp('reader-repository-');
  });
  tearDown(() async => dir.delete(recursive: true));

  Future<(FileKeyValueStore, Notebook)> seed() async {
    final store = await FileKeyValueStore.open(dir);
    final repo = await LibraryRepository.open(store: store);
    final note = Notebook(id: 'mixed', title: '合成混合页', pages: [
      NotePage(id: 'compressed', objects: [NoteObject(id: 'stroke', type: ObjectType.ink,
        points: [const InkPoint(1.125, -2.875, pressure: .333333333333, time: 123.125)])]),
      NotePage(id: 'raw', width: 777),
    ]);
    await repo.saveNotebook(note);
    final key = 'page/mixed/compressed';
    await store.commit({key: envelope((await store.read(key))!)});
    return (store, note);
  }

  test('real file mixed pages open without rewriting, export logical archives and restore', () async {
    final (store, note) = await seed();
    final index = await File('${dir.path}/index.json').readAsBytes();
    final encoded = (await store.read('page/mixed/compressed'))!;
    final repo = await LibraryRepository.open(store: await FileKeyValueStore.open(dir));
    expect(repo.notebook(note.id)!.toJson(), note.toJson());
    expect((await repo.checkIntegrity()).errors, isEmpty);
    expect(await File('${dir.path}/index.json').readAsBytes(), index);
    await repo.saveSettings({'theme': 'dark'});
    expect(await repo.store.read('page/mixed/compressed'), encoded);
    final native = await repo.exportNative(note.id);
    final backup = await repo.exportBackup();
    final imported = await LibraryRepository.open(store: MemoryKeyValueStore());
    final n = await imported.importNative(native);
    expect(n.pages.first.objects.first.points.first.toJson(),
      note.pages.first.objects.first.points.first.toJson());
    final restored = await LibraryRepository.open(store: MemoryKeyValueStore());
    await restored.restoreBackup(backup, replace: true);
    expect(restored.notebook(note.id)!.toJson(), note.toJson());
    for (final key in (await restored.store.keys()).where((k) => k.startsWith('page/'))) {
      expect((await restored.store.read(key))!.first, 123);
    }
  });

  test('real repository opens the compressed previous committed generation', () async {
    final (store, note) = await seed();
    await store.commit({'page/mixed/compressed': Uint8List.fromList([123,125])});
    await File('${dir.path}/index.json').writeAsString('{interrupted');
    final recovered = await FileKeyValueStore.open(dir);
    expect(recovered.recoveredPreviousIndex, isTrue);
    final repo = await LibraryRepository.open(store: recovered);
    expect(repo.notebook(note.id)!.toJson(), note.toJson());
    expect((await repo.checkIntegrity()).errors, isEmpty);
  });

  test('failed multi-page save keeps mixed committed pages and repository snapshot', () async {
    final (_, note) = await seed();
    final store = await FileKeyValueStore.open(dir);
    final repo = await LibraryRepository.open(store: store);
    final before = {for (final p in note.pages)
      'page/mixed/${p.id}': await store.read('page/mixed/${p.id}')};
    await Directory('${dir.path}/index.json.pending').create();
    final changed = note.copyWith(pages: [
      for (final p in note.pages) p.copyWith(width: p.width + 123),
    ]);
    await expectLater(repo.saveNotebook(changed), throwsA(isA<FileSystemException>()));
    expect(repo.notebook(note.id)!.toJson(), note.toJson());
    final reopened = await FileKeyValueStore.open(dir);
    for (final entry in before.entries) {
      expect(await reopened.read(entry.key), entry.value);
    }
    final restored = await LibraryRepository.open(store: reopened);
    expect(restored.notebook(note.id)!.toJson(), note.toJson());
  });

  test('valid file index with corrupt envelope fails without silent rollback or writes', () async {
    final (store, _) = await seed();
    final bad = (await store.read('page/mixed/compressed'))!;
    bad[16] ^= 255;
    await store.commit({'page/mixed/compressed': bad});
    final index = await File('${dir.path}/index.json').readAsBytes();
    await expectLater(LibraryRepository.open(store: await FileKeyValueStore.open(dir)),
      throwsFormatException);
    expect(await File('${dir.path}/index.json').readAsBytes(), index);
    expect(await (await FileKeyValueStore.open(dir)).read('page/mixed/compressed'), bad);
  });
}
