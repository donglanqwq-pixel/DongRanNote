import 'dart:async';
import 'dart:isolate';

import 'package:flutter/services.dart';

import 'native_sync_sdk.dart' show NativeOutboundBytes;

/// Main-isolate forwarding only. The original SDK actor retains all durable
/// work, credentials and ownership; this channel only borrows OS runtime.
class NoteSyncAppleTransferBridge {
  NoteSyncAppleTransferBridge({
    required this.checkpoint,
    required this.resume,
    this.channel = const MethodChannel('lightweight_notes/transfer_execution'),
  });

  final Future<void> Function() checkpoint, resume;
  final MethodChannel channel;
  Future<void> _events = Future<void>.value();

  Future<void> attach() async {
    channel.setMethodCallHandler((call) async {
      if (call.method != 'checkpointRequired' &&
          call.method != 'resumeAvailable') {
        throw MissingPluginException();
      }
      final action = call.method == 'checkpointRequired' ? checkpoint : resume;
      final next = _events.catchError((Object _) {}).then((_) => action());
      _events = next;
      // The native expiration handler never waits for SDK/business work.
      unawaited(next.catchError((Object _) {}));
    });
    final pending = await channel.invokeListMethod<String>('attach');
    if (pending?.isNotEmpty == true) await checkpoint();
  }

  Future<void> forward(Map<dynamic, dynamic> request) async {
    final reply = request['reply'] as SendPort;
    try {
      final method = request['method'] as String;
      if (!{'begin', 'progress', 'finish'}.contains(method)) {
        throw StateError('未知执行保护操作');
      }
      await channel.invokeMethod<void>(method, request['arguments']);
      reply.send(true);
    } catch (_) {
      reply.send(false);
    }
  }

  Future<void> detachAfterRuntimeExit() async {
    await _events.catchError((Object _) {});
    channel.setMethodCallHandler(null);
  }
}

/// Private same-process RPC to the main actor, not a second transport queue.
class NoteSyncAppleTransferClient {
  NoteSyncAppleTransferClient(this.main);
  final SendPort main;
  final identifiers = <String>{};

  Future<void> _call(String method, Map<String, Object?> arguments) async {
    final reply = ReceivePort();
    try {
      main.send({
        'event': 'appleTransfer',
        'method': method,
        'arguments': arguments,
        'reply': reply.sendPort,
      });
      if (await reply.first != true) {
        throw StateError('发送执行保护未就绪，请回到前台后重试');
      }
    } finally {
      reply.close();
    }
  }

  Future<void> begin(String identifier, int totalBytes) async {
    if (identifiers.contains(identifier)) return;
    await _call('begin', {'identifier': identifier, 'totalBytes': totalBytes});
    identifiers.add(identifier);
  }

  Future<void> finish(String identifier, {required bool success}) async {
    if (!identifiers.contains(identifier)) return;
    await _call('finish', {
      'identifier': identifier,
      'success': success,
      'drained': true,
    });
    identifiers.remove(identifier);
  }

  /// Only SDK-observed TLS body ranges count. Missing one original target
  /// leaves this round unknown; do not substitute its length or wire retries.
  Future<void> reportObservedBytes(
    String identifier,
    List<NativeOutboundBytes?> observations,
  ) async {
    if (!identifiers.contains(identifier) ||
        observations.isEmpty ||
        observations.any((value) => value == null)) {
      return;
    }
    var completed = 0, total = 0;
    for (final value in observations) {
      completed += value!.sentUniqueBytes;
      total += value.totalBytes;
    }
    await _call('progress', {
      'identifier': identifier,
      'completedBytes': completed,
      'totalBytes': total,
    });
  }

  Future<void> finishAfterDrain() async {
    for (final id in identifiers.toList()) {
      await finish(id, success: false);
    }
  }
}
