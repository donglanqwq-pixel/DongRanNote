import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/data/cooperative_page_encoder.dart';
import 'package:lightweight_notes/data/library_models.dart';

void main() {
  test(
    'cooperative bytes equal original JSON and snapshot survives yields',
    () async {
      final page = NotePage(id: 'p', width: 400, height: 400).copyWith(
        objects: [
          for (var i = 0; i < 20; i++)
            createInkStroke([
              for (var p = 0; p < 200; p++)
                InkPoint(p.toDouble(), i.toDouble()),
            ], const BrushPreset()),
        ],
      );
      final input = [page];
      var yields = 0;
      final encoded = await encodePagesCooperatively(
        input,
        yieldControl: () async {
          yields++;
          input.clear();
          await Future<void>.delayed(Duration.zero);
        },
      );
      expect(yields, greaterThan(0));
      expect(encoded[page.id], encodeJson(page.toJson()));
    },
  );

  test('large-page encoding yields to event queue; diagnostic timing only', () async {
    final page = NotePage(id: 'p', width: 400, height: 400).copyWith(
      objects: [
        for (var i = 0; i < 1000; i++)
          createInkStroke([
            for (var p = 0; p < 100; p++) InkPoint(p.toDouble(), i.toDouble()),
          ], const BrushPreset()),
      ],
    );
    final watch = Stopwatch()..start();
    final expected = encodeJson(page.toJson());
    final syncMicros = watch.elapsedMicroseconds;
    var ticks = 0;
    final timer = Timer.periodic(Duration.zero, (_) => ticks++);
    watch.reset();
    var maxSliceMicros = 0;
    final slice = Stopwatch()..start();
    final result = await encodePagesCooperatively(
      [page],
      yieldControl: () async {
        if (slice.elapsedMicroseconds > maxSliceMicros) {
          maxSliceMicros = slice.elapsedMicroseconds;
        }
        await Future<void>.delayed(Duration.zero);
        slice.reset();
      },
    );
    timer.cancel();
    print(
      'page encode: synchronous=$syncMicros us cooperative=${watch.elapsedMicroseconds} us eventTicks=$ticks maxSlice=$maxSliceMicros us bytes=${expected.length}',
    );
    expect(ticks, greaterThan(1));
    expect(result[page.id], expected);
  });
}
