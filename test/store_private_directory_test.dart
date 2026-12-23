import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/data/key_value_store.dart';
import 'package:lightweight_notes/data/page_block_store.dart';
import 'package:lightweight_notes/platform/storage_io.dart';

void main() {
  test('page store preserves the opened file provider private root', () async {
    final directory = await (await Directory('build').create(recursive: true))
        .createTemp('store-private-directory-');
    addTearDown(() => directory.delete(recursive: true));
    final backing = await FileKeyValueStore.open(directory);
    final store = await PageBlockStore.open(backing);
    addTearDown(store.close);

    final StorePrivateDirectory provider = backing;
    final StorePrivateDirectory wrapped = store;
    expect(provider.privateDirectoryPath, await directory.resolveSymbolicLinks());
    expect(wrapped.privateDirectoryPath, provider.privateDirectoryPath);
    expect(wrapped.privateDirectoryPath, backing.directory.path);
  });

  test('page store without a private directory reports null', () async {
    final store = await PageBlockStore.open(MemoryKeyValueStore());
    addTearDown(store.close);

    final StorePrivateDirectory provider = store;
    expect(provider.privateDirectoryPath, isNull);
  });
}
