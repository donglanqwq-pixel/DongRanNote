part of 'globalsend_native.dart';

/// A same-process borrow of the original verified page, center, store and round.
/// Send only this value to an isolate, not the owning wrappers or callbacks.
/// Keep every owner and the round alive until the worker returns, including
/// after an error. Do not persist, transfer over IPC, or close borrowed handles.
final class NativeObjectFrameWork {
  const NativeObjectFrameWork._(
    this._image,
    this._center,
    this._page,
    this._store,
    this._round,
    this._group,
    this._space,
  );

  final int _image, _center, _page, _store, _round;
  final String _group, _space;

  /// Handle for AndroidProviderWork's synchronous, same-process JNI send.
  /// Borrow only while the original page, center, store and turn are live.
  /// It is not an owning handle and must not be cached by the worker.
  int get borrowedPageId => _page;
}

extension NativeDirectoryObjectFrameWork on NativeDirectoryPage {
  /// Borrow an existing object round without opening a store or copying trust.
  /// Host lifecycle coordination must drain these borrows before ending the
  /// round, replacing its authorization, or closing any original owner.
  NativeObjectFrameWork createObjectFrameWork({
    required NativeBatchStore store,
    required int round,
  }) {
    _requireLive();
    store._requireLive();
    final core = _center._api.core;
    if (core._library != store._api.library) {
      throw ArgumentError('Center and store must share the native SDK');
    }
    if (service != 'syncBatch') {
      throw ArgumentError('Object exchange requires a syncBatch directory');
    }
    _unsigned(round, 'round');
    if (round == 0) throw const GlobalSendNativeException(1);
    // Android sends from Java with the original platform keys. Its JNI SDK
    // does not export the Windows/Apple network worker entry point.
    if (!Platform.isAndroid ||
        !core._library.providesSymbol('gs_image_edit_turn_bind')) {
      _requireObjectFrameWork(core);
    }
    return NativeObjectFrameWork._(
      core._library.lookup<Void>('gs_sdk_abi_version').address,
      _center._handle,
      _handle,
      store._handle,
      round,
      groupId,
      store._spaceId,
    );
  }
}

extension NativeObjectFrameExecutor on GlobalSendNative {
  /// Run synchronously in a separate network isolate after loading the same
  /// packaged SDK (or GlobalSendNative.linked() for a statically linked host).
  /// Uses the original native send and its authenticated binding/expiry checks.
  /// Known revocations are always read from the original center's native cache;
  /// an optional worker-local callback can only add denials. Errors fail closed.
  /// Return means transport delivery, never a business application receipt.
  void sendListedObjectFrameWork(
    NativeObjectFrameWork work, {
    required String installationId,
    required Uint8List frame,
    required int connectTimeoutMs,
    required int ioTimeoutMs,
    NativeKnownRevoked? knownRevoked,
  }) {
    _requireObjectFrameWork(this);
    if (_library.lookup<Void>('gs_sdk_abi_version').address != work._image) {
      throw ArgumentError('Object work belongs to another loaded SDK image');
    }
    // Isolate-local, non-owning adapters: no open/restore/refresh/close occurs.
    final center = NativeCenterClient._(_CenterApi(this), work._center);
    final store = NativeBatchStore._(
      _BatchApi(_library),
      work._store,
      supportsProviderApply,
      work._space,
    );
    final page = NativeDirectoryPage._(
      center,
      work._page,
      work._group,
      'syncBatch',
    );
    page.sendListedObjectFrame(
      installationId: installationId,
      store: store,
      round: work._round,
      frame: frame,
      connectTimeoutMs: connectTimeoutMs,
      ioTimeoutMs: ioTimeoutMs,
      knownRevoked: (peer) =>
          center.peerDenied(
            work._group,
            peer.deviceId,
            peer.applicationId,
            peer.installationId,
          ) ||
          (knownRevoked?.call(peer) ?? false),
    );
  }
}

void _requireObjectFrameWork(GlobalSendNative core) {
  if (!core.supportsPeerCatalog ||
      !core._library.providesSymbol('gs_object_exchange_begin') ||
      !core._library.providesSymbol(
        core.supportsAppleDirectoryBatch
            ? 'gs_center_send_listed_object_frame_apple'
            : 'gs_center_send_listed_folder_manifest_windows',
      )) {
    throw const GlobalSendNativeException(4);
  }
}
