import '../data/note_sync_editor_guard.dart';
import '../data/store_contract.dart';
import 'native_sync_sdk.dart';
import 'note_sync_windows_receiver.dart';

typedef NoteDispatchStep = (String, String, NativeBatchStage);

/// A failed NWListener keeps returning networkError on every accept, even
/// after the interface recovers. A normal idle accept resets the streak.
class AppleListenerHealth {
  int _failedAccepts = 0;

  bool needsRebind(NativeCallStatus status) {
    if (status != NativeCallStatus.networkError) {
      _failedAccepts = 0;
      return false;
    }
    return ++_failedAccepts >= 3;
  }
}

String noteSyncConnectionFailure(NativeCallStatus status) =>
    status == NativeCallStatus.tlsError
    ? '收件安全连接失败，正在等待重新连接'
    : '收件连接中断，正在等待重新连接';

/// A pump exception doesn't identify a target. Only advancing or cancelling
/// the outstanding steps from that failure can retire it. No task is retried
/// here: progress comes from the SDK's normal, complete recovery scan.
class NoteSyncDeliveryErrors {
  NoteSyncDeliveryErrors(this._errors);

  final Map<String, String> _errors;
  final _failedSteps = <NoteDispatchStep>{};
  final _failedApplies = <(String, String)>{};
  final _interruptedListeners = <String>{};
  bool _snapshotNeeded = false;

  bool get trackingDispatch => _snapshotNeeded || _failedSteps.isNotEmpty;

  void dispatchFailed() {
    _errors['send'] = '发送执行失败';
    _snapshotNeeded = true;
  }

  void reconcileDispatch(
    Set<NoteDispatchStep> pending, {
    Set<String> paused = const {},
  }) {
    // A change of network may pause an existing step, not complete it.
    _failedSteps.retainAll(pending);
    if (_snapshotNeeded) {
      _snapshotNeeded = false;
      _failedSteps.addAll(pending.where((step) => !paused.contains(step.$1)));
      return;
    }
    if (_failedSteps.isEmpty) _errors.remove('send');
  }

  void dispatched(NativeDispatchReport report) {
    // A bridge failure before any batch was present has no journal step.
    if (!trackingDispatch && report.attempted && report.transportStatus == 0) {
      _errors.remove('send');
    }
  }

  /// A single peer can go away before submitting anything. Report consecutive
  /// interruptions only, and retire that warning on this listener's next
  /// successful accept. Delivery, download and commit failures stay separate.
  bool listenerTurn(String address, NativeCallStatus status) {
    if (status == NativeCallStatus.ok) {
      return _interruptedListeners.remove(address) &&
          _errors.remove('listener:$address') != null;
    }
    if (_interruptedListeners.add(address)) return false;
    final key = 'listener:$address';
    final message = noteSyncConnectionFailure(status);
    if (_errors[key] == message) return false;
    _errors[key] = message;
    return true;
  }

  void observeInbound(String address, NoteSyncInboundResult result) {
    final key = (result.sourceReplicaId, result.batchId);
    final error = result.error;
    if (error != null) {
      if (error is! NoteSyncEditorBusyException &&
          error is! StoreConflictException) {
        _failedApplies.add(key);
        _errors['apply'] = '收件应用需要处理';
      }
      return;
    }
    if (result.receipt == null) return;
    _errors.remove('receive:$address');
    if (_failedApplies.remove(key) && _failedApplies.isEmpty) {
      _errors.remove('apply');
    }
  }
}
