import 'dart:convert';

import 'package:flutter/foundation.dart' show debugPrint, visibleForTesting;

import '../data/note_sync_commit.dart';
import 'native_sync_sdk.dart';
import 'note_sync_business.dart';
import 'note_sync_business_port.dart';
import 'note_sync_merge_metadata.dart';
import 'note_sync_metadata.dart';
import 'note_sync_android_transport_bridge.dart';
import 'note_sync_content_holds.dart';

Future<Set<String>> reconcileNoteSyncHeads(
  NativeBatchStore store,
  NoteSyncBusinessClient client,
  String catalogId,
) async {
  final before = store.metadataSequence;
  final snapshot = await client.contentProtectionSnapshot();
  // All business reads precede the pin; only synchronous SDK calls run below.
  // A changed SDK window may contain a newer concurrent head registration.
  final pin = await client.acquireEpochPin();
  try {
    final current = before == store.metadataSequence;
    NoteSyncContentHolds(store).heads(
      snapshot.headsByEpoch,
      authoritativeEpoch: current ? pin.epoch : null,
    );
    final heads = snapshot.headsByEpoch[pin.epoch];
    if (current && heads != null) {
      reconcileCoveredNoteConflicts(
        store: store,
        catalogId: catalogId,
        heads: heads,
      );
    }
  } finally {
    await pin.release();
  }
  return snapshot.retainedContentIds;
}

/// Reconcile the SDK side of one already atomic Note commit, including reopen.
/// The replica supplies the original receipt after matching its key and epoch.
Future<void> reconcileNoteSyncCommitted({
  required GlobalSendNative sdk,
  required NativeBatchStore store,
  required NoteSyncBusinessClient client,
  required NoteSyncCommitReceipt actual,
  required String catalogId,
}) async {
  final owner = sdk.supportsContentHolds
      ? NoteSyncContentHolds.receiptOwner(actual.key.toJson())
      : null;
  if (owner != null) {
    final previous = store.contentHold(owner);
    // Only _apply releases this exact owner, after graph publication, head
    // reconciliation and SDK confirmation. Recovery also lists completed
    // declarations; don't decode their archived notebooks again. An absent
    // owner (revision zero) or a retained conflict still needs reconciliation.
    if (previous.revision != 0 && previous.contentIds.isEmpty) return;
  }
  final revisions = await client.revisionMetadata(actual);
  if (owner != null) {
    NoteSyncContentHolds(store).ensure(owner, revisions.keys);
  }
  NoteSyncMetadata(sdk: sdk, store: store).reconcileBusinessReceipt(
    result: actual,
    revisions: revisions,
    catalogId: catalogId,
    traversalBudget: 4096,
  );
  // Publish the new revision graph before checking which older conflicts
  // this committed head covers, including after a crash between stores.
  if (sdk.supportsContentHolds) {
    await reconcileNoteSyncHeads(store, client, catalogId);
  }
}

class NoteSyncInboundResult {
  const NoteSyncInboundResult(
    this.sourceReplicaId,
    this.batchId,
    this.receipt,
    this.error, {
    this.receivedOnListener = false,
  });
  // Set only by the direct listener's RECEIVE callback for this exact pair.
  // An APPLY lookup or a replay of durable history is not a fresh receive.
  final bool receivedOnListener;
  final String sourceReplicaId, batchId;
  final NativeBatchBusinessReceipt? receipt;
  final Object? error;
}

/// Internal receive-turn handoff: completed business work survives a separate
/// transport failure. The execution owner reports the original failure first.
class NoteSyncReceiveFailure implements Exception {
  NoteSyncReceiveFailure(
    this.error,
    this.stack,
    List<NoteSyncInboundResult> results,
  ) : results = List.unmodifiable(results);

  final Object error;
  final StackTrace stack;
  final List<NoteSyncInboundResult> results;
}

bool isNoteSyncConnectionError(Object error) =>
    error is GlobalSendNativeException &&
    const {
      NativeCallStatus.networkError,
      NativeCallStatus.tlsError,
      NativeCallStatus.protocolError,
      NativeCallStatus.deadlineExceeded,
    }.contains(error.callStatus);

bool _isRetryableReceiveError(Object error) =>
    isNoteSyncConnectionError(error) ||
    (error is GlobalSendNativeException &&
        error.callStatus == NativeCallStatus.busy);

