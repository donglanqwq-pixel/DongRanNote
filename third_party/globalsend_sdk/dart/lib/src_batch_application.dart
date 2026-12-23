part of 'globalsend_native.dart';

/// Full committed identity, including the receiving provider's context.
final class NativeBatchApplicationKey {
  NativeBatchApplicationKey({
    required this.applicationId,
    required this.spaceId,
    required this.replicaId,
    required this.businessEpoch,
    required this.sourceReplicaId,
    required this.batchId,
    required Uint8List contentDigest,
  }) : contentDigest = Uint8List.fromList(contentDigest).asUnmodifiableView() {
    if (contentDigest.length != 32)
      throw ArgumentError('Expected 32-byte digest');
  }
  final String applicationId,
      spaceId,
      replicaId,
      businessEpoch,
      sourceReplicaId,
      batchId;
  final Uint8List contentDigest;

  bool matches(NativeBatchApplicationKey other) =>
      applicationId == other.applicationId &&
      spaceId == other.spaceId &&
      replicaId == other.replicaId &&
      businessEpoch == other.businessEpoch &&
      sourceReplicaId == other.sourceReplicaId &&
      batchId == other.batchId &&
      contentDigest.everyIndexedEquals(other.contentDigest);
}

extension on Uint8List {
  bool everyIndexedEquals(Uint8List other) {
    if (length != other.length) return false;
    for (var i = 0; i < length; i++) {
      if (this[i] != other[i]) return false;
    }
    return true;
  }
}

final class NativeBatchBusinessReceipt {
  NativeBatchBusinessReceipt({required this.key, required Uint8List receipt})
    : receipt = Uint8List.fromList(receipt).asUnmodifiableView();
  final NativeBatchApplicationKey key;
  final Uint8List receipt;
}

typedef NativeBatchReceivedAttachment = ({
  String attachmentId,
  String sha256,
  int byteLength,
});

/// Implement on the business repository's existing serialized executor.
/// lookup returns its original stored key and receipt; null means proven absence.
/// applyOnce atomically checks epoch, edits content and records that full key
/// and receipt. A failed or uncertain read must throw, not return null.
abstract interface class NativeBatchBusinessReplica {
  Future<String> currentEpoch();
  Future<NativeBatchBusinessReceipt?> lookup(
    NativeBatchApplicationKey expected,
  );
  Future<void> applyOnce(NativeBatchApplication application);
}

final class _BatchApplicationKey extends Struct {
  @UintPtr()
  external int structSize;
  external _IdentityView applicationId;
  external _IdentityView spaceId;
  external _IdentityView replicaId;
  external _IdentityView businessEpoch;
  external _IdentityView sourceReplicaId;
  external _IdentityView batchId;
  @Array(32)
  external Array<Uint8> contentDigest;
}

final class _BatchApplicationInfo extends Struct {
  @UintPtr()
  external int structSize;
  external _BatchApplicationKey key;
  @Uint64()
  external int payloadBytes;
  @UintPtr()
  external int attachmentCount;
  @Int32()
  external int alreadyConfirmed;
}

final class _BatchReceivedAttachment extends Struct {
  @UintPtr()
  external int structSize;
  external _IdentityView attachmentId;
  external _IdentityView sha256;
  @Uint64()
  external int byteLength;
}

typedef _BatchAttachmentSink = Int32 Function(
  Pointer<Void>,
  Pointer<Uint8>,
  UintPtr,
);

