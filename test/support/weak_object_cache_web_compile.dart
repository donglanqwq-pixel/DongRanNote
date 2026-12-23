// Standalone compile probe only; never a published application entry point.
import 'dart:convert';
import 'dart:typed_data';

import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/store_contract.dart';
import 'package:lightweight_notes/experiments/incremental_object_store.dart';
import 'package:lightweight_notes/experiments/weak_identity_support.dart';

class _SingleOwnerFixture implements SnapshotKeyValueStore {
  final Map<String, Uint8List> records = {};
  @override
  Future<Uint8List?> read(String key) async => records[key];
  @override
  Future<List<String>> keys() async => records.keys.toList();
  @override
  Future<void> commit(
    Map<String, Uint8List> writes, {
    Set<String> deletes = const {},
  }) async {
    for (final key in deletes) {
      records.remove(key);
    }
    records.addAll(writes);
  }

  @override
  Future<void> close() async {}
}

Future<void> main() async {
  final backing = _SingleOwnerFixture();
  await backing.commit({
    'catalog': Uint8List.fromList(utf8.encode('{"version":1}')),
  });
  final store = await IncrementalObjectStore.open(
    backing,
    enableExperimentalWrites: true,
  );
  final page = NotePage(
    id: 'synthetic',
    objects: [
      NoteObject(id: 'text', type: ObjectType.text, text: 'compile fixture'),
    ],
  );
  await store.commitPages({'page/probe/synthetic': page});
  await store.commitPages({'page/probe/synthetic': page});
  if (weakIdentityCacheSupported && store.lastEncodedObjects != 0) {
    throw StateError('Live weak identity miss');
  }
  if (!weakIdentityCacheSupported &&
      (store.lastEncodedObjects != 1 ||
          store.cacheEntryCount != 0 ||
          store.cacheByteCount != 0 ||
          store.lastWrittenObjectRecords != 0)) {
    throw StateError(
      'Unsupported weak cache must re-encode without retaining entries',
    );
  }
  print('weak identity compile fixture: ${store.cacheEntryCount}');
  await store.close();
}