/// Completes owned callbacks after a connection failure or SDK busy. Callbacks
/// only identify work: [applyPending] must still obtain SDK/business confirmation.
@visibleForTesting
Future<List<NoteSyncInboundResult>> completeNoteSyncReceiveTurn({
  required Future<bool> Function() serve,
  required bool Function() hasWork,
  required bool Function(Object) recordDisconnect,
  required void Function() onServed,
  required Future<void> Function() prepare,
  required void Function() closeDownloads,
  required Future<List<NoteSyncInboundResult>> Function() applyPending,
}) async {
  Object? failure;
  StackTrace? failureStack;
  void remember(Object error, StackTrace stack) {
    // A storage/identity/cleanup error must not be hidden behind a disconnect.
    if (failure == null ||
        (_isRetryableReceiveError(failure!) &&
            !_isRetryableReceiveError(error))) {
      failure = error;
      failureStack = stack;
    }
  }

  var mayProcess = false;
  try {
    try {
      if (await serve()) {
        onServed();
        mayProcess = true;
      }
    } catch (error, stack) {
      if (_isRetryableReceiveError(error)) {
        if (hasWork() ||
            !isNoteSyncConnectionError(error) ||
            !recordDisconnect(error)) {
          mayProcess = true;
          remember(error, stack);
        }
      } else {
        remember(error, stack);
      }
    }
    if (mayProcess) {
      try {
        await prepare();
      } catch (error, stack) {
        remember(error, stack);
      }
    }
  } finally {
    try {
      closeDownloads();
    } catch (error, stack) {
      remember(error, stack);
    }
  }
  // Fatal serve failures do not authorize processing their callbacks. For a
  // completed or interrupted connection, the original SDK apply path checks
  // durable admission and attachment completeness; no callback is a receipt.
  final results = mayProcess ? await applyPending() : <NoteSyncInboundResult>[];
  if (failure != null) {
    if (results.isNotEmpty) {
      throw NoteSyncReceiveFailure(failure!, failureStack!, results);
    }
    Error.throwWithStackTrace(failure!, failureStack!);
  }
  return List.unmodifiable(results);
}

/// Bindings of one store can see the same declaration during recovery or a
/// retry on another interface. Join only an active turn, never cache success:
/// later calls still check the current epoch and original receipt.
class NoteSyncInboundTurns {
  final _active = <(String, String), Future<NativeBatchBusinessReceipt?>>{};

  Future<NativeBatchBusinessReceipt?> run(
    String source,
    String batch,
    Future<NativeBatchBusinessReceipt?> Function() apply,
  ) {
    final key = (source, batch);
    return _active.putIfAbsent(
      key,
      () => Future.sync(apply).whenComplete(() {
        _active.remove(key);
      }),
    );
  }
}

/// SDK-worker glue for the one Note writer. The SDK owns received batches and
/// recovery; this class retains only a process-local view for synchronous C
/// callbacks. It opens no repository and starts no discovery or retry engine.
class NoteSyncWindowsReceiver {
  NoteSyncWindowsReceiver({
    NoteSyncInboundTurns? inboundTurns,
    required this.sdk,
    required this.store,
    required this.center,
    this.listener,
    this.appleListener,
    this.androidTransport,
    this.androidBindingId,
    required this.groupId,
    required this.catalogId,
    required this.client,
    this.authenticatedSourceDevice,
    this.onApplying,
    this.onDownloading,
    this.onVerified,
    this.onListenerTurn,
    this.admitNextStep,
  }) : _turns = inboundTurns ?? NoteSyncInboundTurns();
  final NoteSyncInboundTurns _turns;
  final GlobalSendNative sdk;
  final NativeBatchStore store;
  final NativeCenterClient center;
  final NativeWindowsBatchListener? listener;
  final NativeAppleBatchListener? appleListener;
  final NoteSyncAndroidTransportBridge? androidTransport;
  final int? androidBindingId;
  final String groupId, catalogId;
  final NoteSyncBusinessClient client;

  /// Recheck between bounded native calls and before starting downloads or a
  /// business RPC. Losing execution time never cancels the durable batch.
  final bool Function()? admitNextStep;
  bool get _canContinue => admitNextStep?.call() ?? true;

  /// Read the original batch's authenticated SDK provenance, not its payload
  /// and not a guessed replica-to-device label.
  final Future<String?> Function(String sourceReplicaId, String batchId)?
  authenticatedSourceDevice;
  final void Function(String source, String batch)? onApplying;
  final void Function(bool active)? onDownloading;
  // A completed accept (including a real idle timeout) proves the listener
  // is available, not that any batch was applied. Skipped turns don't count.
  final void Function(NativeCallStatus)? onListenerTurn;