final class _BatchApplicationApi {
  _BatchApplicationApi(DynamicLibrary library)
    : library = library,
      prepare = library
          .lookupFunction<
            Int32 Function(
              Uint64,
              _IdentityView,
              _IdentityView,
              _IdentityView,
              Pointer<Uint64>,
              Pointer<_BatchApplicationInfo>,
            ),
            int Function(
              int,
              _IdentityView,
              _IdentityView,
              _IdentityView,
              Pointer<Uint64>,
              Pointer<_BatchApplicationInfo>,
            )
          >('gs_batch_prepare_application'),
      release = library
          .lookupFunction<Int32 Function(Uint64), int Function(int)>(
            'gs_batch_application_release',
          ),
      read = library
          .lookupFunction<
            Int32 Function(
              Uint64,
              Uint64,
              Pointer<Uint8>,
              UintPtr,
              Pointer<UintPtr>,
            ),
            int Function(int, int, Pointer<Uint8>, int, Pointer<UintPtr>)
          >('gs_batch_application_read_payload'),
      attachment = library
          .lookupFunction<
            Int32 Function(Uint64, UintPtr, Pointer<_BatchReceivedAttachment>),
            int Function(int, int, Pointer<_BatchReceivedAttachment>)
          >('gs_batch_application_attachment'),
      copy = library
          .lookupFunction<
            Int32 Function(
              Uint64,
              UintPtr,
              Pointer<Void>,
              Pointer<NativeFunction<_BatchAttachmentSink>>,
            ),
            int Function(
              int,
              int,
              Pointer<Void>,
              Pointer<NativeFunction<_BatchAttachmentSink>>,
            )
          >('gs_batch_application_copy_attachment'),
      confirm = library
          .lookupFunction<
            Int32 Function(
              Uint64,
              Pointer<_BatchApplicationKey>,
              _IdentityView,
            ),
            int Function(int, Pointer<_BatchApplicationKey>, _IdentityView)
          >('gs_batch_confirm_application');
  final DynamicLibrary library;
  final int Function(
    int,
    _IdentityView,
    _IdentityView,
    _IdentityView,
    Pointer<Uint64>,
    Pointer<_BatchApplicationInfo>,
  )
  prepare;
  final int Function(int) release;
  final int Function(int, int, Pointer<Uint8>, int, Pointer<UintPtr>) read;
  final int Function(int, int, Pointer<_BatchReceivedAttachment>) attachment;
  final int Function(
    int,
    int,
    Pointer<Void>,
    Pointer<NativeFunction<_BatchAttachmentSink>>,
  )
  copy;
  final int Function(int, Pointer<_BatchApplicationKey>, _IdentityView) confirm;
}

extension GlobalSendProviderApplyOperations on GlobalSendNative {
  bool get supportsProviderApply =>
      abiVersion >= 0x00010012 && (featureBits & 524288) != 0;
}

extension NativeBatchApplicationOperations on NativeBatchStore {
  /// Call only after checking current space write authorization. No async FFI
  /// callback is involved. Hold the returned view through business completion.
  NativeBatchApplication? prepareApplication({
    required String sourceReplicaId,
    required String batchId,
    required String businessEpoch,
  }) {
    _requireLive();
    if (!_supportsApply) throw const GlobalSendNativeException(4);
    final api = _BatchApplicationApi(_api.library);
    return using((arena) {
      final handle = arena<Uint64>();
      final info = arena<_BatchApplicationInfo>();
      info.ref.structSize = sizeOf<_BatchApplicationInfo>();
      final status = api.prepare(
        _handle,
        _batchText(sourceReplicaId, arena),
        _batchText(batchId, arena),
        _batchText(businessEpoch, arena),
        handle,
        info,
      );
      if (status == NativeCallStatus.noContent.index) return null;
      _textCheck(status);
      try {
        final value = info.ref;
        final key = value.key;
        if (value.alreadyConfirmed != 0 && value.alreadyConfirmed != 1) {
          throw StateError('Invalid native application confirmation state');
        }
        return NativeBatchApplication._(
          api,
          handle.value,
          NativeBatchApplicationKey(
            applicationId: _folderString(key.applicationId),
            spaceId: _folderString(key.spaceId),
            replicaId: _folderString(key.replicaId),
            businessEpoch: _folderString(key.businessEpoch),
            sourceReplicaId: _folderString(key.sourceReplicaId),
            batchId: _folderString(key.batchId),
            contentDigest: Uint8List.fromList([
              for (var i = 0; i < 32; i++) key.contentDigest[i],
            ]),
          ),
          value.payloadBytes,
          value.attachmentCount,
          value.alreadyConfirmed == 1,
        );
      } catch (_) {
        api.release(handle.value);
        rethrow;
      }
    });
  }

  /// Run this whole sequence under the host's existing write executor, including
  /// edits/restores. Re-reads committed business facts after applyOnce; it never
  /// manufactures a credential from the expected key or callback return value.
  Future<NativeBatchBusinessReceipt?> applyReceivedBatch({
    required String sourceReplicaId,
    required String batchId,
    required NativeBatchBusinessReplica business,
  }) async {
    _requireLive();
    final epoch = await business.currentEpoch();
    final application = prepareApplication(
      sourceReplicaId: sourceReplicaId,
      batchId: batchId,
      businessEpoch: epoch,
    );
    if (application == null) return null;
    try {
      var actual = await business.lookup(application.key);
      if (actual == null) {
        if (application.alreadyConfirmed) {
          throw const GlobalSendNativeException(20);
        }
        await business.applyOnce(application);
        actual = await business.lookup(application.key);
      }
      if (actual == null ||
          !application.key.matches(actual.key) ||
          actual.receipt.isEmpty ||
          await business.currentEpoch() != epoch) {
        throw const GlobalSendNativeException(20);
      }
      application.confirm(actual);
      return actual;
    } finally {
      application.release();
    }
  }
}

