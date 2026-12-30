import 'dart:convert';
import 'dart:ffi';

import 'package:ffi/ffi.dart';

import 'globalsend_native.dart' show NativeCallStatus;

/// Native persistence failure, retaining the SDK status and local diagnostic.
final class ObjectBaselineException implements Exception {
  const ObjectBaselineException(this.status, this.message);
  final int status;
  final String message;
  NativeCallStatus? get callStatus =>
      status >= 0 && status < NativeCallStatus.values.length
      ? NativeCallStatus.values[status]
      : null;
  @override
  String toString() =>
      'Object baseline ${callStatus?.name ?? status}: $message';
}

typedef _OpenC = Int32 Function(
  Pointer<Utf8>, Pointer<Utf8>, Pointer<Pointer<Void>>,
);
typedef _OpenD = int Function(
  Pointer<Utf8>, Pointer<Utf8>, Pointer<Pointer<Void>>,
);
typedef _LoadC = Int32 Function(
  Pointer<Void>, Pointer<Pointer<Utf8>>, Pointer<Size>,
);
typedef _LoadD = int Function(
  Pointer<Void>, Pointer<Pointer<Utf8>>, Pointer<Size>,
);
typedef _CommitC = Int32 Function(Pointer<Void>, Pointer<Utf8>, Size);
typedef _CommitD = int Function(Pointer<Void>, Pointer<Utf8>, int);
typedef _FreeC = Void Function(Pointer<Utf8>);
typedef _FreeD = void Function(Pointer<Utf8>);
typedef _CloseC = Void Function(Pointer<Void>);
typedef _CloseD = void Function(Pointer<Void>);
typedef _ErrorC = Pointer<Utf8> Function();
typedef _ErrorD = Pointer<Utf8> Function();

/// A dedicated, scope-bound SDK SQLite file for one authenticated pair.
///
/// Stores only shared object versions, one pending metadata transaction and
/// the most recent real application receipt. The caller supplies a safe file
/// path, creates its parent directory, and serializes pair-level operations.
/// No credentials, body bytes, outbox or network activity live in this store.
final class ObjectBaselineStore {
  ObjectBaselineStore(
    DynamicLibrary library,
    String databasePath,
    String scope,
  ) : _open = library.lookupFunction<_OpenC, _OpenD>(
        'gs_object_baseline_open',
      ),
      _load = library.lookupFunction<_LoadC, _LoadD>(
        'gs_object_baseline_load',
      ),
      _commit = library.lookupFunction<_CommitC, _CommitD>(
        'gs_object_baseline_commit',
      ),
      _free = library.lookupFunction<_FreeC, _FreeD>(
        'gs_object_baseline_free_json',
      ),
      _close = library.lookupFunction<_CloseC, _CloseD>(
        'gs_object_baseline_close',
      ),
      _error = library.lookupFunction<_ErrorC, _ErrorD>(
        'gs_object_baseline_error',
      ) {
    if (databasePath.isEmpty ||
        scope.isEmpty ||
        databasePath.contains('\u0000') ||
        scope.contains('\u0000')) {
      throw ArgumentError('A nonempty path and scope without NUL are required');
    }
    final path = databasePath.toNativeUtf8();
    final label = scope.toNativeUtf8();
    final output = calloc<Pointer<Void>>();
    try {
      _check(_open(path, label, output));
      _handle = output.value;
    } finally {
      calloc.free(output);
      malloc.free(label);
      malloc.free(path);
    }
  }

  final _OpenD _open;
  final _LoadD _load;
  final _CommitD _commit;
  final _FreeD _free;
  final _CloseD _close;
  final _ErrorD _error;
  Pointer<Void> _handle = nullptr;

  void _check(int status) {
    if (status != 0) {
      throw ObjectBaselineException(status, _error().toDartString());
    }
  }

  void _requireOpen() {
    if (_handle == nullptr) throw StateError('Object baseline store is closed');
  }

  ({Map<String, String> confirmed, String? pending, String? received}) load() {
    _requireOpen();
    final output = calloc<Pointer<Utf8>>();
    final length = calloc<Size>();
    try {
      _check(_load(_handle, output, length));
      final value = jsonDecode(
        output.value.toDartString(length: length.value),
      ) as Map<String, dynamic>;
      return (
        confirmed: (value['confirmed'] as Map).cast<String, String>(),
        pending: value['pending'] as String?,
        received: value['received'] as String?,
      );
    } finally {
      if (output.value != nullptr) _free(output.value);
      calloc.free(length);
      calloc.free(output);
    }
  }

  /// Atomically update only changed object rows and replace the two bounded
  /// credentials. Null versions delete a common baseline, never business data.
  /// [pending] must be a JSON object containing transaction metadata, no body.
  /// All non-null versions and [received] are 64 lowercase hexadecimal digits.
  void commit(
    Map<String, String?> changes, {
    required String? pending,
    required String? received,
  }) {
    _requireOpen();
    final json = jsonEncode({
      'changes': changes,
      'pending': pending,
      'received': received,
    });
    final bytes = json.toNativeUtf8();
    try {
      _check(_commit(_handle, bytes, bytes.length));
    } finally {
      malloc.free(bytes);
    }
  }

  /// Idempotent. Call after all synchronous users have returned.
  void close() {
    if (_handle == nullptr) return;
    _close(_handle);
    _handle = nullptr;
  }
}
