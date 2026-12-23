import 'package:idb_shim/idb_browser.dart';

import '../data/indexed_db_key_value_store.dart';
import '../data/store_contract.dart';
import '../data/page_block_store.dart';
import '../data/note_snapshots.dart';
export '../data/indexed_db_key_value_store.dart';

Future<KeyValueStore> openPlatformStore() async {
  final database = await idbFactoryBrowser.open(
    'lightweight_notes_v1',
    version: 1,
    onUpgradeNeeded: (event) {
      if (!event.database.objectStoreNames.contains('records')) {
        event.database.createObjectStore('records');
      }
    },
  );
  return PageBlockStore.open(
    IndexedDbKeyValueStore(database),
    snapshots: AutomaticSnapshotPolicy.standard,
    idleTrashReclamation: true,
  );
}
