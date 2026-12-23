import 'dart:typed_data';

import '../core/models.dart';
import 'store_contract.dart';

/// Typed-page capability used by incremental stores, avoiding whole-page JSON.
/// The complete pages/records/deletes batch must publish atomically. An error
/// must not advance visible repository state. Implementations own validation.
abstract interface class PageModelStore implements KeyValueStore {
  Future<void> commitPages(
    Map<String, NotePage> pages, {
    Map<String, Uint8List> records = const {},
    Set<String> deletes = const {},
  });
}

/// Reads retain immutable model identity so an unchanged object need not be
/// encoded again after opening a persisted notebook.
abstract interface class PageModelReader {
  Future<NotePage?> readPage(String key);
}

/// Verify that a multi-record initial read still belongs to its catalog root.
/// A changed root is a conflict, never permission to publish mixed generations.
abstract interface class StoreReadValidation {
  Future<void> validateRead();
}

/// Reads visibility without materializing ink objects or samples.
abstract interface class PageVisibilityReader {
  Future<bool?> readPageAutomaticBlank(String key);
}
