part of 'globalsend_native.dart';

enum NativeFolderWatchSignal { dirty, overflow }

enum NativeFolderHistoryWork { idle, retained, atCapacity, deferred }

typedef NativeFolderActiveConflict = ({String path, bool hasMore});
typedef _ActiveFolderConflict = Void Function(
  Pointer<Void>,
  _IdentityView,
  Int32,
);
typedef _FolderReviewJson = Void Function(Pointer<Void>, _IdentityView);

/// Send only to a worker isolate in the same process. The host owns the
/// watcher, approved folder and serialized scan/apply executor.
final class NativeFolderWatchWork {
  const NativeFolderWatchWork._(this._handle, this._spaceId);
  final int _handle;
  final String _spaceId;
}

final class NativeWindowsFolderWatch {
  NativeWindowsFolderWatch._(this._handle, this._spaceId, this._release);
  final int _handle;
  final String _spaceId;
  final int Function(int) _release;
  bool _closed = false;

  NativeFolderWatchWork toWork() {
    if (_closed) throw StateError('Folder watch is closed');
    return NativeFolderWatchWork._(_handle, _spaceId);
  }

  void close() {
    if (_closed) return;
    _textCheck(_release(_handle));
    _closed = true;
  }
}

extension GlobalSendWindowsFolderWatch on GlobalSendNative {
  bool get supportsWindowsFolderWatch => (featureBits & (1 << 47)) != 0;
  bool get supportsWindowsFolderLocalResolution =>
      abiVersion >= 0x0001004f && (featureBits & (1 << 61)) != 0;
  bool get supportsWindowsFolderTextPolicy =>
      abiVersion >= 0x00010050 && (featureBits & (1 << 62)) != 0;
  bool get supportsWindowsFolderRules =>
      abiVersion >= 0x0001007b &&
      supportsWindowsFolderTextPolicy &&
      _library.providesSymbol('gs_folder_watch_set_rules_windows');

  /// Replace local rules on the original folder executor; queued work is kept.
  void setWindowsFolderRules(NativeFolderWatchWork work, String rulesJson) {
    if (!supportsWindowsFolderRules) throw const GlobalSendNativeException(4);
    final setRules = _library
        .lookupFunction<
          Int32 Function(Uint64, _IdentityView),
          int Function(int, _IdentityView)
        >('gs_folder_watch_set_rules_windows');
    using(
      (arena) =>
          _textCheck(setRules(work._handle, _folderText(rulesJson, arena))),
    );
  }

  bool get supportsWindowsObservedHistory =>
      abiVersion >= 0x0001006b && supportsWindowsFolderWatch;

  /// Reads the pending review, or previews metadata once on the original worker.
  String readWindowsFolderReview(
    NativeFolderWatchWork work, {
    required bool scan,
  }) {
    if (!supportsWindowsFolderRules ||
        !_library.providesSymbol('gs_folder_watch_read_changes_windows')) {
      throw const GlobalSendNativeException(4);
    }
    final read = _library
        .lookupFunction<
          Int32 Function(
            Uint64,
            Int32,
            Pointer<Void>,
            Pointer<NativeFunction<_FolderReviewJson>>,
          ),
          int Function(
            int,
            int,
            Pointer<Void>,
            Pointer<NativeFunction<_FolderReviewJson>>,
          )
        >('gs_folder_watch_read_changes_windows');
    String? result;
    final errors = _FolderCallbackErrors();
    final callback = NativeCallable<_FolderReviewJson>.isolateLocal(
      (Pointer<Void> context, _IdentityView json) => errors.capture(() {
        result = _folderString(json);
      }),
    );
    try {
      _textCheck(
        read(work._handle, scan ? 1 : 0, nullptr, callback.nativeFunction),
      );
      errors.rethrowIfFailed();
      if (result == null)
        throw StateError('Native folder review was not returned');
      return result!;
    } finally {
      callback.close();
    }
  }

  /// Approves only the current review token; does not scan or send.
  void approveWindowsFolderChanges(NativeFolderWatchWork work, int token) {
    if (!supportsWindowsFolderRules ||
        !_library.providesSymbol('gs_folder_watch_approve_changes_windows')) {
      throw const GlobalSendNativeException(4);
    }
    final approve = _library
        .lookupFunction<Int32 Function(Uint64, Int64), int Function(int, int)>(
          'gs_folder_watch_approve_changes_windows',
        );
    _textCheck(approve(work._handle, token));
  }

