import 'dart:async';
import 'dart:isolate';

import 'package:flutter/foundation.dart' show debugPrint;

import '../data/library_repository.dart';
import '../data/note_sync_commit.dart';
import '../data/note_sync_editor_guard.dart';
import '../data/note_sync_message.dart';
import '../data/note_sync_projection.dart';
import 'native_sync_sdk.dart';
import 'note_sync_business.dart';
import 'note_sync_metadata.dart';

/// Application-private storage bridge. It borrows the existing Note writer;
/// there is no second repository, network endpoint or persistent task queue.
class NoteSyncBusinessPort {
  NoteSyncBusinessPort(this.business) {
    _subscription = _requests.listen((message) {
      unawaited(_handle(message));
    });
  }
  final NoteSyncBusiness business;
  final _requests = ReceivePort();
  late final StreamSubscription<dynamic> _subscription;
  final _clients = <int, SendPort>{};
  final _leases = <int, ({int client, NoteSyncEpochLease lease})>{};
  int _nextClient = 0, _nextLease = 0, _active = 0;
  Completer<void>? _drained;
  bool _closed = false;

  SendPort get sendPort => _requests.sendPort;

  Future<void> _handle(dynamic message) async {
    if (message is! Map || message['replyTo'] is! SendPort) return;
    final reply = message['replyTo'] as SendPort;
    final id = message['id'];
    final elapsed = Stopwatch()..start();
    _active++;
    try {
      if (_closed) throw StateError('笔记同步存储接口已关闭');
      final method = message['method'] as String;
      final client = message['client'] as int;
      if (method == 'open') {
        final session = ++_nextClient;
        _clients[session] = reply;
        reply.send({'id': id, 'ok': true, 'value': session});
        return;
      }
      if (_clients[client] != reply) throw StateError('同步存储会话已结束');
      final args = message['args'];
      final Object? value;
      switch (method) {
        case 'merge-commit':
          final input = args as Map;
          value = await business.commitMerge(
            conflictId: input['conflictId'] as String,
            objectId: input['objectId'] as String,
            localRevision: input['localRevision'] as String,
            remoteRevision: input['remoteRevision'] as String,
            expectedLocal: input['expectedLocal'] as NoteSyncProjection,
            merged: input['merged'] as NoteSyncProjection,
            deferOpenEditors: input['automatic'] == true,
          );
        case 'merge-metadata':
          value = await business.mergeCommitMetadata(args as String);
        case 'epoch':
          value = await business.currentEpoch();
        case 'content-protection':
          value = await business.contentProtectionSnapshot();
        case 'lookup':
          value = await business.lookup(args as NoteSyncCommitKey);
        case 'source-receipts':
          final (epoch, batches) = args as (String, List<(String, String)>);
          value = await business.repository.readSyncSourceReceipts(
            applicationId: business.applicationId,
            spaceId: business.spaceId,
            replicaId: business.replicaId,
            epoch: epoch,
            batches: batches,
          );
        case 'apply':
          await business.apply(args as NoteSyncIncomingBatch);
          value = null;
        case 'metadata':
          value = await business.revisionMetadata(
            args as NoteSyncCommitReceipt,
          );
        case 'version-metadata':
          final (noteId, version) = args as (String, Map<String, int>);
          final body = await business.repository.readSyncRevisionVersion(
            noteId,
            version,
          );
          value = body == null ? null : nativeNoteRevisionMetadata([body]);
        case 'object-version-metadata':
          final (objectId, version) = args as (String, Map<String, int>);
          if (objectId.startsWith('notebook/')) {
            final body = await business.repository.readSyncRevisionVersion(
              objectId.substring('notebook/'.length),
              version,
            );
            value = body == null ? null : nativeNoteRevisionMetadata([body]);
          } else if (objectId.startsWith('folder/')) {
            final body = await business.repository
                .readSyncFolderRevisionVersion(
                  objectId.substring('folder/'.length),
                  version,
                );
            value = body == null ? null : nativeFolderRevisionMetadata([body]);
          } else {
            throw const FormatException('不支持的资料库同步对象');
          }
        case 'acquire-epoch':
          final lease = await business.repository.acquireSyncEpochLease();
          // A worker may exit while acquisition waits behind a restoration.
          if (!_clients.containsKey(client)) {
            lease.close();
            throw StateError('同步工作执行者已退出');
          }
          final leaseId = ++_nextLease;
          _leases[leaseId] = (client: client, lease: lease);
          value = (id: leaseId, epoch: lease.epoch);
        case 'release-epoch':
          final leaseId = args as int;
          final entry = _leases[leaseId];
          if (entry != null && entry.client != client) {
            throw StateError('同步代次租约不属于当前会话');
          }
          _leases.remove(leaseId)?.lease.close();
          value = null;
        case 'close':
          _disconnect(client);
          value = null;
        default:
          throw UnsupportedError('未知的笔记同步存储操作');
      }
      reply.send({'id': id, 'ok': true, 'value': value});
    } catch (error) {
      reply.send({'id': id, 'ok': false, 'error': _encodeFailure(error)});
    } finally {
      // Only operation names, never identifiers, receipt contents or paths.
      if (elapsed.elapsedMilliseconds >= 1000 ||
          (const bool.fromEnvironment('NOTE_TRACE_SYNC_START') &&
              message['method'] == 'content-protection')) {
        debugPrint('NoteRX business ${message['method']} ${elapsed.elapsedMilliseconds}ms');
      }
      if (--_active == 0) {
        _drained?.complete();
        _drained = null;
      }
    }
  }