/// Immutable received content view. Explicitly release on the owning isolate.
final class NativeBatchApplication {
  NativeBatchApplication._(
    this._api,
    this._handle,
    this.key,
    this.payloadBytes,
    this.attachmentCount,
    this.alreadyConfirmed,
  );
  final _BatchApplicationApi _api;
  final int _handle;
  final NativeBatchApplicationKey key;
  final int payloadBytes, attachmentCount;
  final bool alreadyConfirmed;
  bool _released = false;
  void _requireLive() {
    if (_released) throw StateError('Batch application is released');
  }

  /// Bounded opaque read; empty bytes mark EOF. Never loads the whole payload.
  Uint8List readPayload({required int offset, int capacity = 65536}) {
    _requireLive();
    _unsigned(offset, 'offset');
    RangeError.checkValueInInterval(capacity, 1, 65536, 'capacity');
    return using((arena) {
      final buffer = arena<Uint8>(capacity);
      final written = arena<UintPtr>();
      _textCheck(_api.read(_handle, offset, buffer, capacity, written));
      if (written.value > capacity)
        throw StateError('Invalid native read length');
      return Uint8List.fromList(buffer.asTypedList(written.value));
    });
  }

  NativeBatchReceivedAttachment? attachment(int index) {
    _requireLive();
    _unsigned(index, 'index');
    return using((arena) {
      final output = arena<_BatchReceivedAttachment>();
      output.ref.structSize = sizeOf<_BatchReceivedAttachment>();
      final status = _api.attachment(_handle, index, output);
      if (status == NativeCallStatus.noContent.index) return null;
      _textCheck(status);
      final value = output.ref;
      return (
        attachmentId: _folderString(value.attachmentId),
        sha256: _folderString(value.sha256),
        byteLength: value.byteLength,
      );
    });
  }

  /// Synchronous speculative stream on the host worker. Write a private temporary
  /// destination; publish only after this returns successfully. Callback errors
  /// retain their Dart identity and stop the native stream. False cancels it.
  void copyAttachment(int index, {required bool Function(Uint8List) onChunk}) {
    _requireLive();
    _unsigned(index, 'index');
    Object? failure;
    StackTrace? failureStack;
    final callback = NativeCallable<_BatchAttachmentSink>.isolateLocal((
      Pointer<Void> _,
      Pointer<Uint8> bytes,
      int length,
    ) {
      try {
        return onChunk(Uint8List.fromList(bytes.asTypedList(length))) ? 0 : 15;
      } catch (error, stack) {
        failure = error;
        failureStack = stack;
        return 3;
      }
    }, exceptionalReturn: 3);
    try {
      final status = _api.copy(
        _handle,
        index,
        nullptr,
        callback.nativeFunction,
      );
      if (failure != null) Error.throwWithStackTrace(failure!, failureStack!);
      _textCheck(status);
    } finally {
      callback.close();
    }
  }

  /// Pass the business store's original committed key and nonempty receipt.
  void confirm(NativeBatchBusinessReceipt actual) {
    _requireLive();
    using((arena) {
      _textCheck(
        _api.confirm(
          _handle,
          _batchApplicationKeyView(actual.key, arena),
          _identityBytes(actual.receipt, arena),
        ),
      );
    });
  }

  void release() {
    if (_released) return;
    _textCheck(_api.release(_handle));
    _released = true;
  }
}

Pointer<_BatchApplicationKey> _batchApplicationKeyView(
  NativeBatchApplicationKey key,
  Arena arena,
) {
  final output = arena<_BatchApplicationKey>();
  final value = output.ref;
  value.structSize = sizeOf<_BatchApplicationKey>();
  value.applicationId = _batchText(key.applicationId, arena);
  value.spaceId = _batchText(key.spaceId, arena);
  value.replicaId = _batchText(key.replicaId, arena);
  value.businessEpoch = _batchText(key.businessEpoch, arena);
  value.sourceReplicaId = _batchText(key.sourceReplicaId, arena);
  value.batchId = _batchText(key.batchId, arena);
  for (var i = 0; i < 32; i++) {
    value.contentDigest[i] = key.contentDigest[i];
  }
  return output;
}