  /// Run on the provider's original metadata executor. Rechecks the watched
  /// object under the scan lock before touching the catalog.
  NativeFolderScan scanWatchedWindowsFolder(NativeFolderWatchWork work) =>
      _scanWatchedFolder(work, 'gs_folder_watch_scan_windows');

  /// Applies marker-free saved conflict drafts locally, without a send target.
  NativeFolderScan reconcileWatchedWindowsFolder(NativeFolderWatchWork work) {
    if (!supportsWindowsFolderLocalResolution) {
      throw const GlobalSendNativeException(4);
    }
    return _scanWatchedFolder(work, 'gs_folder_watch_reconcile_windows');
  }

  /// ABI 1.121. A null result means the original catalog has no unresolved
  /// marker or blocked application; it does not mean the query failed.
  NativeFolderActiveConflict? firstActiveWindowsFolderConflict(
    NativeFolderWatchWork work,
  ) {
    if (abiVersion < 0x00010079 || !supportsWindowsFolderLocalResolution) {
      throw const GlobalSendNativeException(4);
    }
    final read = _library
        .lookupFunction<
          Int32 Function(
            Uint64,
            Pointer<Void>,
            Pointer<NativeFunction<_ActiveFolderConflict>>,
          ),
          int Function(
            int,
            Pointer<Void>,
            Pointer<NativeFunction<_ActiveFolderConflict>>,
          )
        >('gs_folder_watch_first_conflict_windows');
    NativeFolderActiveConflict? result;
    final errors = _FolderCallbackErrors();
    final callback = NativeCallable<_ActiveFolderConflict>.isolateLocal(
      (Pointer<Void> context, _IdentityView path, int more) =>
          errors.capture(() {
            result = (path: _folderString(path), hasMore: more != 0);
          }),
    );
    try {
      _textCheck(read(work._handle, nullptr, callback.nativeFunction));
      errors.rethrowIfFailed();
      return result;
    } finally {
      callback.close();
    }
  }

  /// Explicit provider policy for an authorized two-way folder; scan alone
  /// never authorizes remote deletion. Call on the same metadata executor.
  int confirmWatchedWindowsFolderRemovals(NativeFolderWatchWork work) {
    if (abiVersion < 0x00010071 || !supportsWindowsFolderWatch) {
      throw const GlobalSendNativeException(4);
    }
    final confirm = _library
        .lookupFunction<
          Int32 Function(Uint64, Pointer<Int64>),
          int Function(int, Pointer<Int64>)
        >('gs_folder_watch_confirm_removals_windows');
    return using((arena) {
      final count = arena<Int64>();
      _textCheck(confirm(work._handle, count));
      return count.value;
    });
  }

  /// Explicit root opt-in, on its existing metadata executor. Requires 1.115.
  void enableWatchedWindowsDirectoryVersions(NativeFolderWatchWork work) {
    if (abiVersion < 0x00010073 || !supportsWindowsFolderWatch)
      throw const GlobalSendNativeException(4);
    final enable = _library
        .lookupFunction<Int32 Function(Uint64), int Function(int)>(
          'gs_folder_watch_enable_directory_versions_windows',
        );
    _textCheck(enable(work._handle));
  }

  int confirmWatchedWindowsDirectoryRemovals(NativeFolderWatchWork work) {
    if (abiVersion < 0x00010073 || !supportsWindowsFolderWatch)
      throw const GlobalSendNativeException(4);
    final confirm = _library
        .lookupFunction<
          Int32 Function(Uint64, Pointer<Int64>),
          int Function(int, Pointer<Int64>)
        >('gs_folder_watch_confirm_directory_removals_windows');
    return using((arena) {
      final count = arena<Int64>();
      _textCheck(confirm(work._handle, count));
      return count.value;
    });
  }

  /// Retains one current body after a scan, on the original folder worker.
  NativeFolderHistoryWork retainObservedWindowsFolderHistory(
    NativeFolderWatchWork work, {
    required int budgetBytes,
    required String stageToken,
  }) {
    if (!supportsWindowsObservedHistory)
      throw const GlobalSendNativeException(4);
    final retain = _library
        .lookupFunction<
          Int32 Function(Uint64, Int64, _IdentityView, Pointer<Int32>),
          int Function(int, int, _IdentityView, Pointer<Int32>)
        >('gs_folder_watch_retain_observed_history_windows');
    return using((arena) {
      final output = arena<Int32>();
      _textCheck(
        retain(
          work._handle,
          budgetBytes,
          _folderText(stageToken, arena),
          output,
        ),
      );
      return NativeFolderHistoryWork.values[output.value];
    });
  }

