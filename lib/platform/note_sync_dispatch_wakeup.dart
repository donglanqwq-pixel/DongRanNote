import 'dart:async';

import 'package:globalsend_native/globalsend_runtime.dart';

import 'native_sync_sdk.dart';

/// The SDK owns both lanes and their deadlines. Management, OS suspension
/// and listener replacement can borrow the same handles only between calls.
class NoteSyncDispatchWakeup {
  NoteSyncDispatchWakeup({
    required NativeBatchStore store,
    required GlobalSendNative core,
    required String instanceId,
    required String groupId,
    required bool allowAutomaticSync,
    required Future<Map<String, dynamic>> Function(RuntimePublication) publish,
    required Future<NativeDispatchReport> Function() pump,
    required Future<NativeDispatchReport> Function(String) pumpFile,
    required void Function(NativeDispatchReport) onReport,
    required void Function(Object, StackTrace) onError,
  }) {
    _runtime = RuntimeDispatcher(
      store: store,
      general: pump,
      file: pumpFile,
      onReport: (fileId, report) {
        if (fileId == null) {
          onReport(report);
        } else if (report.retryAfterMs < 0) {
          _runtime.wake();
        }
      },
      onError: (error, stack) {
        // A platform socket failure can escape JNI before it returns the
        // next deadline. Recheck the original journal, never resubmit.
        if (error is GlobalSendNativeException &&
            (error.callStatus == NativeCallStatus.networkError ||
                error.callStatus == NativeCallStatus.deadlineExceeded)) {
          _retry ??= Timer(const Duration(seconds: 1), () {
            _retry = null;
            _runtime.wake();
          });
        }
        onError(error, stack);
      },
    );
    session = RuntimeSyncSession.bindExternal<Map<String, dynamic>>(
      core: core,
      dispatcher: _runtime,
      instanceId: instanceId,
      groupId: groupId,
      publish: publish,
      onError: onError,
      allowAutomaticSync: allowAutomaticSync,
    );
  }

  late final RuntimeExternalSyncSession<Map<String, dynamic>> session;
  late final RuntimeDispatcher _runtime;
  Timer? _retry;
  bool _closed = false;

  void signal(NativeDispatchSignal signal) {
    if (_closed) throw StateError('同步执行者已关闭');
    _runtime.signal(signal);
  }

  void fileReady(String id) => _runtime.fileReady(id);

  Future<void> close() {
    _closed = true;
    _retry?.cancel();
    return session.close();
  }
}