  bool _recordDisconnect(Object error) {
    final notify = onListenerTurn;
    if (notify == null ||
        error is! GlobalSendNativeException ||
        !isNoteSyncConnectionError(error)) {
      return false;
    }
    notify(error.callStatus!);
    return true;
  }

  Future<void> _download(Future<void> Function() run) async {
    onDownloading?.call(true);
    try {
      await run();
    } finally {
      onDownloading?.call(false);
    }
  }

  final void Function(
    NativeInboundBatchSource source,
    NoteSyncCommitReceipt receipt,
  )?
  onVerified;
  final _proofs = <String, NoteSyncCommitReceipt?>{};
  final _proofKeys = <String, NoteSyncCommitKey>{};
  String? _proofEpoch;
  bool _reportedPartialTurn = false;

  String _address(NoteSyncCommitKey key) => jsonEncode(key.lookupAddress);

  Future<NativeBatchBusinessReceipt?> apply(String source, String batch) async {
    final confirmed = await _turns.run(source, batch, () {
      final inbox = androidTransport;
      return inbox == null
          ? _apply(source, batch)
          : inbox.withReceivesPaused(() => _apply(source, batch));
    });
    if (confirmed != null && confirmed.key.businessEpoch == _proofEpoch) {
      final key = noteSyncCommitKey(confirmed.key);
      _proofs[_address(key)] = NoteSyncCommitReceipt(
        key: key,
        receipt: confirmed.receipt,
      );
    }
    return confirmed;
  }

  Future<NativeBatchBusinessReceipt?> _apply(
    String source,
    String batch,
  ) async {
    final confirmed = await applyNoteSyncBatch(
      store: store,
      sourceReplicaId: source,
      batchId: batch,
      owner: client,
      sourceDeviceForReplica: (replica) async {
        // applyOnce is called only after a real miss of the business proof.
        // Historical receipts and repeated APPLY requests are not new work.
        onApplying?.call(replica, batch);
        final supplied = authenticatedSourceDevice;
        if (supplied != null) return supplied(replica, batch);
        return store
            .inboundSource(sourceReplicaId: replica, batchId: batch)
            ?.deviceId;
      },
      onCommitted: (actual) async {
        if (onVerified != null) {
          final origin = store.inboundSource(
            sourceReplicaId: source,
            batchId: batch,
          );
          if (origin != null) onVerified!(origin, actual);
        }
        await reconcileNoteSyncCommitted(
          sdk: sdk,
          store: store,
          client: client,
          actual: actual,
          catalogId: catalogId,
        );
      },
      acquireConfirmationEpoch: client.acquireEpochPin,
    );
    if (confirmed != null) {
      final actual = NoteSyncCommitReceipt(
        key: noteSyncCommitKey(confirmed.key),
        receipt: confirmed.receipt,
      );
      if (sdk.supportsContentHolds) {
        final proof = jsonDecode(utf8.decode(actual.receipt)) as Map;
        final conflict =
            proof['outcome'] == 'retainedConflict' ||
            (proof['transactions'] as List? ?? const []).any(
              (row) => (row as Map)['outcome'] == 'retainedConflict',
            );
        if (!conflict) {
          // Only the original SDK-confirmed business result releases this
          // in-flight owner. Active conflicts keep all related group bodies.
          NoteSyncContentHolds(store).ensure(
            NoteSyncContentHolds.receiptOwner(actual.key.toJson()),
            const [],
          );
        }
      }
    }
    return confirmed;
  }

  /// Fixed-throughSequence SDK pages include confirmed declarations too. Each
  /// original key is checked against actual business facts and the current epoch;
  /// one damaged/deferred batch does not suppress other available work.
  Stream<NoteSyncInboundResult> recoverReceived() async* {
    final inbox = androidTransport;
    if (inbox != null) await inbox.pauseReceives();
    try {
      yield* _recoverReceived();
    } finally {
      inbox?.resumeReceives();
    }
  }

  Stream<NoteSyncInboundResult> _recoverReceived() async* {
    final metadata = NoteSyncMetadata(sdk: sdk, store: store);
    await for (final row in metadata.recoverInbound()) {
      try {
        yield NoteSyncInboundResult(
          row.sourceReplicaId,
          row.batchId,
          await apply(row.sourceReplicaId, row.batchId),
          null,
        );
      } catch (error) {
        yield NoteSyncInboundResult(
          row.sourceReplicaId,
          row.batchId,
          null,
          error,
        );
      }
    }
  }

