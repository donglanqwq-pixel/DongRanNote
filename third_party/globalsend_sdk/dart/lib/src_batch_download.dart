part of 'globalsend_native.dart';

/// Only these process-local IDs may cross to another isolate. The receiving
/// isolate must load the same DLL in the same process. Keep the original center,
/// store and job open until the worker has returned; do not send their wrappers,
/// DynamicLibrary or callbacks. This record is not persistent across restarts.
typedef NativeBatchDownloadWork = ({int jobId, int centerId});

typedef NativeBatchDownloadInfo = ({
  String batchId,
  NativeLinkEndpoint source,
  String sourceReplicaId,
  String targetSpaceId,
});

final class _BatchDownloadIdentifier extends Struct {
  @Uint32()
  external int length;
  @Array(128)
  external Array<Uint8> bytes;

  String read() {
    if (length <= 0 || length > 128) {
      throw const GlobalSendNativeException(3);
    }
    return utf8.decode([for (var i = 0; i < length; i++) bytes[i]]);
  }
}

final class _BatchDownloadInfo extends Struct {
  @UintPtr()
  external int structSize;
  external _BatchDownloadIdentifier batch;
  external _BatchDownloadIdentifier device;
  external _BatchDownloadIdentifier app;
  external _BatchDownloadIdentifier installation;
  external _BatchDownloadIdentifier replica;
  external _BatchDownloadIdentifier space;

  NativeBatchDownloadInfo read() => (
    batchId: batch.read(),
    source: NativeLinkEndpoint(
      deviceId: device.read(),
      applicationId: app.read(),
      installationId: installation.read(),
    ),
    sourceReplicaId: replica.read(),
    targetSpaceId: space.read(),
  );
}

enum NativeBatchDownloadPhase { queued, running, settled }

typedef NativeBatchDownloadProgress = ({
  NativeBatchDownloadPhase phase,
  int terminalStatus,
  bool cancelRequested,
  int totalBytes,
  int writtenBytes,
  int reusedBytes,
  int totalAttachments,
  int verifiedAttachments,
});

final class _BatchDownloadProgress extends Struct {
  @UintPtr()
  external int structSize;
  @Uint64()
  external int totalBytes;
  @Uint64()
  external int writtenBytes;
  @Uint64()
  external int reusedBytes;
  @Uint64()
  external int totalAttachments;
  @Uint64()
  external int verifiedAttachments;
  @Int32()
  external int phase;
  @Int32()
  external int terminalStatus;
  @Uint32()
  external int cancelRequested;

  NativeBatchDownloadProgress read() => (
    phase: NativeBatchDownloadPhase.values[phase],
    terminalStatus: terminalStatus,
    cancelRequested: cancelRequested != 0,
    totalBytes: totalBytes,
    writtenBytes: writtenBytes,
    reusedBytes: reusedBytes,
    totalAttachments: totalAttachments,
    verifiedAttachments: verifiedAttachments,
  );
}

extension GlobalSendBatchDownloadProgress on GlobalSendNative {
  bool get supportsBatchDownloadProgress =>
      abiVersion >> 16 == 1 &&
      abiVersion >= 0x00010028 &&
      (featureBits & 137438953472) != 0 &&
      _library.providesSymbol('gs_batch_download_get_progress');

  bool get supportsBatchDownloadInfo =>
      supportsBatchDownloadProgress &&
      abiVersion >= 0x00010029 &&
      _library.providesSymbol('gs_batch_download_get_info');

  bool get supportsCancelFileDownload =>
      supportsBatchDownloadInfo &&
      abiVersion >= 0x0001002a &&
      _library.providesSymbol('gs_batch_download_cancel_file');

  /// Cancel the original ordinary file batch, not just this attempt. Call on
  /// the owner's executor and retry BUSY; it does not wait for the network.
  void cancelFileDownload(int jobId) {
    if (!supportsCancelFileDownload) throw const GlobalSendNativeException(4);
    _unsigned(jobId, 'jobId');
    final cancel = _library
        .lookupFunction<Int32 Function(Uint64), int Function(int)>(
          'gs_batch_download_cancel_file',
        );
    _textCheck(cancel(jobId));
  }

