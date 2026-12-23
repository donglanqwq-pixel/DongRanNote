import 'dart:async';
import 'dart:js_interop';

import 'package:idb_shim/idb.dart';
// idb_shim 2.11.3 exposes its browser handle only on the native adapter.
// ignore: implementation_imports
import 'package:idb_shim/src/native_web/native_transaction.dart';
import 'package:web/web.dart' as web;

/// A request error bubbles before IDBTransaction.error is populated. Only
/// complete/abort decides whether the whole batch committed. Request-specific
/// errors are already observed by the caller.
Future<void> idbTransactionDone(Transaction tx) async {
  if (tx is! TransactionNative) {
    await tx.completed;
    return;
  }
  final native = tx.idbTransaction;
  final done = Completer<void>();
  native.oncomplete = ((web.Event _) => done.complete()).toJS;
  native.onabort = ((web.Event _) {
    final error = native.error;
    done.completeError(
      DatabaseError(
        error == null
            ? 'IndexedDB transaction aborted'
            : '${error.name}: ${error.message}',
      ),
    );
  }).toJS;
  await done.future;
}
