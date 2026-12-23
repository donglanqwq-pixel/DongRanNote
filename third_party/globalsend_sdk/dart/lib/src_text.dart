part of 'globalsend_native.dart';

enum NativeMergeStatus {
  prepared,
  notEligible,
  byteLimit,
  lineLimit,
  invalidEncoding,
  formatConflict,
  cancelled,
  deadline,
  workLimit,
  invalidBudget,
  error,
  invalidPolicy,
}

enum NativeMergeTextField { output, clean, local, remote, base }

/// Byte inputs are copied by the C ABI before [NativeTextContext.start] returns.
/// Null extensions use the native .md/.txt policy; an empty list disables it.
final class NativeMergeRequest {
  const NativeMergeRequest({
    required this.path,
    required this.local,
    required this.remote,
    this.base,
    this.extensions,
    this.timeBudgetMs,
    this.maxCombinedBytes,
    this.maxInputLines,
    this.maxWorkBytes,
  });
  final String path;
  final List<int> local, remote;
  final List<int>? base;
  final List<String>? extensions;
  // Null leaves the corresponding gs_text_request_init default in place.
  final int? timeBudgetMs, maxCombinedBytes, maxInputLines, maxWorkBytes;
}

final class NativeMergeInfo {
  const NativeMergeInfo(
    this.status,
    this.hasConflicts,
    this.hasBom,
    this.canAutoApply,
    this.partCount,
    this.preparationUs,
    this.queueWaitUs,
    this.computeUs,
  );
  final NativeMergeStatus status;
  final bool hasConflicts, hasBom, canAutoApply;
  final int partCount, preparationUs, queueWaitUs, computeUs;
}

sealed class NativeMergePart {
  const NativeMergePart();
}

final class NativeCleanPart extends NativeMergePart {
  const NativeCleanPart(this.bytes);
  final Uint8List bytes;
}

final class NativeConflictPart extends NativeMergePart {
  const NativeConflictPart(this.local, this.remote, this.base);
  final Uint8List local, remote;
  final Uint8List? base;
}

final class NativeGitConflictLabels {
  const NativeGitConflictLabels({
    required this.conflictId,
    required this.local,
    required this.remote,
    this.base,
  });
  final String conflictId, local, remote;
  final String? base;
}

final class _GitConflictLabels extends Struct {
  external _TextView conflictId;
  external _TextView local;
  external _TextView remote;
  external _TextView base;
  @Uint32()
  external int hasBase;
}

void _requireConflictAbi(DynamicLibrary library) {
  final version = library.lookupFunction<Uint32 Function(), int Function()>(
    'gs_sdk_abi_version',
  )();
  if (version < 0x00010006 || version >> 16 != 1) {
    throw UnsupportedError(
      'Git conflict operations require GlobalSend ABI 1.6',
    );
  }
}

/// Pure observation only; absence of markers does not confirm a revision or CAS.
extension GlobalSendTextConflictOperations on GlobalSendNative {
  bool containsConflictMarkers(List<int> text) {
    _requireConflictAbi(_library);
    final detect = _library
        .lookupFunction<
          Int32 Function(_TextView, Pointer<Uint32>),
          int Function(_TextView, Pointer<Uint32>)
        >('gs_text_contains_conflict_markers');
    return using((arena) {
      final input = arena<_TextView>();
      _textBytes(input.ref, text, arena);
      final found = arena<Uint32>();
      _textCheck(detect(input.ref, found));
      return found.value != 0;
    });
  }
}

final class _TextView extends Struct {
  external Pointer<Uint8> data;
  @UintPtr()
  external int length;
}

final class _MergeRequest extends Struct {
  @UintPtr()
  external int structSize;
  external _TextView path;
  external _TextView base;
  external _TextView local;
  external _TextView remote;
  @Uint32()
  external int hasBase;
  @Uint32()
  external int hasExtensionPolicy;
  external Pointer<_TextView> extensions;
  @UintPtr()
  external int extensionCount;
  @Uint64()
  external int timeBudgetMs;
  @Uint64()
  external int maxCombinedBytes;
  @Uint64()
  external int maxInputLines;
  @Uint64()
  external int maxWorkBytes;
}

