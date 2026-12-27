import 'dart:async';

import 'native_sync_sdk.dart';
import 'note_sync_android_transport_bridge.dart';

/// One authenticated source serves only the original ordinary-file grants.
class NoteAndroidAttachments {
  NoteAndroidAttachments(this.bridge, this.bindingId, this.onFailure);

  final NoteSyncAndroidTransportBridge bridge;
  final int bindingId;
  final void Function(Object) onFailure;
  Future<void>? _serving;
  bool _closed = false, _allowed = false, _failed = false;
  int _revision = 0;

  bool get failed => _failed;

  Future<void> update(List<Map<String, Object?>> scopes) async {
    if (_closed) throw StateError('Android 文件来源正在关闭');
    final allowed = scopes
        .map((row) {
          if (row['spaceId'] != nativeFileInboxSpace ||
              const [
                'batchId',
                'deviceId',
                'applicationId',
                'installationId',
              ].any(
                (key) => row[key] is! String || (row[key] as String).isEmpty,
              )) {
            throw ArgumentError('文件附件必须保留原请求和完整目标身份');
          }
          return Map<String, Object?>.unmodifiable(row);
        })
        .toList(growable: false);
    final revision = ++_revision;
    await bridge.updateAttachmentScopes(bindingId, allowed);
    // Out-of-order native replies cannot reactivate a retired grant.
    if (_closed || revision != _revision) return;
    _allowed = allowed.isNotEmpty;
    if (_enabled) _serving ??= _listen();
  }

  bool get _enabled => !_closed && !_failed && _allowed;

  Future<void> _listen() async {
    try {
      while (_enabled) {
        try {
          await bridge.serveAttachment(bindingId);
        } on GlobalSendNativeException catch (error) {
          if (error.callStatus == NativeCallStatus.busy) {
            await Future<void>.delayed(const Duration(milliseconds: 50));
          } else if (!const {
            NativeCallStatus.networkError,
            NativeCallStatus.tlsError,
            NativeCallStatus.protocolError,
            NativeCallStatus.deadlineExceeded,
          }.contains(error.callStatus)) {
            rethrow;
          }
        }
      }
    } catch (error) {
      _failed = true;
      if (!_closed) onFailure(error);
    } finally {
      _serving = null;
    }
  }

  Future<void> close() async {
    _closed = true;
    await _serving;
  }
}