  NativeFolderScan _scanWatchedFolder(
    NativeFolderWatchWork work,
    String symbol,
  ) {
    if (!supportsWindowsFolderWatch) throw const GlobalSendNativeException(4);
    final scan = _library
        .lookupFunction<
          Int32 Function(
            Uint64,
            Pointer<Void>,
            Pointer<NativeFunction<_FolderUncertain>>,
            Pointer<_FolderScanResult>,
          ),
          int Function(
            int,
            Pointer<Void>,
            Pointer<NativeFunction<_FolderUncertain>>,
            Pointer<_FolderScanResult>,
          )
        >(symbol);
    return _readFolderScan(
      (_, sink, result) => scan(work._handle, nullptr, sink, result),
    );
  }

  /// Arm before the initial scan. Opening does not create a catalog.
  /// Null keeps the built-in whitelist; an empty list disables new text merges.
  NativeWindowsFolderWatch watchWindowsFolder(
    NativeFolderRoot root, {
    List<String>? textMergeExtensions,
  }) {
    if (!supportsWindowsFolderWatch) throw const GlobalSendNativeException(4);
    if (textMergeExtensions != null && !supportsWindowsFolderTextPolicy) {
      throw const GlobalSendNativeException(4);
    }
    final close = _library
        .lookupFunction<Int32 Function(Uint64), int Function(int)>(
          'gs_folder_watch_close_windows',
        );
    return using((a) {
      final handle = a<Uint64>();
      final options = _folderOptions(root, a);
      if (textMergeExtensions == null) {
        final open = _library
            .lookupFunction<
              Int32 Function(Pointer<_FolderRoot>, Pointer<Uint64>),
              int Function(Pointer<_FolderRoot>, Pointer<Uint64>)
            >('gs_folder_watch_open_windows');
        _textCheck(open(options, handle));
      } else {
        RangeError.checkValueInInterval(textMergeExtensions.length, 0, 64);
        final open = _library
            .lookupFunction<
              Int32 Function(
                Pointer<_FolderRoot>,
                Pointer<_IdentityView>,
                Size,
                Pointer<Uint64>,
              ),
              int Function(
                Pointer<_FolderRoot>,
                Pointer<_IdentityView>,
                int,
                Pointer<Uint64>,
              )
            >('gs_folder_watch_open_with_text_policy_windows');
        final count = textMergeExtensions.length;
        final values = count == 0
            ? nullptr.cast<_IdentityView>()
            : a<_IdentityView>(count);
        for (var index = 0; index < count; ++index) {
          final extension = _folderText(textMergeExtensions[index], a);
          values[index]
            ..data = extension.data
            ..length = extension.length;
        }
        _textCheck(open(options, values, count, handle));
      }
      return NativeWindowsFolderWatch._(handle.value, root.spaceId, close);
    });
  }

  /// Blocks off the UI isolate. Both notifications schedule a metadata scan,
  /// not a transfer or deletion. Null means no public events during the wait.
  NativeFolderWatchSignal? waitWindowsFolderWatch(
    NativeFolderWatchWork work, {
    int timeoutMs = 300000,
  }) {
    if (!supportsWindowsFolderWatch) throw const GlobalSendNativeException(4);
    if (timeoutMs < 1 || timeoutMs > 900000) {
      throw RangeError.range(timeoutMs, 1, 900000, 'timeoutMs');
    }
    final wait = _library
        .lookupFunction<
          Int32 Function(Uint64, Int32, Pointer<Int32>),
          int Function(int, int, Pointer<Int32>)
        >('gs_folder_watch_wait_windows');
    return using((a) {
      final signal = a<Int32>();
      final status = wait(work._handle, timeoutMs, signal);
      if (status == NativeCallStatus.deadlineExceeded.index) return null;
      _textCheck(status);
      switch (signal.value) {
        case 1:
          return NativeFolderWatchSignal.dirty;
        case 2:
          return NativeFolderWatchSignal.overflow;
        default:
          throw StateError('Invalid native folder watch signal');
      }
    });
  }
}
