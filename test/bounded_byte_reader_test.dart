import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/data/bounded_byte_reader.dart';

void main() {
  test('exact stream yields per bounded copy slice', () async {
    var reads = 0, yields = 0, cancels = 0;
    final bytes = await readBoundedBytes(
      expectedLength: 200000,
      maxLength: 200000,
      read: () async => reads++ == 0 ? Uint8List(200000) : null,
      cancel: () async {
        cancels++;
      },
      yieldControl: () async {
        yields++;
      },
    );
    expect(bytes.length, 200000);
    expect(yields, 4);
    expect(cancels, 0);
  });
  test('oversized chunk is cancelled before adding data', () async {
    var cancels = 0;
    await expectLater(
      readBoundedBytes(
        expectedLength: 2,
        maxLength: 10,
        read: () async => Uint8List(3),
        cancel: () async {
          cancels++;
        },
      ),
      throwsFormatException,
    );
    expect(cancels, 1);
  });
  test('short/error streams cancel and return no partial result', () async {
    for (final throwError in [false, true]) {
      var cancels = 0;
      await expectLater(
        readBoundedBytes(
          expectedLength: 2,
          maxLength: 10,
          read: () async {
            if (throwError) throw StateError('broken');
            return null;
          },
          cancel: () async {
            cancels++;
          },
        ),
        throwsA(anything),
      );
      expect(cancels, 1);
    }
  });
  test(
    'invalid cap rejects before reading; no-progress stream terminates',
    () async {
      var reads = 0, cancels = 0;
      await expectLater(
        readBoundedBytes(
          expectedLength: 11,
          maxLength: 10,
          read: () async {
            reads++;
            return null;
          },
          cancel: () async {
            cancels++;
          },
        ),
        throwsFormatException,
      );
      expect(reads, 0);
      expect(cancels, 1);
      await expectLater(
        readBoundedBytes(
          expectedLength: 1,
          maxLength: 10,
          read: () async {
            reads++;
            return Uint8List(0);
          },
          cancel: () async {
            cancels++;
          },
        ),
        throwsFormatException,
      );
      expect(reads, 65);
      expect(cancels, 2);
    },
  );
  test(
    'invalid length survives throwing or hanging cancellation and release',
    () async {
      for (final hang in [false, true]) {
        var reads = 0, releases = 0;
        await expectLater(
          readBoundedBytes(
            expectedLength: 11,
            maxLength: 10,
            read: () async {
              reads++;
              return null;
            },
            cancel: () {
              if (hang) return Completer<void>().future;
              throw StateError('cleanup');
            },
            cancelTimeout: const Duration(milliseconds: 5),
            release: () {
              releases++;
              throw StateError('release');
            },
          ),
          throwsFormatException,
        );
        expect(reads, 0);
        expect(releases, 1);
      }
    },
  );

  test('continuous nonempty tiny chunks cannot exceed chunk budget', () async {
    var reads = 0, cancels = 0;
    await expectLater(
      readBoundedBytes(
        expectedLength: 100,
        maxLength: 100,
        maxChunks: 3,
        read: () async {
          reads++;
          return Uint8List(1);
        },
        cancel: () async {
          cancels++;
        },
        yieldControl: () async {},
      ),
      throwsFormatException,
    );
    expect(reads, 4);
    expect(cancels, 1);
  });

  test('exact chunk budget permits EOF and releases once', () async {
    var reads = 0, releases = 0;
    final result = await readBoundedBytes(
      expectedLength: 3,
      maxLength: 3,
      maxChunks: 3,
      read: () async => reads++ < 3 ? Uint8List(1) : null,
      cancel: () async {
        fail('Unexpected cancel');
      },
      yieldControl: () async {},
      release: () {
        releases++;
        throw StateError('release');
      },
    );
    expect(result.length, 3);
    expect(releases, 1);
  });

  test('total deadline stops slowly progressing nonempty input', () async {
    var cancels = 0;
    await expectLater(
      readBoundedBytes(
        expectedLength: 1000,
        maxLength: 1000,
        totalTimeout: const Duration(milliseconds: 20),
        readTimeout: const Duration(seconds: 1),
        read: () async {
          await Future<void>.delayed(const Duration(milliseconds: 5));
          return Uint8List(1);
        },
        cancel: () async {
          cancels++;
        },
        yieldControl: () async {},
      ),
      throwsA(isA<TimeoutException>()),
    );
    expect(cancels, 1);
  });

  test('total deadline bounds a hanging yield and preserves timeout on cleanup failure', () async {
    var releases = 0;
    await expectLater(
      readBoundedBytes(
        expectedLength: 1,
        maxLength: 1,
        totalTimeout: const Duration(milliseconds: 10),
        read: () async => Uint8List(1),
        yieldControl: () => Completer<void>().future,
        cancel: () async {
          throw StateError('cancel');
        },
        release: () {
          releases++;
          throw StateError('release');
        },
      ),
      throwsA(isA<TimeoutException>()),
    );
    expect(releases, 1);
  });
}