  /// One bounded accept, then asynchronous business work. All C callbacks only
  /// consult owned values or enqueue this call's IDs. Release the epoch pin
  /// before any owner RPC or download work, including when serve throws.
  Future<List<NoteSyncInboundResult>> serveOnce({
    required int acceptTimeoutMs,
    required int ioTimeoutMs,
    required int downloadConnectTimeoutMs,
    required int downloadHeaderTimeoutMs,
    required int downloadIdleTimeoutMs,
    required NativeKnownRevoked knownRevoked,
    required Future<void> Function(NativeBatchDownloadWork work) runDownload,
  }) async {
    if (!_canContinue) return const [];
    if (androidTransport != null) return _serveAndroidOnce(knownRevoked);
    final pending = <(String, String)>{};
    final received = <(String, String)>{};
    void onReceived(String source, String batch) {
      received.add((source, batch));
      pending.add((source, batch));
    }

    final missing = <String, NoteSyncCommitKey>{};
    final downloads = <int, NativeBatchDownloadWork>{};
    final windowsJobs = <int, NativeBatchDownloadJob>{};
    final results = <NoteSyncInboundResult>[];
    final pin = await client.acquireEpochPin();
    void closeDownloads() {
      Object? failure;
      StackTrace? failureStack;
      for (final entry in downloads.entries) {
        try {
          final windows = windowsJobs[entry.key];
          if (windows != null) {
            windows.close();
          } else {
            sdk.closeBatchDownloadWork(entry.value);
          }
        } catch (error, stack) {
          if (failure == null ||
              (_isRetryableReceiveError(failure) &&
                  !_isRetryableReceiveError(error))) {
            failure = error;
            failureStack = stack;
          }
        }
      }
      if (failure != null) Error.throwWithStackTrace(failure, failureStack!);
    }

    void offerDownload(NativeBatchDownloadWork work) {
      final existing = downloads[work.jobId];
      if (existing != null && existing != work) {
        throw StateError('重复的同步附件工作句柄');
      }
      downloads[work.jobId] = work;
    }

    return completeNoteSyncReceiveTurn(
      hasWork: () =>
          pending.isNotEmpty || missing.isNotEmpty || downloads.isNotEmpty,
      recordDisconnect: _recordDisconnect,
      onServed: () => onListenerTurn?.call(NativeCallStatus.ok),
      closeDownloads: closeDownloads,
      serve: () async {
        try {
          // Admission may expire while acquiring the business pin. The finally
          // below still releases it; no new native serve or download is started.
          if (!_canContinue) return false;
          if (_proofEpoch != pin.epoch) {
            _proofs.clear();
            _proofKeys.clear();
            _proofEpoch = pin.epoch;
          }
          NativeBatchBusinessReceipt? lookupApplication(
            NativeBatchApplicationKey requested,
          ) {
            final expected = NoteSyncCommitKey(
              applicationId: requested.applicationId,
              spaceId: requested.spaceId,
              replicaId: requested.replicaId,
              businessEpoch: pin.epoch,
              sourceReplicaId: requested.sourceReplicaId,
              batchId: requested.batchId,
              contentDigest: requested.contentDigest,
            );
            final address = _address(expected);
            if (!_proofs.containsKey(address)) {
              missing[address] = expected;
              return null;
            }
            final actual = _proofs[address];
            if (actual == null) {
              // APPLY queries do not repeat onReceived. A previously deferred
              // business application still needs another execution opportunity.
              pending.add((expected.sourceReplicaId, expected.batchId));
              return null;
            }
            final native = nativeNoteSyncReceipt(actual);
            final wanted = NativeBatchApplicationKey(
              applicationId: requested.applicationId,
              spaceId: requested.spaceId,
              replicaId: requested.replicaId,
              businessEpoch: pin.epoch,
              sourceReplicaId: requested.sourceReplicaId,
              batchId: requested.batchId,
              contentDigest: requested.contentDigest,
            );
            if (!wanted.matches(native.key)) {
              throw const GlobalSendNativeException(20);
            }
            return native;
          }

          if (appleListener case final apple?) {
            sdk.serveAppleBatchOnce(
              apple.createReceiveWork(store: store),
              acceptTimeoutMs: acceptTimeoutMs,
              ioTimeoutMs: ioTimeoutMs,
              knownRevoked: knownRevoked,
              onReceived: onReceived,
              lookupApplication: lookupApplication,
              onDownloadOffered: offerDownload,
              downloadConnectTimeoutMs: downloadConnectTimeoutMs,
              downloadHeaderTimeoutMs: downloadHeaderTimeoutMs,
              downloadIdleTimeoutMs: downloadIdleTimeoutMs,
            );
          } else {
            listener!.serveNext(
              center: center,
              store: store,
              groupId: groupId,
              acceptTimeoutMs: acceptTimeoutMs,
              ioTimeoutMs: ioTimeoutMs,
              knownRevoked: knownRevoked,
              onReceived: onReceived,
              lookupApplication: lookupApplication,
              onDownloadOffered: (job) {
                final work = job.toWork();
                final previous = windowsJobs[work.jobId];
                if (previous != null && !identical(previous, job)) {
                  throw StateError('重复的同步附件工作句柄');
                }
                windowsJobs[work.jobId] = job;
                offerDownload(work);
              },
              downloadConnectTimeoutMs: downloadConnectTimeoutMs,
              downloadHeaderTimeoutMs: downloadHeaderTimeoutMs,
              downloadIdleTimeoutMs: downloadIdleTimeoutMs,
            );
          }
          return true;
        } finally {
          await pin.release();
        }
      },
      prepare: () async {
        // A null is a real absence, not a failed lookup. Never cache lookup errors.
        for (final entry in missing.entries) {
          if (!_canContinue) break;
          final actual = await client.lookup(entry.value);
          if (actual == null) {
            _proofs[entry.key] = null;
            pending.add((entry.value.sourceReplicaId, entry.value.batchId));
          } else if (actual.key.businessEpoch != pin.epoch) {
            // Preserve the contradictory original fact for an explicit recovery
            // error; it must not be mistaken for absence after restoration.
            _proofs[entry.key] = actual;
          } else {
            // Business COMMIT can precede SDK confirmation after a crash. Complete
            // that confirmation before exposing the proof to the next C callback.
            pending.add((entry.value.sourceReplicaId, entry.value.batchId));
          }
        }
        for (final work in downloads.values) {
          if (!_canContinue) break;
          await _download(() => runDownload(work));
        }
      },
      applyPending: () async {
        for (final (source, batch) in pending) {
          if (!_canContinue) break;
          try {
            results.add(
              NoteSyncInboundResult(
                source,
                batch,
                await apply(source, batch),
                null,
                receivedOnListener: received.contains((source, batch)),
              ),
            );
          } catch (error) {
            results.add(NoteSyncInboundResult(source, batch, null, error));
          }
        }
        return results;
      },
    );
  }