  /// Signed source and stable batch identifiers, copied from the original
  /// offer. Does not read the disk, network or remote paths.
  NativeBatchDownloadInfo batchDownloadInfo(int jobId) {
    if (!supportsBatchDownloadInfo) throw const GlobalSendNativeException(4);
    _unsigned(jobId, 'jobId');
    final query = _library
        .lookupFunction<
          Int32 Function(Uint64, Pointer<_BatchDownloadInfo>),
          int Function(int, Pointer<_BatchDownloadInfo>)
        >('gs_batch_download_get_info');
    return using((arena) {
      final output = arena<_BatchDownloadInfo>();
      output.ref.structSize = sizeOf<_BatchDownloadInfo>();
      _textCheck(query(jobId, output));
      return output.ref.read();
    });
  }

  /// Read a process-local job's counters from the owner isolate while the
  /// worker runs. This never calls the network, disk or a host callback.
  /// Written bytes are not a received/applied receipt.
  NativeBatchDownloadProgress batchDownloadProgress(int jobId) {
    if (!supportsBatchDownloadProgress) {
      throw const GlobalSendNativeException(4);
    }
    _unsigned(jobId, 'jobId');
    final query = _library
        .lookupFunction<
          Int32 Function(Uint64, Pointer<_BatchDownloadProgress>),
          int Function(int, Pointer<_BatchDownloadProgress>)
        >('gs_batch_download_get_progress');
    return using((arena) {
      final output = arena<_BatchDownloadProgress>();
      output.ref.structSize = sizeOf<_BatchDownloadProgress>();
      _textCheck(query(jobId, output));
      return output.ref.read();
    });
  }
}

/// Runs synchronously on the listener's serving thread, before serveNext returns.
/// Enqueue/deduplicate the job here; start its work only after serveNext returns.
typedef NativeBatchDownloadOffered = void Function(NativeBatchDownloadJob job);

typedef _BatchDownloadOfferedC = Void Function(Pointer<Void>, Uint64);

final class _BatchDownloadConfig extends Struct {
  @UintPtr()
  external int structSize;
  external Pointer<Void> context;
  external Pointer<NativeFunction<_BatchDownloadOfferedC>> offered;
  @Uint32()
  external int connectTimeoutMs;
  @Uint32()
  external int headerTimeoutMs;
  @Uint32()
  external int idleTimeoutMs;
}

extension GlobalSendWindowsBatchDownloads on GlobalSendNative {
  bool get supportsWindowsBatchDownloads =>
      abiVersion >= 0x00010017 &&
      supportsWindowsBatchReceiver &&
      (featureBits & 33554432) != 0 &&
      _library.providesSymbol(
        'gs_center_serve_batch_with_downloads_windows_once',
      ) &&
      _library.providesSymbol('gs_batch_download_run_windows') &&
      _library.providesSymbol('gs_batch_download_cancel_windows') &&
      _library.providesSymbol('gs_batch_download_close_windows') &&
      _library.providesSymbol('gs_batch_download_notify_revoked_windows');

  bool get supportsWindowsBatchDownloadListener =>
      supportsWindowsBatchDownloads &&
      supportsWindowsBatchListener &&
      _library.providesSymbol(
        'gs_batch_listener_serve_with_downloads_windows_once',
      );

  /// Execute on a background isolate after the listener's serve returns. The
  /// callback belongs to THIS isolate and is called only on this calling thread.
  /// Success publishes attachment bodies; it is not a received/applied receipt.
  /// Re-send the original RECEIVE to obtain durable receipt. Does not close jobs.
  void runWindowsBatchDownloadWork(
    NativeBatchDownloadWork work,
    NativeKnownRevoked knownRevoked,
  ) {
    _requireWindowsBatchDownloads();
    _unsigned(work.jobId, 'jobId');
    _unsigned(work.centerId, 'centerId');
    final run = _library
        .lookupFunction<
          Int32 Function(
            Uint64,
            Uint64,
            Pointer<Void>,
            Pointer<NativeFunction<_KnownRevokedC>>,
          ),
          int Function(
            int,
            int,
            Pointer<Void>,
            Pointer<NativeFunction<_KnownRevokedC>>,
          )
        >('gs_batch_download_run_windows');
    _withBatchRevocation(knownRevoked, (revoked, rethrowFailure) {
      final status = run(work.jobId, work.centerId, nullptr, revoked);
      rethrowFailure();
      _textCheck(status);
    });
  }

  /// Signal a worker without waiting. The job still needs explicit close.
  void cancelWindowsBatchDownloadWork(NativeBatchDownloadWork work) =>
      _controlWindowsBatchDownload(
        work.jobId,
        'gs_batch_download_cancel_windows',
      );