  void _disconnect(int client) {
    _clients.remove(client);
    for (final id
        in _leases.entries
            .where((entry) => entry.value.client == client)
            .map((entry) => entry.key)
            .toList()) {
      _leases.remove(id)!.lease.close();
    }
  }

  /// Call only after that worker has actually stopped or exited, never as a
  /// timeout workaround while its synchronous SDK callbacks may still run.
  void releaseExitedWorker(int clientId) => _disconnect(clientId);

  /// For a bridge exclusively owned by stopped workers. The host must observe
  /// their actual exits first, including an attach whose response was lost.
  Future<void> closeAfterWorkersExited() async {
    for (final client in _clients.keys.toList()) {
      _disconnect(client);
    }
    await close();
  }

  Future<void> close() async {
    if (_closed) return;
    if (_clients.isNotEmpty) throw StateError('请先停止同步工作执行者，再关闭存储接口');
    _closed = true;
    if (_active != 0) {
      _drained ??= Completer<void>();
      await _drained!.future;
    }
    await _subscription.cancel();
    _requests.close();
  }
}

/// Value-only RPC client on the SDK worker. It carries no repository or native
/// handle. Epoch release is intentionally a direct owner request, not a queued
/// business write, so a waiting restoration cannot deadlock it.
class NoteSyncBusinessClient implements NoteSyncBusinessOwner {
  NoteSyncBusinessClient._(this._owner) {
    _subscription = _responses.listen((dynamic message) {
      final response = message as Map;
      final pending = _pending.remove(response['id']);
      if (pending == null) return;
      if (response['ok'] == true) {
        pending.complete(response['value']);
      } else {
        pending.completeError(_decodeFailure(response['error'] as Map));
      }
    });
  }
  final SendPort _owner;
  final _responses = ReceivePort();
  late final StreamSubscription<dynamic> _subscription;
  final _pending = <int, Completer<dynamic>>{};
  int _session = 0, _next = 0;
  bool _closed = false;
  int get clientId => _session;

  static Future<NoteSyncBusinessClient> connect(SendPort owner) async {
    final client = NoteSyncBusinessClient._(owner);
    try {
      client._session = await client._call('open') as int;
      return client;
    } catch (_) {
      await client._subscription.cancel();
      client._responses.close();
      rethrow;
    }
  }