  /// Android callbacks consult only the snapshot sent with this bounded serve.
  /// Release the actual business epoch pin before lookup, attachment download
  /// or application; no Java callback synchronously waits for the Note writer.
  Future<List<NoteSyncInboundResult>> _serveAndroidOnce(
    NativeKnownRevoked knownRevoked,
  ) async {
    final bridge = androidTransport!;
    // Admission precedes the epoch lease. A paused/busy opportunity holds no
    // business pin and can be stopped while a binding is being retired.
    final bindingId = androidBindingId!;
    final round = bridge.mobile.round;
    if (!bridge.mobile.allowDirect) {
      bridge.releaseReceiveInterest(bindingId);
      await Future<void>.delayed(const Duration(milliseconds: 250));
      return const [];
    }
    if (!bridge.windowReady &&
        !await bridge.prepareReceiveWindow(
          store.createDispatchWork(center: center),
        )) {
      bridge.releaseReceiveInterest(bindingId);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      return const [];
    }
    if (!bridge.canReceiveBinding(bindingId)) {
      await bridge.waitForReceiveTurn();
      return const [];
    }
    final pending = <(String, String)>{};
    final results = <NoteSyncInboundResult>[];
    NoteSyncEpochPin pin;
    try {
      pin = await client.acquireEpochPin();
    } catch (_) {
      bridge.releaseReceiveInterest(bindingId);
      rethrow;
    }
    Map? served;
    try {
      if (_proofEpoch != pin.epoch) {
        _proofs.clear();
        _proofKeys.clear();
        _proofEpoch = pin.epoch;
      }
      served = await bridge.serve(
        bindingId: bindingId,
        epoch: pin.epoch,
        proofs: [
          for (final entry in _proofs.entries)
            {
              'key': androidSyncCommitKey(
                entry.value?.key ?? _proofKeys[entry.key]!,
              ),
              'receipt': entry.value?.receipt,
            },
        ],
      );
    } on GlobalSendNativeException catch (error) {
      // A channel failure before the native turn returned has no batch or
      // download callbacks. A later accept can recover the listener itself.
      if (_recordDisconnect(error)) return const [];
      rethrow;
    } finally {
      bridge.releaseReceiveInterest(bindingId);
      await pin.release();
    }
    // Admission can change while acquiring the pin. The bridge never waits
    // behind a pause with that pin held; defer this opportunity after release.
    if (served == null) return const [];
    final problem = served['error'] as Map?;
    final status = problem?['status'];
    final connectionError = status is int
        ? GlobalSendNativeException(status)
        : null;
    if (problem == null) {
      onListenerTurn?.call(NativeCallStatus.ok);
    } else if (connectionError != null &&
        (served['received'] as List).isEmpty &&
        (served['lookups'] as List).isEmpty &&
        (served['jobs'] as List).isEmpty &&
        _recordDisconnect(connectionError)) {
      return const [];
    }
    for (final row in served['received'] as List) {
      pending.add((
        (row as Map)['sourceReplicaId'] as String,
        row['batchId'] as String,
      ));
    }
    final received = pending.toSet();
    final jobs = (served['jobs'] as List).cast<int>();
    Object? failure;
    StackTrace? failureStack;
    try {
      for (final row in served['lookups'] as List) {
        final key = androidSyncReadCommitKey(row as Map);
        final address = _address(key);
        // A failed lookup throws, never cache it as an absent receipt.
        final actual = await client.lookup(key);
        _proofKeys[address] = key;
        _proofs[address] = actual;
        pending.add((key.sourceReplicaId, key.batchId));
      }
      for (final id in jobs) {
        await _download(
          () => bridge.runDownload(
            id,
            store.createDispatchWork(center: center),
            groupId,
          ),
        );
      }
    } catch (error, stack) {
      failure = error;
      failureStack = stack;
    } finally {
      // Every offered Java job remains owned until its real run has settled;
      // a close failure stays registered for the transport's final drain.
      for (final id in jobs) {
        try {
          await bridge.closeDownload(id);
        } catch (error, stack) {
          if (failure == null ||
              (_isRetryableReceiveError(failure) &&
                  !_isRetryableReceiveError(error))) {
            failure = error;
            failureStack = stack;
          }
        }
      }
    }
    for (final (source, batch) in pending) {
      try {
        results.add(
          NoteSyncInboundResult(
            source,
            batch,
            await apply(source, batch),
            null,
            receivedOnListener: received.contains((source, batch)),
          ),
        );
      } catch (error) {
        results.add(NoteSyncInboundResult(source, batch, null, error));
      }
    }
    try {
      if (failure != null) Error.throwWithStackTrace(failure, failureStack!);
      if ((served['received'] as List).isNotEmpty || jobs.isNotEmpty) {
        bridge.mobile.extendDirect(round);
      }
      if (problem != null) {
        if (connectionError != null) throw connectionError;
        throw StateError('Android 同步连接未完成');
      }
    } catch (error, stack) {
      // Never log the exception, wire map, address or any user identifiers.
      if (!_reportedPartialTurn) {
        _reportedPartialTurn = true;
        debugPrint(
          'NoteRX partial served=${connectionError?.status ?? 0} jobs=${jobs.length} '
          'lookups=${(served['lookups'] as List).length} '
          'received=${(served['received'] as List).length} '
          'committed=${results.where((r) => r.receipt != null).length}',
        );
      }
      if (results.isEmpty) rethrow;
      throw NoteSyncReceiveFailure(error, stack, results);
    }
    // Hand back only this successful listener turn's authenticated identity.
    // The execution owner still requires its matching direct source and receipt.
    // Optional evidence must never invalidate an otherwise completed receive.
    try {
      final members = served['checkedMembers'] as List? ?? const [];
      for (final peer in members.cast<Map>()) {
        knownRevoked(
          NativeLinkEndpoint(
            deviceId: peer['deviceId'] as String,
            applicationId: peer['applicationId'] as String,
            installationId: peer['installationId'] as String,
          ),
        );
      }
    } catch (_) {}
    return List.unmodifiable(results);
  }
}
