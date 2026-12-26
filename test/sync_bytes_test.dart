import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/data/sync_bytes.dart';

Uint8List _view(int length, int offset) {
  final backing = Uint8List(length + offset + 9)
    ..fillRange(0, length + offset + 9, 0xa5);
  final view = Uint8List.sublistView(backing, offset, offset + length);
  for (var index = 0; index < length; index++) {
    view[index] = (index * 37 + (index >> 8)) & 0xff;
  }
  return view;
}

void main() {
  group('sameSyncBytes', () {
    test('accepts empty lists and the same instance', () async {
      expect(await sameSyncBytes(Uint8List(0), Uint8List(0)), isTrue);
      final bytes = _view(33, 3);
      expect(await sameSyncBytes(bytes, bytes), isTrue);
    });

    test(
      'compares every short tail in unaligned nonzero-offset views',
      () async {
        for (final length in [for (var n = 0; n <= 17; n++) n, 31, 32, 33]) {
          for (final offsets in [(1, 3), (3, 8), (8, 5)]) {
            final a = _view(length, offsets.$1);
            final b = _view(length, offsets.$2);
            // Different bytes outside the views must not participate.
            b.buffer.asUint8List()[0] = 0x5a;
            expect(
              await sameSyncBytes(a, b),
              isTrue,
              reason: 'length=$length offsets=$offsets',
            );
            for (var index = 0; index < length; index++) {
              b[index] ^= 1;
              expect(
                await sameSyncBytes(a, b),
                isFalse,
                reason: 'length=$length offsets=$offsets mismatch=$index',
              );
              b[index] ^= 1;
            }
          }
        }
      },
    );

    test('rejects different lengths even when the prefix matches', () async {
      final a = _view(33, 1);
      final shorter = Uint8List.sublistView(a, 0, 32);
      expect(await sameSyncBytes(a, shorter), isFalse);
      expect(await sameSyncBytes(shorter, a), isFalse);
      expect(await sameSyncBytes(Uint8List(0), Uint8List(1)), isFalse);
    });

    test(
      'checks both sides of 256 KiB boundaries and the final tail',
      () async {
        const chunk = 256 * 1024;
        final a = _view(2 * chunk + 17, 1);
        final b = _view(a.length, 5);
        expect(await sameSyncBytes(a, b), isTrue);
        for (final index in [
          0,
          chunk - 1,
          chunk,
          chunk + 1,
          2 * chunk - 1,
          2 * chunk,
          2 * chunk + 1,
          a.length - 2,
          a.length - 1,
        ]) {
          b[index] ^= 0x80;
          expect(await sameSyncBytes(a, b), isFalse, reason: 'mismatch=$index');
          b[index] ^= 0x80;
        }
        expect(await sameSyncBytes(a, b), isTrue);
      },
    );

    test('lets a queued event run during a long equal comparison', () async {
      final a = Uint8List(32 * 1024 * 1024);
      final b = Uint8List(a.length);
      var eventRan = false;
      final event = Timer(Duration.zero, () => eventRan = true);
      try {
        expect(await sameSyncBytes(a, b), isTrue);
        expect(
          eventRan,
          isTrue,
          reason: 'The comparison must yield to events before completing.',
        );
      } finally {
        event.cancel();
      }
    });
  });
}
