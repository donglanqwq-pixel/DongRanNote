import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/data/derived_cache.dart';

void derivedCacheCases(Future<DerivedCache> Function(String name) create) {
  test('persists, replaces versions, isolates libraries and prunes', () async {
    final first = await create('one');
    final peer = await create('one');
    final other = await create('two');
    final input = Uint8List.fromList([1, 2, 3]);
    await first.put('page/a', 'v1', input);
    input[0] = 9;
    expect(await peer.containsVersion('page/a', 'v1'), isTrue);
    expect(await peer.get('page/a', 'v1'), [1, 2, 3]);
    expect(await other.get('page/a', 'v1'), isNull);
    await peer.put('page/a', 'v2', Uint8List.fromList([4]));
    expect(await first.get('page/a', 'v1'), isNull);
    expect(await first.get('page/a', 'v2'), [4]);
    await first.put('backup/a', 'v2', Uint8List.fromList([5]));
    await first.retainKeys({'backup/a'});
    expect(await peer.get('page/a', 'v2'), isNull);
    await first.close();
    final reopened = await create('one');
    expect(await reopened.get('backup/a', 'v2'), [5]);
    await reopened.remove('backup/a');
    expect(await peer.containsVersion('backup/a', 'v2'), isFalse);
    await peer.close();
    await other.close();
    await reopened.close();
  });

  test(
    'concurrent instances serialize replacement and eviction under 128 MiB',
    () async {
      final a = await create('cap');
      final b = await create('cap');
      final bytes = Uint8List(derivedCacheMaxEntryBytes - 64 * 1024);
      bytes[0] = 7;
      await Future.wait([
        a.put('a', 'v', bytes),
        b.put('b', 'v', bytes),
        a.put('c', 'v', bytes),
        b.put('d', 'v', bytes),
        a.put('e', 'v', bytes),
      ]);
      var present = 0;
      for (final key in ['a', 'b', 'c', 'd', 'e']) {
        if (await a.containsVersion(key, 'v')) present++;
      }
      expect(present, 4); // Five near-limit entries require eviction.
      await a.put('oversized', 'v', Uint8List(derivedCacheMaxEntryBytes + 1));
      expect(await b.containsVersion('oversized', 'v'), isFalse);
      await a.close();
      await a.put('late', 'v', Uint8List(1));
      expect(await a.get('a', 'v'), isNull);
      expect(await b.containsVersion('late', 'v'), isFalse);
      await b.close();
    },
  );
}
