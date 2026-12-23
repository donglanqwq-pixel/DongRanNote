@TestOn('browser')
library;

import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_models.dart';
import 'package:lightweight_notes/data/page_blocks.dart';

// Explicit browser diagnostic, not part of the default test discovery.
void main() {
  test('attribute cold page encode time on an object-heavy page', () async {
    const codec = PageBlockCodec();
    final page = NotePage(
      id: 'cold',
      objects: [
        for (var i = 0; i < 4500; i++)
          NoteObject(
            id: 's$i',
            type: ObjectType.shape,
            position: Offset(i / 19, i % 690.0),
            width: 3.0 + (i % 24),
          ),
      ],
    );
    const repetitions = 3;
    final baseline = codec.encode(page);
    final watch = Stopwatch();
    int measure(void Function() work) {
      watch
        ..reset()
        ..start();
      for (var n = 0; n < repetitions; n++) {
        work();
      }
      watch.stop();
      return watch.elapsedMicroseconds;
    }

    final bodies = baseline.records.values.toList();
    final syncUs = measure(() => codec.encode(page));
    final jsonUs = measure(() {
      final json = <Uint8List>[
        for (final o in page.objects)
          encodeJson({
            'object': o.copyWith(points: const []).toJson()..remove('points'),
            'points': const [],
            'pointCount': 0,
          }),
      ];
      expect(json[0], orderedEquals(bodies[0]));
    });
    final digestUs = measure(() {
      final digests = [
        for (final body in bodies) crypto.sha256.convert(body).toString(),
      ];
      expect(baseline.records.keys.first, endsWith(digests.first));
    });
    watch
      ..reset()
      ..start();
    for (var n = 0; n < repetitions; n++) {
      final next = await codec.encodeCooperatively(page);
      expect(next.records.length, bodies.length);
    }
    watch.stop();
    print(
      'PAGE PROFILE runs=$repetitions objects=${bodies.length} '
      'sync=${syncUs}us coop=${watch.elapsedMicroseconds}us '
      'metadataAndJson=${jsonUs}us digest=${digestUs}us',
    );
  }, timeout: const Timeout(Duration(minutes: 3)));
}
