import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/experiments/chunk_store_prototype.dart';

void main() {
  test('twenty operation cap never silently admits operation twenty-one', () {
    final store = PrototypeAtomicStore();
    final writer = PrototypeWriter(store, writerId: 'a');
    for (var i = 0; i < 20; i++) {
      expect(writer.tryRecord('stroke $i'), isTrue);
    }
    expect(writer.flushRequired, isTrue);
    expect(writer.tryRecord('stroke 20'), isFalse);
    store.failNext = true;
    expect(writer.flush, throwsStateError);
    expect(writer.unsavedOperations, 20);
    expect(store.read(), isEmpty);
    expect(writer.tryRecord('stroke 20'), isFalse);
    writer.flush();
    expect(store.read().length, 20);
    expect(writer.tryRecord('stroke 20'), isTrue);
    writer.flush();
    expect(store.read().last, 'stroke 20');
  });

  test('failure stages neither blocks nor head; retry is exactly once', () {
    final store = PrototypeAtomicStore();
    final writer = PrototypeWriter(store, writerId: 'a');
    writer.tryRecord('first');
    writer.flush();
    final before = store.blocks;
    writer.tryRecord('second');
    store.failNext = true;
    expect(writer.flush, throwsStateError);
    expect(store.blocks, before);
    expect(store.read(), ['first']);
    writer.flush();
    writer.flush();
    expect(store.read(), ['first', 'second']);
  });

  test('second window cannot open another loss budget', () {
    final store = PrototypeAtomicStore();
    final a = PrototypeWriter(store, writerId: 'a');
    expect(() => PrototypeWriter(store, writerId: 'b'), throwsA(isA<PrototypeBusy>()));
    for (var i = 0; i < 20; i++) { expect(a.tryRecord('$i'), isTrue); }
    expect(store.unacknowledgedStrokes, 20);
    expect(a.beginStroke(), isNull);
  });

  test('active and in-flight strokes share the same twenty-slot budget', () {
    final store = PrototypeAtomicStore();
    final writer = PrototypeWriter(store, writerId: 'a');
    for (var i = 0; i < 10; i++) { writer.tryRecord('$i'); }
    expect(writer.flushRecommended, isTrue);
    final batch = writer.prepareFlush()!;
    final active = <String>[];
    for (var i = 0; i < 10; i++) { active.add(writer.beginStroke()!); }
    expect(writer.beginStroke(), isNull);
    expect(store.unacknowledgedStrokes, 20);
    writer.publishFlush(batch);
    expect(store.unacknowledgedStrokes, 10);
    for (final id in active) { writer.finishStroke(id, id); }
    writer.flush();
    expect(store.unacknowledgedStrokes, 0);
    expect(store.read().length, 20);
  });

  test('cancel releases exactly its slot and stale writer cannot admit', () {
    final store = PrototypeAtomicStore();
    final a = PrototypeWriter(store, writerId: 'same label');
    final id = a.beginStroke()!;
    a.cancelStroke(id);
    expect(() => a.cancelStroke(id), throwsStateError);
    a.tryRecord('one'); a.close();
    final b = PrototypeWriter(store, writerId: 'same label');
    expect(a.beginStroke, throwsA(isA<PrototypeBusy>()));
    b.tryRecord('two'); b.flush();
    expect(store.read(), ['one', 'two']);
  });

  test('lost commit acknowledgement reconciles once without data duplication', () {
    final store = PrototypeAtomicStore();
    final writer = PrototypeWriter(store, writerId: 'a');
    writer.tryRecord('first');
    store.loseNextAcknowledgement = true;
    writer.flush(); writer.flush();
    expect(store.read(), ['first']);
    expect(store.unacknowledgedStrokes, 0);
  });

  test('compaction cannot replace committed content with an empty head', () {
    final store = PrototypeAtomicStore();
    final writer = PrototypeWriter(store, writerId: 'a');
    writer.tryRecord('first'); writer.flush();
    final invalid = PrototypeBatch(store.head.revision, {},
      PrototypeHead(store.head.revision + 1, [], [], commitId: 'bad'), compaction: true);
    expect(() => writer.publishCompaction(invalid), throwsStateError);
    expect(store.read(), ['first']);
  });

  test('older reader version is rejected before acquiring write ownership', () {
    final store = PrototypeAtomicStore();
    expect(() => PrototypeWriter(store, writerId: 'old', supportedVersion: 1),
      throwsA(isA<PrototypeUnsupportedVersion>()));
    final writer = PrototypeWriter(store, writerId: 'new');
    writer.tryRecord('ok'); writer.flush();
    expect(store.read(), ['ok']);
  });

  test('close drains prepared snapshot and strokes accepted afterwards', () {
    final store = PrototypeAtomicStore();
    final writer = PrototypeWriter(store, writerId: 'a');
    writer.tryRecord('first');
    writer.prepareFlush();
    writer.tryRecord('second');
    writer.close();
    expect(store.read(), ['first', 'second']);
    expect(store.unacknowledgedStrokes, 0);
    final next = PrototypeWriter(store, writerId: 'b');
    next.close();
  });

  test('failed close retains all pending strokes and writer ownership', () {
    final store = PrototypeAtomicStore();
    final writer = PrototypeWriter(store, writerId: 'a');
    writer.tryRecord('first');
    writer.prepareFlush();
    writer.tryRecord('second');
    store.failNext = true;
    expect(writer.close, throwsStateError);
    expect(writer.unsavedOperations, 2);
    expect(store.unacknowledgedStrokes, 2);
    expect(() => PrototypeWriter(store, writerId: 'b'), throwsA(isA<PrototypeBusy>()));
    writer.close();
    expect(store.read(), ['first', 'second']);
    expect(store.unacknowledgedStrokes, 0);
  });

  test('stale compaction cannot erase a newer committed operation', () {
    final store = PrototypeAtomicStore();
    final writer = PrototypeWriter(store, writerId: 'a');
    writer.tryRecord('first'); writer.flush();
    final compact = writer.prepareCompaction();
    writer.tryRecord('second'); writer.flush();
    expect(() => writer.publishCompaction(compact), throwsA(isA<PrototypeConflict>()));
    expect(store.read(), ['first', 'second']);
  });

  test('compaction preserves pending input and immutable blocks', () {
    final store = PrototypeAtomicStore();
    final writer = PrototypeWriter(store, writerId: 'a');
    writer.tryRecord('first'); writer.flush();
    final before = store.blocks;
    final compact = writer.prepareCompaction();
    writer.tryRecord('second');
    writer.publishCompaction(compact);
    expect(store.blocks, before);
    expect(store.head.log, isEmpty);
    expect(writer.unsavedOperations, 1);
    writer.flush();
    expect(store.read(), ['first', 'second']);
  });
}
