import 'dart:async';
import 'dart:isolate';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'native_sync_sdk.dart' show NativeOutboundBytes;

/// Main-isolate forwarding only. The original SDK actor retains all durable
/// work, credentials and ownership; this channel only borrows OS runtime.
class NoteSyncAppleTransferBridge with WidgetsBindingObserver {
  NoteSyncAppleTransferBridge({
    required this.checkpoint,
    required this.resume,
    this.isBusy,
    this.channel = const MethodChannel('lightweight_notes/transfer_execution'),
  }) {
    // Reserve the first queue entry even if Flutter resumes before attach.
    _events = _attachment.future;
    unawaited(_events.catchError((Object _) {}));
  }

  final Future<void> Function() checkpoint, resume;
  final bool Function(Object error)? isBusy;
  final MethodChannel channel;
  final _attachment = Completer<void>();
  late Future<void> _events;
  bool _attachStarted = false;

  bool _paused = false;
  bool _stopping = false;
  bool _detaching = false;
  int _generation = 0;
  int _retry = 0;
  AppLifecycleState? _phase;
  int _suspension = 0;
  int? _resumedSuspension;

  /// The checkpoint owner already requested fresh sockets for this suspension.
  /// Its address poll may finish before Flutter's foreground refresh arrives.
  bool get checkpointRequestedRebind => _resumedSuspension == _suspension;

  Timer? _resumeTimer;
  Future<void>? _resumePending;
  static const _retryDelays = [
    Duration(milliseconds: 500),
    Duration(seconds: 2),
    Duration(seconds: 5),
  ];

  void _invalidateResume() {
    _generation++;
    _resumeTimer?.cancel();
    _resumeTimer = null;
    _resumePending = null;
    _retry = 0;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Flutter passes through hidden in both directions around paused.
    if ((state == AppLifecycleState.hidden ||
            state == AppLifecycleState.paused) &&
        _phase != AppLifecycleState.hidden &&
        _phase != AppLifecycleState.paused) {
      _suspension++;
    }
    _phase = state;
    if (state != AppLifecycleState.resumed) _invalidateResume();
  }

  Future<void> _enqueue(Future<void> Function() action) {
    final next = _events.catchError((Object _) {}).then((_) => action());
    _events = next;
    // Native expiration callbacks never wait for SDK/business work.
    unawaited(next.catchError((Object _) {}));
    return next;
  }

  Future<void> _checkpoint() async {
    _resumedSuspension = null;
    _paused = true;
    await checkpoint();
  }

  Future<void> checkpointExecution() {
    _invalidateResume();
    return _enqueue(_checkpoint);
  }

  void _retryResume(int generation, Object error) {
    if (_stopping || _detaching || generation != _generation) return;
    final Duration delay;
    if (_retry < _retryDelays.length) {
      delay = _retryDelays[_retry++];
    } else {
      // While checkpointed, the normal address poll cannot wake the owner.
      // Keep one low-frequency retry only for an explicit SDK busy response.
      if (_phase != AppLifecycleState.resumed || isBusy?.call(error) != true) {
        return;
      }
      delay = const Duration(seconds: 15);
    }
    _resumeTimer = Timer(delay, () {
      _resumeTimer = null;
      if (generation == _generation) unawaited(resumeExecution());
    });
  }

  Future<void> resumeExecution() {
    if (_stopping || _detaching) return Future<void>.value();
    final pending = _resumePending;
    if (pending != null) return pending;
    if (_resumeTimer != null) return _events.catchError((Object _) {});
    final generation = _generation;
    late final Future<void> next;
    next =
        _enqueue(() async {
          if (_stopping || generation != _generation || !_paused) return;
          final suspension = _suspension;
          try {
            await resume();
            _resumedSuspension = suspension;
            _paused = false;
            _retry = 0;
          } catch (error) {
            _retryResume(generation, error);
            rethrow;
          }
        }).whenComplete(() {
          if (identical(_resumePending, next)) _resumePending = null;
        });
    // Consume the derived future too: native events have no awaiting caller.
    unawaited(next.catchError((Object _) {}));
    _resumePending = next;
    return next;
  }

  /// Called before runtime drain, while the original owner still exists.
  void beginDrain() {
    _stopping = true;
    _invalidateResume();
  }

  Future<void> attach() {
    _attachStarted = true;
    _phase ??= WidgetsBinding.instance.lifecycleState;
    WidgetsBinding.instance.addObserver(this);
    // Resolve the reserved head, rather than joining behind callers waiting
    // for it. Foreground and native requests cannot overtake this snapshot.
    final initial = () async {
      try {
        final pending = await channel.invokeListMethod<String>('attach');
        if (pending?.isNotEmpty == true) await _checkpoint();
        _attachment.complete();
      } catch (error, stack) {
        _attachment.completeError(error, stack);
        rethrow;
      }
    }();
    channel.setMethodCallHandler((call) async {
      if (call.method == 'checkpointRequired') {
        unawaited(checkpointExecution().catchError((Object _) {}));
      } else if (call.method == 'resumeAvailable') {
        unawaited(resumeExecution().catchError((Object _) {}));
      } else {
        throw MissingPluginException();
      }
    });
    return initial;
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
    _detaching = true;
    _resumeTimer?.cancel();
    _resumeTimer = null;
    if (!_attachStarted && !_attachment.isCompleted) _attachment.complete();
    WidgetsBinding.instance.removeObserver(this);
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
