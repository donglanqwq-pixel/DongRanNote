import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'globalsend_native.dart';

part 'runtime_messages.dart';

typedef SdkMessagePageWriter = Future<int> Function(
  List<NativeRecoveredLinkMessage> rows, {
  required bool notify,
});

/// Applies live messages and cold inbox pages through the same history writer.
/// Cold recovery uses bounded pull pages from one storage worker.
final class SdkMessageInbox {
  SdkMessageInbox(
    this._applyPage, {
    required this.target,
    required this.checkActive,
  });

  final NativeLinkEndpoint target;
  final void Function() checkActive;
  final SdkMessagePageWriter _applyPage;
  Future<void> _applyTail = Future.value();
  Future<void> get idle => _applyTail;

  Future<int> apply(
    List<NativeRecoveredLinkMessage> rows, {
    bool notify = true,
  }) {
    final snapshot = List<NativeRecoveredLinkMessage>.of(rows);
    final write = _applyTail.then((_) {
      checkActive();
      return _applyPage(snapshot, notify: notify);
    });
    _applyTail = write.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return write;
  }

  Future<int> recover({
    required String library,
    required String privateRoot,
  }) async {
    checkActive();
    final port = ReceivePort();
    final reply = StreamIterator(port);
    SendPort? worker;
    var exited = false;
    Future<Object?> receive() async {
      if (!await reply.moveNext() || reply.current == null) {
        exited = true;
        _readFailure(null);
      }
      return reply.current;
    }

    try {
      await Isolate.spawn(
        _readInbox,
        (
          library: library,
          root: privateRoot,
          target: target,
          response: port.sendPort,
        ),
        onExit: port.sendPort,
        onError: port.sendPort,
      );
      final ready = await receive();
      if (ready is! SendPort) _readFailure(ready);
      worker = ready;
      var saved = 0;
      while (true) {
        checkActive();
        worker.send(true);
        final message = await receive();
        if (message is! NativeLinkRecoveryPage) _readFailure(message);
        if (message.messages.isNotEmpty) {
          saved += await apply(message.messages, notify: false);
        }
        if (!message.hasMore) return saved;
      }
    } finally {
      if (worker != null && !exited) {
        worker.send(false);
        while (await reply.moveNext() && reply.current != null) {}
      }
      await reply.cancel();
      port.close();
    }
  }

  static Never _readFailure(Object? result) {
    if (result is int) throw GlobalSendNativeException(result);
    if (result is List && result.length == 2) {
      Error.throwWithStackTrace(
        StateError(result[0].toString()),
        StackTrace.fromString(result[1].toString()),
      );
    }
    throw StateError('SDK 收件恢复已退出');
  }
}

Future<void> _readInbox(
  ({String library, String root, NativeLinkEndpoint target, SendPort response})
  start,
) async {
  final requests = ReceivePort();
  NativeLinkInboxRecovery? recovery;
  try {
    recovery =
        (start.library.isEmpty
                ? GlobalSendNative.linked()
                : GlobalSendNative.open(start.library))
            .openLinkInboxRecovery(
              privateInboxRoot: start.root,
              localTarget: start.target,
            );
    start.response.send(requests.sendPort);
    await for (final request in requests) {
      if (request != true) return;
      try {
        start.response.send(recovery.next());
      } on GlobalSendNativeException catch (error) {
        if (error.callStatus != NativeCallStatus.busy) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 80));
        start.response.send(recovery.next());
      }
    }
  } on GlobalSendNativeException catch (error) {
    start.response.send(error.status);
  } finally {
    requests.close();
    recovery?.close();
  }
}

/// Lightweight account view. Keep it on the center owner; pagination never
/// borrows credentials or treats recent activity as online evidence.
extension RuntimeAccount on NativeCenterClient {
  NativeAccountAuthorizations allAppAuthorizations({
    bool includeActivity = false,
  }) {
    final first = accountAuthorizations(includeActivity: includeActivity);
    final seen = <String>{};
    final rows = <(String, String), NativeAppAuthorization>{};
    var page = first;
    while (true) {
      if (page.accountId != first.accountId ||
          page.applicationId != first.applicationId ||
          page.installationId != first.installationId ||
          page.deviceId != first.deviceId) {
        throw StateError('Account changed during inventory');
      }
      for (final row in page.installations) {
        final id = (row.deviceId, row.installationId);
        if (rows.containsKey(id)) throw StateError('Duplicate installation');
        rows[id] = row;
      }
      final after = page.nextAfter;
      if (after == null) break;
      if (after.isEmpty || !seen.add(after))
        throw StateError('Invalid authorization page cursor');
      page = accountAuthorizations(
        after: after,
        includeActivity: includeActivity,
      );
    }
    return NativeAccountAuthorizations(
      accountId: first.accountId,
      username: first.username,
      deviceId: first.deviceId,
      applicationId: first.applicationId,
      installationId: first.installationId,
      installations: List.unmodifiable(rows.values),
      nextAfter: null,
    );
  }
}

/// A short directory lease for one bound listener and its caller-selected peers.
/// Visibility never grants permission; the receiver authorizes every operation.
final class SdkDirectoryPresence {
  SdkDirectoryPresence({
    required this.readPeers,
    required this.update,
    required this.report,
    this.discoverNewPeers = false,
  });

