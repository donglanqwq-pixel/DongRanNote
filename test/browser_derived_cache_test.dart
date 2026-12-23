@TestOn('browser')
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:idb_shim/idb_browser.dart';
import 'package:lightweight_notes/data/derived_cache_indexed_db.dart';

import 'support/derived_cache_cases.dart';

void main() {
  late String prefix;
  final names = <String>{};
  setUp(() {
    prefix = 'derived-test-${DateTime.now().microsecondsSinceEpoch}';
  });
  tearDown(() async {
    for (final name in names) {
      await idbFactoryBrowser.deleteDatabase('$name::derived-cache-v1');
    }
    names.clear();
  });
  derivedCacheCases((name) async {
    final libraryName = '$prefix-$name';
    names.add(libraryName);
    return IndexedDbDerivedCache(idbFactoryBrowser, libraryName);
  });
}