final class _MergeInfo extends Struct {
  @Uint32()
  external int status;
  @Uint32()
  external int hasConflicts;
  @Uint32()
  external int hasBom;
  @Uint32()
  external int canAutoApply;
  @Uint64()
  external int partCount;
  @Uint64()
  external int preparationUs;
  @Uint64()
  external int queueWaitUs;
  @Uint64()
  external int computeUs;
}

final class _TextApi {
  _TextApi(DynamicLibrary lib)
    : _library = lib,
      init = lib
          .lookupFunction<
            Int32 Function(Pointer<_MergeRequest>),
            int Function(Pointer<_MergeRequest>)
          >('gs_text_request_init'),
      open = lib
          .lookupFunction<
            Int32 Function(Uint64, Uint64, Pointer<Uint64>),
            int Function(int, int, Pointer<Uint64>)
          >('gs_text_context_open'),
      close = lib.lookupFunction<Int32 Function(Uint64), int Function(int)>(
        'gs_text_context_close',
      ),
      start = lib
          .lookupFunction<
            Int32 Function(Uint64, Pointer<_MergeRequest>, Pointer<Uint64>),
            int Function(int, Pointer<_MergeRequest>, Pointer<Uint64>)
          >('gs_text_merge_start'),
      wait = lib
          .lookupFunction<
            Int32 Function(Uint64, Int64),
            int Function(int, int)
          >('gs_text_task_wait'),
      cancel = lib.lookupFunction<Int32 Function(Uint64), int Function(int)>(
        'gs_text_task_cancel',
      ),
      info = lib
          .lookupFunction<
            Int32 Function(Uint64, Pointer<_MergeInfo>),
            int Function(int, Pointer<_MergeInfo>)
          >('gs_text_task_info'),
      copy = lib
          .lookupFunction<
            Int32 Function(
              Uint64,
              Uint64,
              Int32,
              Pointer<Uint8>,
              UintPtr,
              Pointer<UintPtr>,
            ),
            int Function(int, int, int, Pointer<Uint8>, int, Pointer<UintPtr>)
          >('gs_text_task_copy'),
      release = lib.lookupFunction<Int32 Function(Uint64), int Function(int)>(
        'gs_text_task_release',
      );
  final DynamicLibrary _library;
  // Resolved only on first new-operation call, keeping old libraries usable.
  late final renderGit = _loadRenderGit();
  int Function(
    int,
    Pointer<_GitConflictLabels>,
    int,
    _TextView,
    Pointer<Uint8>,
    int,
    Pointer<UintPtr>,
  )
  _loadRenderGit() {
    _requireConflictAbi(_library);
    return _library.lookupFunction<
      Int32 Function(
        Uint64,
        Pointer<_GitConflictLabels>,
        UintPtr,
        _TextView,
        Pointer<Uint8>,
        UintPtr,
        Pointer<UintPtr>,
      ),
      int Function(
        int,
        Pointer<_GitConflictLabels>,
        int,
        _TextView,
        Pointer<Uint8>,
        int,
        Pointer<UintPtr>,
      )
    >('gs_text_task_render_git');
  }

  final int Function(Pointer<_MergeRequest>) init;
  final int Function(int, int, Pointer<Uint64>) open;
  final int Function(int) close, cancel, release;
  final int Function(int, Pointer<_MergeRequest>, Pointer<Uint64>) start;
  final int Function(int, int) wait;
  final int Function(int, Pointer<_MergeInfo>) info;
  final int Function(int, int, int, Pointer<Uint8>, int, Pointer<UintPtr>) copy;
}

void _textCheck(int status) {
  if (status != 0) throw GlobalSendNativeException(status);
}

void _unsigned(int value, String name) {
  // Dart native ints are signed 64-bit: negative values must not wrap in FFI.
  if (value < 0) throw ArgumentError.value(value, name, 'Must be nonnegative');
}

void _textBytes(_TextView view, List<int> bytes, Arena arena) {
  for (final byte in bytes) {
    if (byte < 0 || byte > 255) throw ArgumentError('Expected byte values');
  }
  view.length = bytes.length;
  view.data = bytes.isEmpty ? nullptr : arena<Uint8>(bytes.length);
  if (bytes.isNotEmpty) view.data.asTypedList(bytes.length).setAll(0, bytes);
}