  /// Close after the worker returns. BUSY retains ownership with the caller.
  void closeWindowsBatchDownloadWork(NativeBatchDownloadWork work) =>
      _controlWindowsBatchDownload(
        work.jobId,
        'gs_batch_download_close_windows',
      );

  void _controlWindowsBatchDownload(int jobId, String operation) {
    _requireWindowsBatchDownloads();
    _unsigned(jobId, 'jobId');
    final call = _library
        .lookupFunction<Int32 Function(Uint64), int Function(int)>(operation);
    _textCheck(call(jobId));
  }

  /// Feed a verified revocation from the host's trust event handler. Future
  /// knownRevoked callbacks must continue reporting it. Returns cancelled jobs.
  int notifyWindowsBatchDownloadRevoked(
    String instanceId,
    NativeLinkEndpoint member,
  ) {
    _requireWindowsBatchDownloads();
    final notify = _library
        .lookupFunction<
          Int32 Function(
            _IdentityView,
            Pointer<_LinkEndpoint>,
            Pointer<UintPtr>,
          ),
          int Function(_IdentityView, Pointer<_LinkEndpoint>, Pointer<UintPtr>)
        >('gs_batch_download_notify_revoked_windows');
    return using((arena) {
      final count = arena<UintPtr>();
      _textCheck(
        notify(
          _linkString(instanceId, _identityMaxIdBytes, arena),
          _linkEndpoint(member, arena),
          count,
        ),
      );
      return count.value;
    });
  }

  void _requireWindowsBatchDownloads() {
    if (!supportsWindowsBatchDownloads) {
      throw GlobalSendNativeException(NativeCallStatus.notSupported.index);
    }
  }
}

extension GlobalSendBatchDownloads on GlobalSendNative {
  bool get supportsBatchDownloads =>
      abiVersion >> 16 == 1 &&
      abiVersion >= 0x0001001b &&
      (featureBits & (33554432 | 536870912 | 9007199254740992)) != 0 &&
      supportsProviderBatch &&
      _library.providesSymbol('gs_batch_download_run') &&
      _library.providesSymbol('gs_batch_download_cancel') &&
      _library.providesSymbol('gs_batch_download_close') &&
      _library.providesSymbol('gs_batch_download_notify_revoked');

  /// Execute on a background isolate after the listener's serve returns. The
  /// callback belongs to THIS isolate and is called only on this calling thread.
  /// Success publishes attachment bodies; it is not a received/applied receipt.
  /// Re-send the original RECEIVE to obtain durable receipt. Does not close jobs.
  void runBatchDownloadWork(
    NativeBatchDownloadWork work,
    NativeKnownRevoked knownRevoked,
  ) {
    _requireBatchDownloads();
    _unsigned(work.jobId, 'jobId');
    _unsigned(work.centerId, 'centerId');
    final run = _library
        .lookupFunction<
          Int32 Function(
            Uint64,
            Uint64,
            Pointer<Void>,
            Pointer<NativeFunction<_KnownRevokedC>>,
          ),
          int Function(
            int,
            int,
            Pointer<Void>,
            Pointer<NativeFunction<_KnownRevokedC>>,
          )
        >('gs_batch_download_run');
    _withBatchRevocation(knownRevoked, (revoked, rethrowFailure) {
      final status = run(work.jobId, work.centerId, nullptr, revoked);
      rethrowFailure();
      _textCheck(status);
    });
  }

  /// Signal a worker without waiting. The job still needs explicit close.
  void cancelBatchDownloadWork(NativeBatchDownloadWork work) =>
      _controlBatchDownload(work.jobId, 'gs_batch_download_cancel');

  /// Close after the worker returns. BUSY retains ownership with the caller.
  void closeBatchDownloadWork(NativeBatchDownloadWork work) =>
      _controlBatchDownload(work.jobId, 'gs_batch_download_close');

  void _controlBatchDownload(int jobId, String operation) {
    _requireBatchDownloads();
    _unsigned(jobId, 'jobId');
    final call = _library
        .lookupFunction<Int32 Function(Uint64), int Function(int)>(operation);
    _textCheck(call(jobId));
  }

