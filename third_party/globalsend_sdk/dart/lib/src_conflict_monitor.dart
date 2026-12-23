part of 'globalsend_native.dart';

final class _WindowsConflictMonitorOptions extends Struct {
  @UintPtr()
  external int structSize;
  @Uint64()
  external int store;
  external _IdentityView catalog;
  external _IdentityView application;
  external _IdentityView space;
  external _IdentityView suffix;
  @UintPtr()
  external int approvedProcessHandle;
}

final class _WindowsFolderConflictMonitorOptions extends Struct {
  @UintPtr()
  external int structSize;
  @Uint64()
  external int watch;
  @Uint64()
  external int store;
  external _IdentityView application;
  external _IdentityView space;
  external _IdentityView suffix;
  @UintPtr()
  external int approvedProcessHandle;
}

/// In-process worker ticket, not a credential for the external monitor process.
final class NativeConflictMonitorWork {
  const NativeConflictMonitorWork._(this._handle);
  final int _handle;
}

typedef NativeConflictApprovalRequest = ({
  int id,
  String spaceId,
  int processId,
  String executable,
});

final class NativeConflictApprovalWork {
  const NativeConflictApprovalWork._(this._handle);
  final int _handle;
}

/// One live consent listener for this local provider. It holds requests but
/// grants no read permission until the provider's own user interaction does.
final class NativeWindowsConflictApproval {
  NativeWindowsConflictApproval._(this._library, this._handle);
  final DynamicLibrary _library;
  final int _handle;
  bool _closed = false;

  NativeConflictApprovalWork toWork() {
    _requireLive();
    return NativeConflictApprovalWork._(_handle);
  }

  void _requireLive() {
    if (_closed) throw StateError('Conflict approval broker is closed');
  }

  /// Call from the explicit approval action. Use the process handle inside
  /// this synchronous callback; the SDK closes the temporary handle on return.
  T withApprovedProcess<T>(int requestId, T Function(int handle) use) {
    _requireLive();
    final claim = _library
        .lookupFunction<
          Int32 Function(Uint64, Uint64, Pointer<UintPtr>),
          int Function(int, int, Pointer<UintPtr>)
        >('gs_conflict_approval_claim_windows');
    final closeHandle = DynamicLibrary.open(
      'kernel32.dll',
    ).lookupFunction<Int32 Function(UintPtr), int Function(int)>('CloseHandle');
    return using((a) {
      final process = a<UintPtr>();
      _textCheck(claim(_handle, requestId, process));
      try {
        return use(process.value);
      } finally {
        closeHandle(process.value);
      }
    });
  }

  /// A missing endpoint declines. The provider revokes a monitor whose
  /// approved endpoint could not be handed to the waiting process.
  void finish(int requestId, {String? applicationId, String? pipeSuffix}) {
    _requireLive();
    _finishConflictApproval(
      _library,
      _handle,
      requestId,
      applicationId,
      pipeSuffix,
    );
  }

  void close() {
    if (_closed) return;
    final close = _library
        .lookupFunction<Int32 Function(Uint64), int Function(int)>(
          'gs_conflict_approval_close_windows',
        );
    _textCheck(close(_handle));
    _closed = true;
  }
}

void _finishConflictApproval(
  DynamicLibrary library,
  int handle,
  int requestId,
  String? applicationId,
  String? pipeSuffix,
) {
  if ((applicationId == null) != (pipeSuffix == null)) {
    throw ArgumentError('An approved endpoint needs both fields');
  }
  final finish = library
      .lookupFunction<
        Int32 Function(Uint64, Uint64, _IdentityView, _IdentityView),
        int Function(int, int, _IdentityView, _IdentityView)
      >('gs_conflict_approval_finish_windows');
  using((a) {
    final app = applicationId == null
        ? a<_IdentityView>().ref
        : _batchText(applicationId, a);
    final suffix = pipeSuffix == null
        ? a<_IdentityView>().ref
        : _batchText(pipeSuffix, a);
    _textCheck(finish(handle, requestId, app, suffix));
  });
}

