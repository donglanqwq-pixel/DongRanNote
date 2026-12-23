import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/ink_batch_cache.dart';
import 'package:lightweight_notes/core/models.dart';

NoteObject stroke(String id, {int samples = 3}) => createInkStroke(
  List.generate(
    samples,
    (i) => InkPoint(i.toDouble(), i.toDouble(), pressure: .5),
  ),
  BrushPreset(kind: BrushKind.fountain),
  id: id,
);

void batchPass(InkBatchCache cache, String page, List<NoteObject> objects) {
  final recorder = PictureRecorder();
  cache.paint(Canvas(recorder), page, objects, paintInk);
  recorder.endRecording().dispose();
}

void singlePass(InkRenderCache cache, NoteObject object, {String? page}) {
  final recorder = PictureRecorder();
  cache.paint(Canvas(recorder), object, pageId: page);
  recorder.endRecording().dispose();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('two visible pages retain warm batches without recording again', () {
    final cache = InkRenderCache();
    addTearDown(cache.dispose);
    final a = [stroke('a')], b = [stroke('b')];
    batchPass(cache.batches, 'a', a);
    batchPass(cache.batches, 'b', b);

    cache.retainPages({'a', 'b'});
    batchPass(cache.batches, 'a', a);
    batchPass(cache.batches, 'b', b);

    expect(cache.batches.recordings, 2);
    expect(cache.batches.hits, 2);
    expect(cache.batches.entryCount, 2);
    expect(cache.batches.sampleCount, 6);
  });

  test('offscreen page releases exact batch budget for another page', () {
    final cache = InkBatchCache(chunkSize: 1, maxChunks: 2, maxSamples: 7);
    addTearDown(cache.dispose);
    final a = [stroke('a')], b = [stroke('b', samples: 4)];
    final c = [stroke('c')];
    batchPass(cache, 'a', a);
    batchPass(cache, 'b', b);
    batchPass(cache, 'c', c);
    expect(cache.recordings, 2);
    expect(cache.bypassedStrokes, 1);
    expect(cache.sampleCount, 7);

    cache.retainPages({'b', 'c'});
    expect(cache.entryCount, 1);
    expect(cache.sampleCount, 4);
    batchPass(cache, 'b', b);
    batchPass(cache, 'c', c);
    expect(cache.hits, 1);
    expect(cache.recordings, 3);
    expect(cache.entryCount, 2);
    expect(cache.sampleCount, 7);

    cache.retainPages({});
    expect(cache.entryCount, 0);
    expect(cache.sampleCount, 0);
  });

  test(
    'retained batch still invalidates changed identity with the same ID',
    () {
      final cache = InkBatchCache(maxSamples: 3);
      addTearDown(cache.dispose);
      final original = stroke('a');
      batchPass(cache, 'a', [original]);
      cache.retainPages({'a'});
      batchPass(cache, 'a', [original.copyWith(color: 0xff2244aa)]);

      expect(cache.recordings, 2);
      expect(cache.hits, 0);
      expect(cache.entryCount, 1);
      expect(cache.sampleCount, 3);
    },
  );

  test(
    'visible single pictures stay warm and offscreen slots are released',
    () {
      final cache = InkRenderCache(capacity: 2);
      addTearDown(cache.dispose);
      final a = stroke('a'), b = stroke('b'), c = stroke('c');
      singlePass(cache, a, page: 'a');
      singlePass(cache, b, page: 'b');
      cache.retainPages({'a', 'b'});
      singlePass(cache, a, page: 'a');
      singlePass(cache, b, page: 'b');
      expect(cache.hits, 2);
      expect(cache.misses, 2);

      cache.retainPages({'b', 'c'});
      expect(cache.entryCount, 1);
      singlePass(cache, c, page: 'c');
      expect(cache.entryCount, 2);
      expect(cache.bypasses, 0);
      singlePass(cache, b.copyWith(color: 0xff2244aa), page: 'b');
      expect(cache.misses, 4);
      expect(cache.hits, 2);
      expect(cache.entryCount, 2);
    },
  );

  test('empty visibility clears page caches but keeps null-page pictures', () {
    final cache = InkRenderCache();
    addTearDown(cache.dispose);
    final independent = stroke('independent'), paged = stroke('paged');
    singlePass(cache, independent);
    singlePass(cache, paged, page: 'page');
    batchPass(cache.batches, 'page', [paged]);

    cache.retainPages({});
    expect(cache.entryCount, 1);
    expect(cache.batches.entryCount, 0);
    expect(cache.batches.sampleCount, 0);
    singlePass(cache, independent);
    expect(cache.hits, 1);
    expect(cache.misses, 2);
    singlePass(cache, independent.copyWith(color: 0xff2244aa));
    expect(cache.misses, 3);
    expect(cache.entryCount, 1);
  });
}
