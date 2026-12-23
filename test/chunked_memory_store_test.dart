// Written regression cases, NOT EXECUTED. Synthetic memory stores only.
import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/experiments/chunked_memory_store.dart';

Uint8List bytes(String value) => Uint8List.fromList(utf8.encode(value));
class AcknowledgementLossStore extends MemoryKeyValueStore {
  bool loseNextAcknowledgement = false;
  @override
  Future<void> commit(Map<String, Uint8List> writes,
      {Set<String> deletes = const {}}) async {
    await super.commit(writes, deletes: deletes);
    if (loseNextAcknowledgement) {
      loseNextAcknowledgement = false;
      throw StateError('Synthetic acknowledgement lost after publication');
    }
  }
}

MemoryKeyValueStore recoveredMemory(MemoryKeyValueStore source) {
  final recovered = MemoryKeyValueStore();
  for (final entry in source.records.entries) {
    recovered.records[entry.key] = Uint8List.fromList(entry.value);
  }
  return recovered;
}

void main() {
  test('page payloads colliding with envelope signature round trip exactly once', () async {
    final memory = MemoryKeyValueStore();
    final store = ChunkedMemoryStore(memory, chunkBytes: 64);
    final payloads = [
      bytes(r'DNRCHUNK2\n'),
      bytes(r'DNRCHUNK2\n' '{"version":2}'),
      bytes(r'DNRCHUNK2\n' + List.filled(200, 'x').join()),
      bytes('DNRCHUNK2\n'),
      Uint8List(0),
    ];
    for (var i = 0; i < payloads.length; i++) {
      final key = 'page/n/$i';
      await store.commit({key: payloads[i]});
      expect(await store.read(key), payloads[i]);
      final reopened = ChunkedMemoryStore(recoveredMemory(memory));
      expect(await reopened.read(key), payloads[i]);
    }
    await store.commit({'catalog': payloads.first});
    expect(await store.read('catalog'), payloads.first);
  });
  test('uncertain acknowledgement reopens complete new generation, retry is idempotent', () async {
    final memory = AcknowledgementLossStore();
    final store = ChunkedMemoryStore(memory, chunkBytes: 32);
    final page = bytes(List.filled(96, 'new generation').join());
    final catalog = bytes('new catalog');
    memory.loseNextAcknowledgement = true;
    await expectLater(store.commit({'page/n/p': page, 'catalog': catalog}), throwsStateError);
    final reopened = ChunkedMemoryStore(recoveredMemory(memory));
    expect(await reopened.read('page/n/p'), page);
    expect(await reopened.read('catalog'), catalog);
    final keyCount = memory.records.length;
    await store.commit({'page/n/p': page, 'catalog': catalog});
    expect(memory.records.length, keyCount);
    expect(await store.read('page/n/p'), page);
  });
  test('retained old chunks let an explicitly retained generation be restored', () async {
    final memory = MemoryKeyValueStore();
    final store = ChunkedMemoryStore(memory, chunkBytes: 32);
    final old = bytes(List.filled(96, 'old').join());
    await store.commit({'page/n/p': old, 'catalog': bytes('old catalog')});
    final oldHead = Uint8List.fromList(memory.records['page/n/p']!);
    final oldCatalog = Uint8List.fromList(memory.records['catalog']!);
    await store.commit({'page/n/p': bytes(List.filled(96, 'new').join()),
      'catalog': bytes('new catalog')});
    final restored = recoveredMemory(memory);
    restored.records['page/n/p'] = oldHead;
    restored.records['catalog'] = oldCatalog;
    final reopened = ChunkedMemoryStore(restored);
    expect(await reopened.read('page/n/p'), old);
    expect(await reopened.read('catalog'), oldCatalog);
    // Recovery is explicit; this does not claim latest generation survived.
  });
  test('real repository API saves and reopens synthetic chunked note', () async {
    final memory = MemoryKeyValueStore();
    final store = ChunkedMemoryStore(memory, chunkBytes: 64);
    final repo = await LibraryRepository.open(store: store);
    final note = Notebook(id: 'synthetic', title: 'Fixture', pages: [
      NotePage(id: 'p', objects: [NoteObject(id: 't', type: ObjectType.text,
        text: List.filled(100, 'synthetic only').join())]),
    ]);
    await repo.saveNotebook(note);
    expect(memory.records.keys.any((k) => k.startsWith('_experimental_chunk/')), isTrue);
    final reopened = await LibraryRepository.open(store: ChunkedMemoryStore(memory));
    expect(reopened.notebook(note.id)!.pages.single.toJson(), note.pages.single.toJson());
    expect(utf8.decode(memory.records['catalog']!).startsWith('{'), isTrue);
  });
  test('failed atomic publication preserves old page and catalog', () async {
    final memory = MemoryKeyValueStore();
    final store = ChunkedMemoryStore(memory, chunkBytes: 32);
    await store.commit({'page/n/p': bytes('old'), 'catalog': bytes('old catalog')});
    final before = {for (final e in memory.records.entries) e.key: e.value.toList()};
    memory.failNextCommit = true;
    await expectLater(store.commit({'page/n/p': bytes(List.filled(100, 'x').join()),
      'catalog': bytes('new catalog')}), throwsStateError);
    expect({for (final e in memory.records.entries) e.key: e.value.toList()}, before);
    expect(await store.read('page/n/p'), bytes('old'));
  });
  test('mixed raw and chunk pages, deletion, repeated blocks', () async {
    final memory = MemoryKeyValueStore();
    final store = ChunkedMemoryStore(memory, chunkBytes: 32);
    await store.commit({'page/n/raw': bytes('{}'), 'page/n/large': bytes(List.filled(96, 'x').join())});
    expect(memory.records.keys.where((k) => k.startsWith('_experimental_chunk/')).length, 1);
    expect(await store.read('page/n/large'), bytes(List.filled(96, 'x').join()));
    expect(await store.read('page/n/raw'), bytes('{}'));
    expect((await store.keys()).length, 2);
    await store.commit({}, deletes: {'page/n/large'});
    expect(await store.read('page/n/large'), isNull);
    expect(await store.read('page/n/raw'), bytes('{}'));
  });
  test('corrupt or missing block fails instead of returning partial bytes', () async {
    final memory = MemoryKeyValueStore();
    final store = ChunkedMemoryStore(memory, chunkBytes: 32);
    await store.commit({'page/n/p': bytes(List.filled(96, 'x').join())});
    final key = memory.records.keys.firstWhere((k) => k.startsWith('_experimental_chunk/'));
    memory.records[key]![0] = 0;
    await expectLater(store.read('page/n/p'), throwsFormatException);
    memory.records.remove(key);
    await expectLater(store.read('page/n/p'), throwsFormatException);
  });
  test('input mutation during cooperative encoding does not change snapshot', () async {
    final store = ChunkedMemoryStore(MemoryKeyValueStore(), chunkBytes: 32);
    final source = bytes(List.filled(96, 'x').join());
    final future = store.commit({'page/n/p': source});
    source.fillRange(0, source.length, 0);
    await future;
    expect(await store.read('page/n/p'), bytes(List.filled(96, 'x').join()));
  });
}
