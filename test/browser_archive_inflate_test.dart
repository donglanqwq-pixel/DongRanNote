@TestOn('browser')
library;

import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/data/archive_inflate_web.dart';
import 'package:web/web.dart' as web;

void main() {
  final data = Uint8List.fromList(List.generate(100000, (i) => i % 251));
  final compressed = Uint8List.fromList(
    (ZipDecoder()
                .decodeBytes(
                  ZipEncoder().encode(
                    Archive()..addFile(ArchiveFile("s", data.length, data)),
                  ),
                )
                .first
                .rawContent
            as ZipFile)
        .getRawContent(),
  );
  final crc = getCrc32(data);
  test(
    'raw inflate respects subviews, CRC and declared output bounds',
    () async {
      final padded = Uint8List(compressed.length + 7)
        ..setRange(4, 4 + compressed.length, compressed);
      final view = Uint8List.sublistView(padded, 4, 4 + compressed.length);
      expect(
        await startArchiveInflate(view, data.length, crc)!,
        orderedEquals(data),
      );
      for (final size in [data.length - 1, data.length + 1, 1024]) {
        await expectLater(
          startArchiveInflate(view, size, crc)!,
          throwsFormatException,
        );
      }
      await expectLater(
        startArchiveInflate(view, data.length, crc ^ 1)!,
        throwsFormatException,
      );
      await expectLater(
        startArchiveInflate(Uint8List.fromList([255]), data.length, crc)!,
        throwsA(anything),
      );
    },
  );
  test('missing browser decoder selects the verified Dart path', () {
    final key = 'DecompressionStream'.toJS;
    final saved = web.window.getProperty<JSAny?>(key);
    try {
      web.window.setProperty(key, null);
      expect(startArchiveInflate(compressed, data.length, crc), isNull);
    } finally {
      web.window.setProperty(key, saved);
    }
  });
}
