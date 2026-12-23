import 'package:idb_shim/idb.dart';

Future<void> idbTransactionDone(Transaction tx) async {
  await tx.completed;
}