  Future<dynamic> _call(String method, [Object? args]) {
    if (_closed) throw StateError('同步存储会话已结束');
    final id = ++_next, pending = Completer<dynamic>();
    _pending[id] = pending;
    _owner.send({
      'id': id,
      'client': _session,
      'method': method,
      'args': args,
      'replyTo': _responses.sendPort,
    });
    return pending.future;
  }

  @override
  Future<String> currentEpoch() async => await _call('epoch') as String;

  Future<
    ({
      Map<String, Map<String, String>> headsByEpoch,
      Set<String> retainedContentIds,
    })
  >
  contentProtectionSnapshot() async =>
      await _call('content-protection')
          as ({
            Map<String, Map<String, String>> headsByEpoch,
            Set<String> retainedContentIds,
          });
  @override
  Future<NoteSyncCommitReceipt?> lookup(NoteSyncCommitKey key) async =>
      await _call('lookup', key) as NoteSyncCommitReceipt?;

  Future<List<NoteSyncCommitReceipt>> sourceReceipts(
    String epoch,
    List<(String, String)> batches,
  ) async =>
      await _call('source-receipts', (epoch, batches))
          as List<NoteSyncCommitReceipt>;

  @override
  Future<void> apply(NoteSyncIncomingBatch batch) async {
    await _call('apply', batch);
  }

  Future<Map<String, NativeArchivedRevision>> revisionMetadata(
    NoteSyncCommitReceipt result,
  ) async => Map<String, NativeArchivedRevision>.from(
    await _call('metadata', result) as Map,
  );

  Future<Map<String, NativeArchivedRevision>?> revisionMetadataForVersion(
    String noteId,
    Map<String, int> version,
  ) async {
    final result = await _call('version-metadata', (noteId, version));
    return result == null
        ? null
        : Map<String, NativeArchivedRevision>.from(result as Map);
  }

  Future<Map<String, NativeArchivedRevision>?> revisionMetadataForObjectVersion(
    String objectId,
    Map<String, int> version,
  ) async {
    final result = await _call('object-version-metadata', (objectId, version));
    return result == null
        ? null
        : Map<String, NativeArchivedRevision>.from(result as Map);
  }

  Future<void> commitMerge(Map<String, Object?> input) async {
    await _call('merge-commit', input);
  }

  Future<
    ({
      NoteSyncMergeCommit commit,
      Map<String, NativeArchivedRevision> revisions,
    })?
  >
  mergeCommitMetadata(String conflictId) async =>
      await _call('merge-metadata', conflictId)
          as ({
            NoteSyncMergeCommit commit,
            Map<String, NativeArchivedRevision> revisions,
          })?;

  Future<NoteSyncEpochPin> acquireEpochPin() async {
    final ticket = await _call('acquire-epoch') as ({int id, String epoch});
    var released = false;
    return (
      epoch: ticket.epoch,
      release: () async {
        if (released) return;
        await _call('release-epoch', ticket.id);
        released = true;
      },
    );
  }

  /// The caller has stopped native callbacks before closing this session.
  Future<void> close() async {
    if (_closed) return;
    if (_pending.isNotEmpty) throw StateError('请先排空同步存储请求，再关闭会话');
    await _call('close');
    _closed = true;
    await _subscription.cancel();
    _responses.close();
  }
}

Map<String, Object?> _encodeFailure(Object error) => {
  'code': switch (error) {
    NoteSyncEditorBusyException() => 'busy',
    NoteSyncBaseMissingException() => 'base',
    StoreConflictException() => 'conflict',
    FormatException() => 'format',
    GlobalSendNativeException() => 'native',
    _ => 'storage',
  },
  'message': error is FormatException ? error.message : error.toString(),
  if (error is GlobalSendNativeException) 'status': error.status,
};

Object _decodeFailure(Map value) => switch (value['code']) {
  'busy' => const NoteSyncEditorBusyException(),
  'base' => const NoteSyncBaseMissingException(),
  'conflict' => StoreConflictException(message: value['message'] as String),
  'format' => FormatException(value['message'] as String),
  'native' => GlobalSendNativeException(value['status'] as int),
  _ => StateError(value['message'] as String),
};