  final Future<List<NativeLinkEndpoint>> Function() readPeers;
  final Future<int?> Function(List<String>) update;
  final void Function(Object, StackTrace) report;
  final bool discoverNewPeers;
  Future<void> _tail = Future.value();
  Timer? _renewal;
  bool _closed = false;
  bool _publicationAttempted = false;
  int _busyRetries = 0;
  Future<void>? _closing;

  Future<void> sync() {
    if (_closed) return Future.value();
    _renewal?.cancel();
    final work = _tail.then((_) => _sync());
    _tail = work.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return work;
  }

  Future<void> _sync() async {
    if (_closed) return;
    _renewal?.cancel();
    var delay = const Duration(seconds: 15);
    var renew = true;
    try {
      final writers = await readPeers();
      if (_closed) return;
      final audience = {for (final peer in writers) peer.deviceId}.toList()
        ..sort();
      if (audience.length > 32) {
        throw StateError('设备目录最多支持 32 台设备');
      }
      if (audience.isEmpty && !_publicationAttempted) {
        _busyRetries = 0;
        renew = discoverNewPeers;
        delay = const Duration(minutes: 1);
        return;
      }
      // A lost response may still mean the server stored this publication.
      _publicationAttempted = true;
      final expiry = await update(audience);
      _busyRetries = 0;
      _publicationAttempted = audience.isNotEmpty;
      renew = audience.isNotEmpty || discoverNewPeers;
      if (audience.isEmpty) delay = const Duration(minutes: 1);
      if (expiry != null) {
        final remaining = expiry - DateTime.now().millisecondsSinceEpoch;
        delay = Duration(milliseconds: (remaining - 30000).clamp(1000, 60000));
      }
    } catch (error, stack) {
      // The folder picker is already waiting for this signed announcement.
      // A borrowed center being busy locally isn't a failed network lease.
      if (discoverNewPeers &&
          error is NativeCenterException &&
          error.callStatus == NativeCallStatus.busy &&
          _busyRetries < 4) {
        delay = Duration(milliseconds: 150 << _busyRetries);
        _busyRetries++;
      } else {
        _busyRetries = 0;
        if (!_closed) report(error, stack);
      }
    } finally {
      if (!_closed && renew) _renewal = Timer(delay, sync);
    }
  }

  /// Drain publication, then withdraw before the caller closes its center.
  Future<void> close() => _closing ??= _close();

  /// Explicitly pause this installation's syncBatch receiver before closing.
  /// The callback must use the same group and original center, with no explicit
  /// audience: the center retains the last effective publication's audience.
  /// A zero result supplies no visible pause evidence. Ordinary close, network
  /// changes, folder selection and outbound-only pauses must use [close].
  /// The first close call chooses the action; every later call shares its drain.
  Future<void> closeForSyncPause(Future<int> Function() declarePause) =>
      _closing ??= _close(declarePause);

  Future<void> _close([Future<int> Function()? declarePause]) async {
    _closed = true;
    _renewal?.cancel();
    await _tail;
    if (!_publicationAttempted) return;
    if (declarePause != null) {
      try {
        await declarePause();
        _publicationAttempted = false;
        return;
      } catch (error, stack) {
        // Older or unreachable centers still use the ordinary withdrawal path.
        report(error, stack);
      }
    }
    try {
      await update(const []);
      _publicationAttempted = false;
    } catch (error, stack) {
      // An unreachable center retains only its existing short lease.
      report(error, stack);
    }
  }
}

/// Merge the independent verified sources, draining both before releasing the
/// owner. An online result ends multicast waiting, not the in-flight HTTP call.
Future<List<NativeLinkEndpoint>> collectRuntimeTargets({
  required Future<List<NativeLinkEndpoint>> online,
  required Completer<void> stop,
  required Future<List<NativeLinkEndpoint>> Function() browse,
  required void Function(Object, StackTrace) report,
  NativeCenterException? Function(Object)? platformFailure,
}) async {
  Object? onlineError;
  StackTrace? onlineStack;
  final queried = online.then(
    (targets) {
      if (targets.isNotEmpty && !stop.isCompleted) stop.complete();
      return targets;
    },
    onError: (Object error, StackTrace stack) {
      onlineError = error;
      onlineStack = stack;
      return <NativeLinkEndpoint>[];
    },
  );
  final sources = await Future.wait([queried, Future.sync(browse)]);
  final unique = <String, NativeLinkEndpoint>{};
  for (final source in sources) {
    for (final peer in source) {
      final previous = unique[peer.installationId];
      if (previous != null &&
          (previous.deviceId != peer.deviceId ||
              previous.applicationId != peer.applicationId)) {
        throw const GlobalSendNativeException(18);
      }
      unique.putIfAbsent(peer.installationId, () => peer);
    }
  }
  if (onlineError != null) {
    final status = switch (onlineError!) {
      NativeCenterException e => e.httpStatus <= 0 ? e.callStatus : null,
      GlobalSendNativeException e => e.callStatus,
      final other => switch (platformFailure?.call(other)) {
        NativeCenterException e when e.httpStatus <= 0 => e.callStatus,
        _ => null,
      },
    };
    if (unique.isEmpty ||
        (status != NativeCallStatus.networkError &&
            status != NativeCallStatus.deadlineExceeded)) {
      Error.throwWithStackTrace(onlineError!, onlineStack!);
    }
    report(onlineError!, onlineStack!);
  }
  return unique.values.toList(growable: false);
}
