import '../data/key_value_store.dart';
import '../data/page_block_store.dart';
import '../data/note_snapshots.dart';

Future<KeyValueStore> openPlatformStore() => PageBlockStore.open(
  MemoryKeyValueStore(),
  snapshots: AutomaticSnapshotPolicy.standard,
);
