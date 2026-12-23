import 'package:flutter/services.dart';

/// The host owns the scope; this object borrows it until the runtime exits.
/// No native handle is reconstructed or opened on a second executor.
class NoteSyncAppleEngineBridge {
  NoteSyncAppleEngineBridge({
    this.channel = const MethodChannel('lightweight_notes/sync_engine'),
  });

  final MethodChannel channel;
  int? _scope;
  int get scope => _scope ?? (throw StateError('Apple 同步执行者尚未连接'));

  Future<int> acquire() async {
    if (_scope != null) return _scope!;
    final value = await channel.invokeMethod<int>('acquire');
    if (value == null || value <= 0) {
      throw StateError('Apple 同步宿主未返回有效资源作用域');
    }
    _scope = value;
    return value;
  }

  /// Invoke only after the actor and all of its workers have actually exited.
  /// BUSY preserves the original scope so the caller can retry after draining.
  Future<void> releaseAfterRuntimeExit() async {
    final value = _scope;
    if (value == null) return;
    await channel.invokeMethod<void>('releaseDrained', {'scope': value});
    _scope = null;
  }
}
