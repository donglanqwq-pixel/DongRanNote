import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/ink_batch_cache.dart';
import 'package:lightweight_notes/core/models.dart';

void main() {
  test(
    'failed recording releases orphan leaves and later ownership stays valid',
    () {
      final cache = InkBatchCache(chunkSize: 2);
      addTearDown(cache.dispose);
      final objects = [
        for (var i = 0; i < 2; i++)
          NoteObject(
            id: 's$i',
            type: ObjectType.ink,
            points: const [InkPoint(0, 0)],
          ),
      ];
      var calls = 0;
      expect(
        () => cache.prepare('p', objects, (_, _) {
          if (++calls == 2) throw StateError('recording failed');
        }),
        throwsStateError,
      );
      expect(cache.entryCount, 0);
      expect(cache.strokePictureCount, 0);
      cache.prepare('p', objects, (_, _) {});
      expect(cache.strokePictureCount, 2);
      for (var i = 0; i < 3; i++) {
        cache.prepare(
          'p',
          objects,
          (_, _) => fail('warm geometry regenerated'),
        );
        cache.retainPages({'p'});
        expect(cache.strokePictureCount, 2);
      }
      cache.prepare('p', objects.take(1).toList(), (_, _) {});
      expect(cache.strokePictureCount, 1);
      cache.retainPages({});
      expect(cache.strokePictureCount, 0);
      cache.prepare('p', objects, (_, _) {});
      expect(cache.strokePictureCount, 2);
      cache.clear();
      expect(cache.strokePictureCount, 0);
    },
  );
}