  /// Feed a verified revocation from the host's trust event handler. Future
  /// knownRevoked callbacks must continue reporting it. Returns cancelled jobs.
  int notifyBatchDownloadRevoked(String instanceId, NativeLinkEndpoint member) {
    _requireBatchDownloads();
    final notify = _library
        .lookupFunction<
          Int32 Function(
            _IdentityView,
            Pointer<_LinkEndpoint>,
            Pointer<UintPtr>,
          ),
          int Function(_IdentityView, Pointer<_LinkEndpoint>, Pointer<UintPtr>)
        >('gs_batch_download_notify_revoked');
    return using((arena) {
      final count = arena<UintPtr>();
      _textCheck(
        notify(
          _linkString(instanceId, _identityMaxIdBytes, arena),
          _linkEndpoint(member, arena),
          count,
        ),
      );
      return count.value;
    });
  }

  void _requireBatchDownloads() {
    if (!supportsBatchDownloads) {
      throw GlobalSendNativeException(NativeCallStatus.notSupported.index);
    }
  }
}

/// Owns a runtime job in this process. Matching offers can refer to the same
/// jobId: the host deduplicates ownership and closes once after worker settlement.
/// No finalizer or implicit close runs; neither close nor cancel deletes bytes.
final class NativeBatchDownloadJob {
  NativeBatchDownloadJob._(this._core, this._jobId, this._centerId);

  final GlobalSendNative _core;
  final int _jobId;
  final int _centerId;
  bool _closed = false;

  bool get isClosed => _closed;

  NativeBatchDownloadWork toWork() {
    _requireLive();
    return (jobId: _jobId, centerId: _centerId);
  }

  NativeBatchDownloadProgress progress() {
    _requireLive();
    return _core.batchDownloadProgress(_jobId);
  }

  NativeBatchDownloadInfo info() {
    _requireLive();
    return _core.batchDownloadInfo(_jobId);
  }

  /// Nonblocking cancellation. Keep the job alive until the worker returns.
  void cancel() {
    _requireLive();
    if (_core.supportsBatchDownloads) {
      _core.cancelBatchDownloadWork(toWork());
    } else {
      _core.cancelWindowsBatchDownloadWork(toWork());
    }
  }

  /// Durable cancellation. This wrapper still needs to be closed separately.
  void cancelFile() {
    _requireLive();
    _core.cancelFileDownload(_jobId);
  }

  /// BUSY preserves this wrapper and native handle. Retry after the active run
  /// returns. Successful repeated close on this wrapper is a no-op.
  void close() {
    if (_closed) return;
    if (_core.supportsBatchDownloads) {
      _core.closeBatchDownloadWork(toWork());
    } else {
      _core.closeWindowsBatchDownloadWork(toWork());
    }
    _closed = true;
  }

  void _requireLive() {
    if (_closed) throw StateError('Batch download job is closed');
  }
}

T _withBatchDownloadConfig<T>(
  GlobalSendNative core,
  int centerId,
  Arena arena,
  NativeBatchDownloadOffered onOffered,
  int connectTimeoutMs,
  int headerTimeoutMs,
  int idleTimeoutMs,
  T Function(Pointer<_BatchDownloadConfig>) run,
) {
  Object? failure;
  StackTrace? stack;
  final failedJobs = <NativeBatchDownloadJob>[];
  final callback = NativeCallable<_BatchDownloadOfferedC>.isolateLocal((
    Pointer<Void> _,
    int id,
  ) {
    final job = NativeBatchDownloadJob._(core, id, centerId);
    if (failure != null) {
      failedJobs.add(job);
      return;
    }
    try {
      onOffered(job);
    } catch (error, trace) {
      failure = error;
      stack = trace;
      failedJobs.add(job);
    }
  });
  try {
    final config = arena<_BatchDownloadConfig>();
    config.ref
      ..structSize = sizeOf<_BatchDownloadConfig>()
      ..context = nullptr
      ..offered = callback.nativeFunction
      ..connectTimeoutMs = connectTimeoutMs
      ..headerTimeoutMs = headerTimeoutMs
      ..idleTimeoutMs = idleTimeoutMs;
    final result = run(config);
    if (failure != null) Error.throwWithStackTrace(failure!, stack!);
    return result;
  } finally {
    callback.close();
    for (final job in failedJobs) {
      try {
        job.close();
      } catch (_) {
        // A duplicate of an already running job can be BUSY. Its original owner
        // retains responsibility; never replace the original callback failure.
      }
    }
  }
}