final class NativeWindowsConflictMonitor {
  NativeWindowsConflictMonitor._(this._library, this._handle);
  final DynamicLibrary _library;
  final int _handle;
  bool _closed = false;

  NativeConflictMonitorWork toWork() {
    if (_closed) throw StateError('Conflict monitor is closed');
    return NativeConflictMonitorWork._(_handle);
  }

  /// Revoke the process grant and wake the serving worker. Drain that worker
  /// before closing the original store.
  void close() {
    if (_closed) return;
    final close = _library
        .lookupFunction<Int32 Function(Uint64), int Function(int)>(
          'gs_conflict_monitor_close_windows',
        );
    _textCheck(close(_handle));
    _closed = true;
  }
}

bool _supportsWindowsConflictMonitor(DynamicLibrary library) =>
    (library.lookupFunction<Uint64 Function(), int Function()>(
          'gs_sdk_features',
        )() &
        (1 << 46)) !=
    0;

bool _supportsWindowsFolderConflictMonitor(DynamicLibrary library) =>
    library.lookupFunction<Uint32 Function(), int Function()>(
          'gs_sdk_abi_version',
        )() >=
        0x00010058 &&
    _supportsWindowsConflictMonitor(library) &&
    (library.lookupFunction<Uint64 Function(), int Function()>(
              'gs_sdk_features',
            )() &
            (1 << 61)) !=
        0;

extension GlobalSendWindowsConflictMonitor on GlobalSendNative {
  bool get supportsWindowsConflictMonitor =>
      _supportsWindowsConflictMonitor(_library);
  bool get supportsWindowsFolderConflictMonitor =>
      _supportsWindowsFolderConflictMonitor(_library);
  bool get supportsWindowsConflictApproval =>
      abiVersion >= 0x0001005b && supportsWindowsConflictMonitor;

  /// Finish a request on the provider's worker. Pipe acknowledgement can block.
  void finishWindowsConflictApproval(
    NativeConflictApprovalWork work,
    int requestId, {
    String? applicationId,
    String? pipeSuffix,
  }) {
    if (!supportsWindowsConflictApproval) {
      throw const GlobalSendNativeException(4);
    }
    _finishConflictApproval(
      _library,
      work._handle,
      requestId,
      applicationId,
      pipeSuffix,
    );
  }

  NativeWindowsConflictApproval openWindowsConflictApproval() {
    if (!supportsWindowsConflictApproval) {
      throw const GlobalSendNativeException(4);
    }
    final open = _library
        .lookupFunction<
          Int32 Function(Pointer<Uint64>),
          int Function(Pointer<Uint64>)
        >('gs_conflict_approval_open_windows');
    return using((a) {
      final handle = a<Uint64>();
      _textCheck(open(handle));
      return NativeWindowsConflictApproval._(_library, handle.value);
    });
  }

  /// Wait off the UI isolate. An idle accept is null; other failures retain
  /// their native status. Only one unresolved request can own the lane.
  NativeConflictApprovalRequest? receiveWindowsConflictApproval(
    NativeConflictApprovalWork work, {
    int timeoutMs = 60000,
  }) {
    if (!supportsWindowsConflictApproval) {
      throw const GlobalSendNativeException(4);
    }
    if (timeoutMs < 1 || timeoutMs > 60000) {
      throw RangeError.range(timeoutMs, 1, 60000, 'timeoutMs');
    }
    final receive = _library
        .lookupFunction<
          Int32 Function(
            Uint64,
            Int32,
            Pointer<Uint64>,
            Pointer<Void>,
            Pointer<NativeFunction<_MetadataSinkC>>,
          ),
          int Function(
            int,
            int,
            Pointer<Uint64>,
            Pointer<Void>,
            Pointer<NativeFunction<_MetadataSinkC>>,
          )
        >('gs_conflict_approval_receive_windows');
    return using((a) {
      final request = a<Uint64>();
      try {
        final value = _readMetadata(
          (sink) => receive(work._handle, timeoutMs, request, nullptr, sink),
        )!;
        return (
          id: request.value,
          spaceId: value['spaceId'] as String,
          processId: value['processId'] as int,
          executable: value['executable'] as String,
        );
      } on GlobalSendNativeException catch (error) {
        if (error.callStatus == NativeCallStatus.deadlineExceeded) return null;
        rethrow;
      }
    });
  }

