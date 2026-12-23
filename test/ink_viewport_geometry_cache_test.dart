import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/paper_appearance.dart';

import 'ink_pencil_viewport_work_test.dart' show stroke, render;

const window = Rect.fromLTWH(228, 85, 123, 3.5);

void record(NoteObject object, InkRenderCache cache, {String page = 'p'}) {
  final recorder = PictureRecorder();
  try {
    paintInk(
      Canvas(recorder)..clipRect(window),
      object,
      viewport: window,
      geometryCache: cache,
      pageId: page,
    );
  } finally {
    recorder.endRecording().dispose();
  }
}

Future<void> prepare(NoteObject object, InkRenderCache cache) async {
  final recorder = PictureRecorder();
  try {
    await paintInkCooperatively(
      Canvas(recorder)..clipRect(window),
      object,
      viewport: window,
      geometryCache: cache,
      pageId: 'p',
      workBudget: Duration.zero,
    );
  } finally {
    recorder.endRecording().dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final shared in [false, true]) {
    test(
      'dark-paper display adaptation admits and reuses geometry shared=$shared',
      () async {
        final cache = InkRenderCache();
        final raw = stroke(10, 1);
        final display = paperAppearanceObject(
          raw,
          const PageBackground(theme: PaperTheme.dark),
        );
        expect(display.color, isNot(raw.color));
        cache.retainPages({'p'});
        cache.retainPage('p', [raw]);
        const view = Rect.fromLTWH(197.5, 41.25, 112, 84);
        final expected = await render(display, view, local: true);
        expect(
          await render(
            display,
            view,
            local: true,
            geometryCache: cache,
            pageId: 'p',
            shareGeometry: shared,
          ),
          orderedEquals(expected),
        );
        expect(cache.geometryEntryCount, 1);
        cache.retainPage('p', [raw]);
        expect(
          await render(
            display,
            view,
            local: true,
            cooperative: true,
            geometryCache: cache,
            pageId: 'p',
            shareGeometry: shared,
          ),
          orderedEquals(expected),
        );
        final recolored = display.copyWith(color: 0xffb83355, opacity: .35);
        expect(
          await render(
            recolored,
            view,
            local: true,
            geometryCache: cache,
            pageId: 'p',
            shareGeometry: shared,
          ),
          orderedEquals(await render(recolored, view, local: true)),
        );
        expect(cache.geometryEntryCount, 1);
        expect(cache.geometryHits, 2);
        cache.dispose();
      },
    );
  }

  test(
    'historical pencil and wash geometry preserve their local pixels',
    () async {
      const view = Rect.fromLTWH(197.5, 41.25, 112, 84);
      for (final (brush, version) in [
        (BrushKind.pencil, 2),
        (BrushKind.brush, 2),
        (BrushKind.brush, 10),
        (BrushKind.highlighter, 10),
      ]) {
        final object = stroke(
          version,
          1,
        ).copyWith(brush: brush, tiltShading: true);
        final expected = await render(object, view);
        final cache = InkRenderCache();
        expect(
          await render(object, view, local: true, geometryCache: cache),
          orderedEquals(expected),
          reason: '$brush/$version first',
        );
        expect(
          await render(
            object,
            view,
            local: true,
            geometryCache: cache,
            cooperative: true,
          ),
          orderedEquals(expected),
          reason: '$brush/$version cached',
        );
        cache.dispose();
      }
    },
  );

  test(
    'viewport geometry reuses immutable samples and obeys its lifecycle',
    () {
      final cache = InkRenderCache(capacity: 2);
      final a = stroke(10, 1);
      record(a, cache);
      expect(cache.geometryEntryCount, 1);
      expect(cache.geometryPointCount, a.points.length);
      record(a.copyWith(position: const Offset(10, 20), rotation: .5), cache);
      expect(cache.geometryHits, 1);
      record(a.copyWith(strokeWidth: 9), cache);
      expect(cache.geometryMisses, 2);
      expect(cache.geometryEntryCount, 1);
      final replacement = a.copyWith(points: List.of(a.points));
      record(replacement, cache);
      expect(cache.geometryMisses, 3);
      record(a.copyWith(id: 'second'), cache);
      record(a.copyWith(id: 'overflow'), cache);
      expect(cache.geometryEntryCount, 2);
      expect(
        cache.entryCount,
        0,
        reason: 'local material is never a complete picture',
      );
      cache.retainPage('p', [replacement]);
      expect(cache.geometryEntryCount, 1);
      cache.retainPages({'other'});
      expect(cache.geometryEntryCount, 0);
      expect(cache.geometryPointCount, 0);
      cache.retainPages({'p'});
      record(a, cache);
      cache.clear();
      expect(cache.geometryEntryCount, 0);
      expect(cache.geometryPointCount, 0);
      cache.dispose();
      record(a, cache);
      expect(cache.geometryEntryCount, 0);
    },
  );

  test(
    'ordinary frame retention does not cancel in-flight geometry admission',
    () async {
      final cache = InkRenderCache();
      final object = stroke(10, 1);
      cache.retainPages({'p'});
      cache.retainPage('p', [object]);
      final pending = prepare(object, cache);
      cache.retainPages({'p'});
      cache.retainPage('p', [object.copyWith(position: const Offset(10, 20))]);
      await pending;
      expect(cache.geometryEntryCount, 1);
      cache.dispose();
    },
  );

  test(
    'clear, closed pages and removed sources reject late geometry',
    () async {
      for (final action in ['clear', 'dispose', 'page', 'source']) {
        final cache = InkRenderCache();
        final object = stroke(10, 1);
        cache.retainPages({'p'});
        cache.retainPage('p', [object]);
        final pending = prepare(object, cache);
        switch (action) {
          case 'clear':
            cache.clear();
          case 'dispose':
            cache.dispose();
          case 'page':
            cache.retainPages({});
          case 'source':
            cache.retainPage('p', []);
        }
        await pending;
        expect(cache.geometryEntryCount, 0, reason: action);
        cache.dispose();
      }
    },
  );

  test('geometry point budget refuses oversized immutable sources', () {
    final cache = InkRenderCache();
    final object = stroke(10, 1).copyWith(
      points: List.filled(250001, const InkPoint(35, 48, pressure: .7)),
    );
    record(object, cache);
    expect(cache.geometryEntryCount, 0);
    expect(cache.geometryPointCount, 0);
    cache.dispose();
  });

  test(
    'repeated narrow pencil preparation does not rebuild the full silhouette',
    () {
      final object = createInkStroke([
        for (var j = 0; j < 500; j++)
          InkPoint(
            j * 1.45,
            math.sin(j * .06) * 18 + j * .2,
            pressure: .65,
            tilt: 1.2,
            orientation: .5,
            time: j * .01,
          ),
      ], const BrushPreset(kind: BrushKind.pencil, width: 6, inkVersion: 10));
      final cache = InkRenderCache();
      final watch = Stopwatch()..start();
      record(object, cache);
      final first = watch.elapsedMicroseconds;
      final hits = <int>[];
      for (var i = 0; i < 5; i++) {
        watch.reset();
        record(object, cache);
        hits.add(watch.elapsedMicroseconds);
      }
      expect(cache.geometryMisses, 1);
      expect(cache.geometryHits, 5);
      Directory('artifacts/reports/verification/pencil-refinement')
          .createSync(recursive: true);
      File('artifacts/reports/verification/pencil-refinement/geometry-reuse-work.json')
          .writeAsStringSync(
            jsonEncode({
              'points': 500,
              'firstMicros': first,
              'hitMicros': hits,
              'geometryPoints': cache.geometryPointCount,
            }),
          );
      cache.dispose();
    },
  );
}
