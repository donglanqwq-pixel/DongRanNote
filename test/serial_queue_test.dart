import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/serial_queue.dart';

void main() {
  test(
    'a failed job reports its error without dropping the next job',
    () async {
      final work = SerialQueue();
      final release = Completer<void>();
      final first = work.run(() async {
        await release.future;
        throw StateError('write failed');
      });
      final error = expectLater(first, throwsStateError);
      final second = work.run(() async {
        expect(release.isCompleted, isTrue);
        expect(work.busy, isTrue);
        return 42;
      });
      expect(work.busy, isTrue);
      release.complete();
      await error;
      expect(await second, 42);
      expect(work.busy, isFalse);
    },
  );

  test(
    'same directory waits across handles, another directory proceeds',
    () async {
      final writes = DirectoryQueue();
      final release = Completer<void>();
      final first = writes.run('library', () => release.future);
      final second = writes.run('library', () async => release.isCompleted);
      final fence = writes.pending('library');
      expect(fence, isNotNull);
      await writes.run('cache', () async {});
      expect(writes.pending('cache'), isNull);
      expect(writes.pending('library'), same(fence));
      release.complete();
      await first;
      expect(await second, isTrue);
      await fence;
      expect(writes.pending('library'), isNull);
    },
  );
}