  /// Handle a single connection on a background isolate. Listen again after
  /// idle timeout or a rejected connection; stop after closure or revocation.
  NativeCallStatus serveWindowsConflictMonitor(
    NativeConflictMonitorWork work, {
    int acceptTimeoutMs = 30000,
  }) {
    if (!supportsWindowsConflictMonitor)
      throw const GlobalSendNativeException(4);
    final serve = _library
        .lookupFunction<Int32 Function(Uint64, Int32), int Function(int, int)>(
          'gs_conflict_monitor_serve_windows',
        );
    if (acceptTimeoutMs < 1 || acceptTimeoutMs > 60000) {
      throw RangeError.range(acceptTimeoutMs, 1, 60000, 'acceptTimeoutMs');
    }
    final status = serve(work._handle, acceptTimeoutMs);
    if (status < 0 || status >= NativeCallStatus.values.length) {
      throw GlobalSendNativeException(status);
    }
    return NativeCallStatus.values[status];
  }
}

extension NativeBatchWindowsConflictMonitor on NativeBatchStore {
  /// The watch and this store must be bound to the same original folder.
  /// The provider approves the exact process handle before calling this.
  NativeWindowsConflictMonitor openWindowsFolderConflictMonitor(
    NativeWindowsFolderWatch watch, {
    required String applicationId,
    required String pipeSuffix,
    required int approvedProcessHandle,
  }) {
    _requireLive();
    final folder = watch.toWork();
    final library = _api.library;
    if (!_supportsWindowsFolderConflictMonitor(library)) {
      throw const GlobalSendNativeException(4);
    }
    final open = library
        .lookupFunction<
          Int32 Function(
            Pointer<_WindowsFolderConflictMonitorOptions>,
            Pointer<Uint64>,
          ),
          int Function(
            Pointer<_WindowsFolderConflictMonitorOptions>,
            Pointer<Uint64>,
          )
        >('gs_conflict_monitor_open_folder_windows');
    return using((a) {
      final options = a<_WindowsFolderConflictMonitorOptions>();
      options.ref
        ..structSize = sizeOf<_WindowsFolderConflictMonitorOptions>()
        ..watch = folder._handle
        ..store = _handle
        ..application = _batchText(applicationId, a)
        ..space = _batchText(folder._spaceId, a)
        ..suffix = _batchText(pipeSuffix, a)
        ..approvedProcessHandle = approvedProcessHandle;
      final out = a<Uint64>();
      _textCheck(open(options, out));
      return NativeWindowsConflictMonitor._(library, out.value);
    });
  }

  /// Call only after the host approved this process for monitoring this exact
  /// application/space. Pass an OS handle from the host's approval boundary,
  /// never a PID or handle supplied by the requesting process.
  NativeWindowsConflictMonitor openWindowsConflictMonitor({
    required String catalogId,
    required String applicationId,
    required String spaceId,
    required String pipeSuffix,
    required int approvedProcessHandle,
  }) {
    _requireLive();
    final library = _api.library;
    if (!_supportsWindowsConflictMonitor(library))
      throw const GlobalSendNativeException(4);
    final open = library
        .lookupFunction<
          Int32 Function(
            Pointer<_WindowsConflictMonitorOptions>,
            Pointer<Uint64>,
          ),
          int Function(Pointer<_WindowsConflictMonitorOptions>, Pointer<Uint64>)
        >('gs_conflict_monitor_open_windows');
    return using((a) {
      final options = a<_WindowsConflictMonitorOptions>();
      options.ref
        ..structSize = sizeOf<_WindowsConflictMonitorOptions>()
        ..store = _handle
        ..catalog = _batchText(catalogId, a)
        ..application = _batchText(applicationId, a)
        ..space = _batchText(spaceId, a)
        ..suffix = _batchText(pipeSuffix, a)
        ..approvedProcessHandle = approvedProcessHandle;
      final out = a<Uint64>();
      _textCheck(open(options, out));
      return NativeWindowsConflictMonitor._(library, out.value);
    });
  }
}
