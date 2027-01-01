import 'dart:convert';
import 'dart:ffi';
import 'dart:io' show Platform;
import 'dart:math' show Random;
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

part 'src_text.dart';
part 'src_identity.dart';
part 'src_center.dart';
part 'src_apple.dart';
part 'src_apple_send.dart';
part 'src_apple_listener.dart';
part 'src_signer.dart';
part 'src_keystore.dart';
part 'src_windows_local_join.dart';
part 'src_folder.dart';
part 'src_folder_watch.dart';
part 'src_folder_dispatch.dart';
part 'src_windows_pair.dart';
part 'src_link.dart';
part 'src_link_receiver.dart';
part 'src_link_recovery.dart';
part 'src_directory_page.dart';
part 'src_directory_work.dart';
part 'src_object_frame_work.dart';
part 'src_batch.dart';
part 'src_batch_source.dart';
part 'src_sync_metadata.dart';
part 'src_sync_conflict.dart';
part 'src_conflict_monitor.dart';
part 'src_content_holds.dart';
part 'src_batch_application.dart';
part 'src_batch_network.dart';
part 'src_batch_receiver.dart';
part 'src_batch_listener.dart';
part 'src_batch_download.dart';
part 'src_batch_grant.dart';
part 'src_dispatch.dart';
part 'src_windows_relay_delegation.dart';
part 'src_files.dart';
part 'src_file_sender_work.dart';
part 'src_discovery.dart';
part 'src_discovery_udp.dart';
part 'src_peer_catalog.dart';

enum NativeCausalOrder { equal, before, after, concurrent }

/// C ABI call status, distinct from a completed merge's semantic status.
enum NativeCallStatus {
  ok,
  invalidArgument,
  outOfMemory,
  internalError,
  notSupported,
  invalidHandle,
  notReady,
  bufferTooSmall,
  busy,
  resourceExhausted,
  closed,
  sizeLimit,
  deadlineExceeded,
  noContent,
  authenticationFailed,
  cancelled,
  networkError,
  tlsError,
  protocolError,
  persistenceError,
  recoveryRequired,
  conflict,
}

final class GlobalSendNativeException implements Exception {
  const GlobalSendNativeException(this.status);
  final int status;
  NativeCallStatus? get callStatus =>
      status >= 0 && status < NativeCallStatus.values.length
      ? NativeCallStatus.values[status]
      : null;
  @override
  String toString() =>
      'GlobalSend native operation failed (${callStatus?.name ?? 'unknown'}, status $status)';
}

final class _ReplicaCounter extends Struct {
  external Pointer<Uint8> replicaId;
  @UintPtr()
  external int replicaIdLength;
  @Uint64()
  external int counter;
}

typedef _CompareC = Int32 Function(
  Pointer<_ReplicaCounter>,
  UintPtr,
  Pointer<_ReplicaCounter>,
  UintPtr,
  Pointer<Int32>,
);
typedef _CompareDart = int Function(
  Pointer<_ReplicaCounter>,
  int,
  Pointer<_ReplicaCounter>,
  int,
  Pointer<Int32>,
);

/// No discovery, storage, credentials or algorithms live in this binding.
/// The host selects the already packaged native library; it is never downloaded.
final class GlobalSendNative {
  GlobalSendNative._(DynamicLibrary library)
    : _library = library,
      _version = library.lookupFunction<Uint32 Function(), int Function()>(
        'gs_sdk_abi_version',
      ),
      _features = library.lookupFunction<Uint64 Function(), int Function()>(
        'gs_sdk_features',
      ),
      _compare = library.lookupFunction<_CompareC, _CompareDart>(
        'gs_version_vector_compare',
      ) {
    if (abiVersion >> 16 != 1) {
      throw UnsupportedError('Unsupported GlobalSend C ABI major version');
    }
  }

  factory GlobalSendNative.open(String packagedLibraryPath) =>
      GlobalSendNative._(DynamicLibrary.open(packagedLibraryPath));

  /// For a core linked into an Apple host by its build system.
  factory GlobalSendNative.linked() =>
      GlobalSendNative._(DynamicLibrary.process());

  final DynamicLibrary _library;

  /// Reuse this loaded SDK image for object exchange callbacks and baselines.
  DynamicLibrary get objectLibrary => _library;

  /// Opens a text-compute context without changing the vector API.
  NativeTextContext openTextContext({
    required int maxQueuedTasks,
    required int maxQueuedBytes,
  }) {
    _unsigned(maxQueuedTasks, 'maxQueuedTasks');
    _unsigned(maxQueuedBytes, 'maxQueuedBytes');
    final api = _TextApi(_library);
    return using((arena) {
      final output = arena<Uint64>();
      _textCheck(api.open(maxQueuedTasks, maxQueuedBytes, output));
      try {
        return NativeTextContext._(api, output.value);
      } catch (_) {
        api.close(output.value);
        rethrow;
      }
    });
  }

  final int Function() _version;
  final int Function() _features;
  final _CompareDart _compare;
  int get abiVersion => _version();
  int get featureBits => _features();

  NativeCausalOrder compare(Map<String, int> left, Map<String, int> right) =>
      using((arena) {
        final leftEntries = List<MapEntry<String, int>>.of(left.entries);
        final rightEntries = List<MapEntry<String, int>>.of(right.entries);
        final output = arena<Int32>();
        final status = _compare(
          _members(leftEntries, arena),
          leftEntries.length,
          _members(rightEntries, arena),
          rightEntries.length,
          output,
        );
        if (status != 0) throw GlobalSendNativeException(status);
        final result = output.value;
        if (result < 0 || result >= NativeCausalOrder.values.length) {
          throw StateError('Invalid native causal relation');
        }
        return NativeCausalOrder.values[result];
      });

  static Pointer<_ReplicaCounter> _members(
    List<MapEntry<String, int>> entries,
    Arena arena,
  ) {
    if (entries.isEmpty) return nullptr;
    final output = arena<_ReplicaCounter>(entries.length);
    for (var index = 0; index < entries.length; index++) {
      final entry = entries[index];
      _requireValidUtf16(entry.key);
      if (entry.value < 0 || entry.value > 9007199254740991) {
        throw ArgumentError('Replica counter is outside the protocol range');
      }
      final member = output[index];
      member.replicaId = entry.key.toNativeUtf8(allocator: arena).cast<Uint8>();
      member.replicaIdLength = utf8.encode(entry.key).length;
      member.counter = entry.value;
    }
    return output;
  }

  static void _requireValidUtf16(String value) {
    for (var index = 0; index < value.length; index++) {
      final unit = value.codeUnitAt(index);
      if (unit >= 0xd800 && unit <= 0xdbff) {
        if (++index == value.length) throw ArgumentError('Invalid UTF-16 ID');
        final low = value.codeUnitAt(index);
        if (low < 0xdc00 || low > 0xdfff)
          throw ArgumentError('Invalid UTF-16 ID');
      } else if (unit >= 0xdc00 && unit <= 0xdfff) {
        throw ArgumentError('Invalid UTF-16 ID');
      }
    }
  }
}
