import 'dart:async';

import 'package:flutter/services.dart';

/// Only the root isolate receives platform calls. Native requests carry an
/// opaque token; the SDK-verified Binder caller and any join code stay in Java.
class NoteSyncAndroidLocalRelay {
  NoteSyncAndroidLocalRelay(
    this.witness, {
    this.channel = const MethodChannel(
      'lightweight_notes/sync_local_enrollment',
    ),
  }) {
    channel.setMethodCallHandler(_receive);
  }
  final Future<void> Function(int requestId) witness;
  final MethodChannel channel;
  final _pending = <Future<void>>{};
  bool _closed = false;

  Future<void> _receive(MethodCall call) async {
    if (_closed) throw PlatformException(code: 'unavailable');
    if (call.method != 'witness') throw MissingPluginException();
    final args = call.arguments;
    final id = args is Map ? args['requestId'] : null;
    if (id is! int || id <= 0) throw PlatformException(code: 'invalid_request');
    final task = Future<void>.sync(() => witness(id));
    _pending.add(task);
    try {
      await task;
    } finally {
      _pending.remove(task);
    }
  }

  Future<void> close() async {
    _closed = true;
    channel.setMethodCallHandler(null);
    // Native service callbacks already admitted must finish before the original
    // actor, center and key can close. Failed callbacks still count as drained.
    await Future.wait(
      _pending.toList().map(
        (task) => task.then<void>((_) {}, onError: (Object _, StackTrace _) {}),
      ),
    );
  }
}