/// Contexts share the native executor and must use identical queue limits.
/// Own contexts and tasks explicitly with try/finally; no finalizer can safely
/// perform these potentially blocking native lifecycle operations.
final class NativeTextContext {
  NativeTextContext._(this._api, this._handle);
  final _TextApi _api;
  final int _handle;
  bool _closed = false;
  bool get isClosed => _closed;

  NativeMergeTask start(NativeMergeRequest input) {
    if (_closed) throw StateError('Text context is closed');
    return using((arena) {
      final request = arena<_MergeRequest>();
      _textCheck(_api.init(request));
      final value = request.ref;
      GlobalSendNative._requireValidUtf16(input.path);
      _textBytes(value.path, utf8.encode(input.path), arena);
      _textBytes(value.local, input.local, arena);
      _textBytes(value.remote, input.remote, arena);
      if (input.base case final base?) {
        value.hasBase = 1;
        _textBytes(value.base, base, arena);
      }
      if (input.extensions case final extensions?) {
        value.hasExtensionPolicy = 1;
        value.extensionCount = extensions.length;
        value.extensions = extensions.isEmpty
            ? nullptr
            : arena<_TextView>(extensions.length);
        for (var i = 0; i < extensions.length; i++) {
          GlobalSendNative._requireValidUtf16(extensions[i]);
          _textBytes(value.extensions[i], utf8.encode(extensions[i]), arena);
        }
      }
      final budgets = {
        'timeBudgetMs': input.timeBudgetMs,
        'maxCombinedBytes': input.maxCombinedBytes,
        'maxInputLines': input.maxInputLines,
        'maxWorkBytes': input.maxWorkBytes,
      };
      for (final entry in budgets.entries) {
        if (entry.value case final number?) _unsigned(number, entry.key);
      }
      if (input.timeBudgetMs case final n?) value.timeBudgetMs = n;
      if (input.maxCombinedBytes case final n?) value.maxCombinedBytes = n;
      if (input.maxInputLines case final n?) value.maxInputLines = n;
      if (input.maxWorkBytes case final n?) value.maxWorkBytes = n;
      final output = arena<Uint64>();
      _textCheck(_api.start(_handle, request, output));
      try {
        return NativeMergeTask._(_api, output.value);
      } catch (_) {
        _api.release(output.value);
        rethrow;
      }
    });
  }

  /// Cancels this context's work. May wait for native running work: call off
  /// the UI isolate. Results remain readable until each task is released.
  void close() {
    if (_closed) return;
    _textCheck(_api.close(_handle));
    _closed = true;
  }
}

final class NativeMergeTask {
  NativeMergeTask._(this._api, this._handle);
  final _TextApi _api;
  final int _handle;
  bool _released = false;
  bool get isReleased => _released;
  void _requireLive() {
    if (_released) throw StateError('Merge task is released');
  }

  /// Nonblocking readiness check; false maps exactly to GS_NOT_READY.
  bool poll() => wait(timeoutMs: 0);

  /// Synchronous native wait. -1 waits indefinitely; use only on a worker
  /// isolate. UI code should use [poll] and its existing event loop.
  bool wait({int timeoutMs = 0}) {
    _requireLive();
    if (timeoutMs < -1) throw ArgumentError.value(timeoutMs, 'timeoutMs');
    final status = _api.wait(_handle, timeoutMs);
    if (status == 6) return false;
    _textCheck(status);
    return true;
  }

  void cancel() {
    _requireLive();
    _textCheck(_api.cancel(_handle));
  }

  /// Null means not ready, not a failed or empty merge.
  NativeMergeInfo? info() {
    _requireLive();
    return using((arena) {
      final output = arena<_MergeInfo>();
      final status = _api.info(_handle, output);
      if (status == 6) return null;
      _textCheck(status);
      final v = output.ref;
      if (v.status >= NativeMergeStatus.values.length) {
        throw StateError('Unknown native merge status ${v.status}');
      }
      return NativeMergeInfo(
        NativeMergeStatus.values[v.status],
        v.hasConflicts != 0,
        v.hasBom != 0,
        v.canAutoApply != 0,
        v.partCount,
        v.preparationUs,
        v.queueWaitUs,
        v.computeUs,
      );
    });
  }

  /// Copies owned bytes. Null is GS_NO_CONTENT; empty bytes are real content.
  /// Not-ready and invalid field/part errors throw the native status exception.
  /// Output includes a retained BOM; individual parts contain only body bytes.
  Uint8List? copy(NativeMergeTextField field, {int part = 0}) {
    _requireLive();
    _unsigned(part, 'part');
    return using((arena) {
      final required = arena<UintPtr>();
      final status = _api.copy(
        _handle,
        part,
        field.index,
        nullptr,
        0,
        required,
      );
      if (status == 13) return null;
      if (status != 7) _textCheck(status);
      final length = required.value;
      final buffer = length == 0 ? nullptr.cast<Uint8>() : arena<Uint8>(length);
      _textCheck(
        _api.copy(_handle, part, field.index, buffer, length, required),
      );
      return length == 0
          ? Uint8List(0)
          : Uint8List.fromList(buffer.asTypedList(length));
    });
  }

  /// Pure synchronous rendering on a worker isolate. Preserves body bytes/BOM;
  /// only generated marker boundaries use the explicit LF or CRLF newline.
  /// Null maps to GS_NO_CONTENT; validation and readiness failures throw.
  Uint8List? renderGit(
    List<NativeGitConflictLabels> labels, {
    required String markerNewline,
  }) {
    _requireLive();
    final render = _api.renderGit;
    if (markerNewline != '\n' && markerNewline != '\r\n') {
      throw ArgumentError.value(
        markerNewline,
        'markerNewline',
        'Expected LF or CRLF',
      );
    }
    final current = info();
    if (current == null) throw const GlobalSendNativeException(6);
    if (labels.length > current.partCount)
      throw ArgumentError('Too many labels');
    return using((arena) {
      final tags = labels.isEmpty
          ? nullptr.cast<_GitConflictLabels>()
          : arena<_GitConflictLabels>(labels.length);
      void label(_TextView view, String text) {
        GlobalSendNative._requireValidUtf16(text);
        _textBytes(view, utf8.encode(text), arena);
      }

      for (var i = 0; i < labels.length; ++i) {
        final input = labels[i];
        final output = tags[i];
        label(output.conflictId, input.conflictId);
        label(output.local, input.local);
        label(output.remote, input.remote);
        if (input.base case final base?) {
          output.hasBase = 1;
          label(output.base, base);
        }
      }
      final newline = arena<_TextView>();
      _textBytes(newline.ref, utf8.encode(markerNewline), arena);
      final required = arena<UintPtr>();
      final status = render(
        _handle,
        tags,
        labels.length,
        newline.ref,
        nullptr,
        0,
        required,
      );
      if (status == 13) return null;
      if (status != 7) _textCheck(status);
      final length = required.value;
      final buffer = length == 0 ? nullptr.cast<Uint8>() : arena<Uint8>(length);
      _textCheck(
        render(
          _handle,
          tags,
          labels.length,
          newline.ref,
          buffer,
          length,
          required,
        ),
      );
      return length == 0
          ? Uint8List(0)
          : Uint8List.fromList(buffer.asTypedList(length));
    });
  }

  NativeMergePart part(int index) {
    final clean = copy(NativeMergeTextField.clean, part: index);
    if (clean != null) return NativeCleanPart(clean);
    final local = copy(NativeMergeTextField.local, part: index);
    final remote = copy(NativeMergeTextField.remote, part: index);
    if (local == null || remote == null) {
      throw StateError('Native conflict part has no branch content');
    }
    return NativeConflictPart(
      local,
      remote,
      copy(NativeMergeTextField.base, part: index),
    );
  }

  /// Cancels/releases this task only. May wait for native work; run off the UI
  /// isolate. Repeated release is safe; other operations then throw StateError.
  void release() {
    if (_released) return;
    _textCheck(_api.release(_handle));
    _released = true;
  }
}
